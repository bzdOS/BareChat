// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/room_access.dart';
import 'package:barechat/barechat/agent/ui/model_picker.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentSettingsIds, AgentSettingsKeys;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Per-provider API keys (one expandable row for every provider, saved keys
/// only ever shown masked) and the agent's active provider, model and effort.
class AgentSettingsPage extends StatefulWidget {
  final AgentStore? store;

  /// Used for the model list call; tests inject a fake.
  final AgentTransport? transport;

  /// Which chats the agent may read; the app's own by default.
  final AgentRoomAccess? access;

  /// The name of a chat for the list of allowed ones; the chat list's by
  /// default. Null: the chat is not known (left, or not loaded yet).
  final String? Function(String roomId)? roomName;
  const AgentSettingsPage({
    super.key,
    this.store,
    this.transport,
    this.access,
    this.roomName,
  });

  @override
  State<AgentSettingsPage> createState() => _AgentSettingsPageState();
}

class _AgentSettingsPageState extends State<AgentSettingsPage> {
  late final AgentStore _store = widget.store ?? AgentStore.instance;
  late final AgentRoomAccess _access =
      widget.access ?? AgentRoomAccess.instance;
  List<String> _allowedRooms = const [];
  final _controllers = {
    for (final p in AgentProvider.values) p: TextEditingController(),
  };
  final _baseController = TextEditingController();
  final _modelController = TextEditingController();
  final _masked = <AgentProvider, String?>{};
  AgentProvider _provider = AgentProvider.anthropic;
  String? _loadError;
  AgentEffort _effort = AgentEffort.auto;
  final _maxTokensController = TextEditingController();
  bool _maxTokensInvalid = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  /// REQ-MISC-036: restore the saved choice; nothing saved means anthropic
  /// and its default model, as before multi-provider support.
  static String? _backendRoomName(String id) {
    try {
      for (final r in BareChatBackend().rooms) {
        if (r.id == id) return r.displayName;
      }
    } catch (_) {
      // The chat list is not there (not started): the id stands in.
    }
    return null;
  }

  /// Saves the limit as it is typed; what is not a whole number in range is
  /// shown as wrong and not saved (the last good value stays).
  Future<void> _onMaxTokens(String text) async {
    final n = AgentStore.parseMaxTokens(text);
    setState(() => _maxTokensInvalid = n == null);
    if (n == null) return;
    final l10n = L10n.of(context);
    final ok = await _store.saveMaxTokens(n);
    if (!ok && mounted) _showError(l10n.agentSelectionSaveFailed);
  }

  Future<void> _loadAllowed() async {
    final ids = (await _access.allowed()).toList()..sort();
    if (mounted) setState(() => _allowedRooms = ids);
  }

  Future<void> _revoke(String roomId) async {
    await _access.revoke(roomId);
    await _loadAllowed();
  }

  Future<void> _init() async {
    final sel = await _store.loadSelection();
    final eff = await _store.loadEffort();
    final maxTokens = await _store.loadMaxTokens();
    if (!mounted) return;
    setState(() {
      _effort = eff;
      _maxTokensController.text = '$maxTokens';
      _provider = sel.provider ?? AgentProvider.anthropic;
      _baseController.text = sel.customBase ?? '';
      _modelController.text = sel.model ?? _provider.defaultModel ?? '';
    });
    await _reload();
    // Last: the keys and the model are what the page is for; this list comes
    // after them.
    await _loadAllowed();
  }

  String? get _base => normalizeCustomBase(_baseController.text);

  void _showError(String text) {
    final m = ScaffoldMessenger.of(context);
    m
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Saves the default selection (used by chats that have no choice of their
  /// own); a refused write is shown, never dropped.
  Future<bool> _persist() async {
    final l10n = L10n.of(context);
    final ok = await _store.saveSelection(
      _provider,
      _modelController.text,
      _baseController.text,
    );
    if (!ok && mounted) _showError(l10n.agentSelectionSaveFailed);
    return ok;
  }

  Future<void> _pickProvider(AgentProvider? p) async {
    if (p == null || p == _provider) return;
    final was = _provider;
    final wasModel = _modelController.text;
    setState(() {
      _provider = p;
      _modelController.text = p.defaultModel ?? '';
      _loadError = null;
    });
    if (!await _persist() && mounted && _provider == p) {
      setState(() {
        _provider = was;
        _modelController.text = wasModel;
      });
    }
  }

  Future<void> _loadModels() async {
    final key = await _store.readKey(_provider, _baseController.text);
    if (key == null) {
      if (mounted)
        setState(() => _loadError = L10n.of(context).agentModelNeedKey);
      return;
    }
    var models = <String>[];
    var failed = false;
    try {
      models = await AgentClient(
        widget.transport ?? const CoreAgentTransport(),
      ).listModels(_provider, key, customBase: _baseController.text);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    final picked = await showAgentModelPicker(
      context,
      models: models,
      current: _modelController.text,
      failed: failed,
      provider: _provider,
    );
    if (picked != null) {
      setState(() => _modelController.text = picked);
      await _persist();
    }
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _baseController.dispose();
    _modelController.dispose();
    _maxTokensController.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final m = <AgentProvider, String?>{};
    for (final p in AgentProvider.values) {
      final k = await _store.storedKey(p);
      m[p] = k == null ? null : AgentStore.mask(k);
    }
    if (!mounted) return;
    setState(() {
      _masked
        ..clear()
        ..addAll(m);
    });
  }

  /// Saves the key of [p] only. When the active provider has no key yet, [p]
  /// becomes the active one, so the first saved key is the one in use.
  Future<void> _save(AgentProvider p) async {
    final v = _controllers[p]!.text.trim();
    if (v.isEmpty) return;
    final l10n = L10n.of(context);
    final activeHadKey = await _store.hasKey(_provider);
    final ok = await _store.saveKey(v, p, _baseController.text);
    if (!ok) {
      // The typed key stays in the field so the user can retry; it is never
      // printed.
      if (mounted) _showError(l10n.agentKeySaveFailed);
      await _reload();
      return;
    }
    _controllers[p]!.clear();
    if (!activeHadKey && p != _provider) {
      setState(() {
        _provider = p;
        _modelController.text = p.defaultModel ?? '';
        _loadError = null;
      });
      await _persist();
    }
    await _reload();
  }

  /// Removes the key of [p] only; the active provider never changes here.
  Future<void> _remove(AgentProvider p) async {
    final l10n = L10n.of(context);
    final ok = await _store.removeKey(p);
    if (!ok && mounted) _showError(l10n.agentKeyRemoveFailed);
    await _reload();
  }

  Widget _providerRow(L10n l10n, AgentProvider p) {
    final masked = _masked[p];
    final active = p == _provider;
    final t = BCPalette.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: t.sur,
        borderRadius: BorderRadius.circular(BCTokens.radiusCard),
        border: Border.all(color: t.bd),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: t.ink3,
        collapsedIconColor: t.ink3,
        key: AgentSettingsKeys.agentProviderRow(p.id),
        title: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            withSemanticsId(
              AgentSettingsIds.agentProviderRow,
              Text(
                p.title,
                style: TextStyle(
                  fontSize: BCTokens.sizeItemTitle,
                  fontWeight: FontWeight.w700,
                  color: t.ink,
                ),
              ),
            ),
            if (active)
              withSemanticsId(
                AgentSettingsIds.agentProviderActive,
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: t.accSoft,
                    borderRadius: BorderRadius.circular(BCTokens.radiusButton),
                  ),
                  child: Text(
                    l10n.agentProviderActive,
                    key: AgentSettingsKeys.agentProviderActive(p.id),
                    style: TextStyle(
                      color: t.acc,
                      fontSize: BCTokens.sizeChip,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
        subtitle: withSemanticsId(
          AgentSettingsIds.agentKeyMasked,
          Text(
            masked ?? l10n.agentKeyNotSet,
            key: AgentSettingsKeys.agentKeyMasked(p.id),
            style: TextStyle(
              fontFamily: BCTokens.fontMono,
              fontSize: BCTokens.sizeCaption,
              color: t.ink3,
            ),
          ),
        ),
        leading: BCSettingsPlate(BCIcon(
          masked == null ? BCIcons.keyOff : BCIcons.key,
          size: 18,
          color: masked == null ? t.ink3 : t.amber,
        )),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (p.isCustom) ...[
            withSemanticsId(
              AgentSettingsIds.agentCustomBase,
              TextField(
                key: AgentSettingsKeys.agentCustomBase,
                controller: _baseController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _persist(),
                onEditingComplete: _persist,
                decoration: InputDecoration(
                  labelText: l10n.agentCustomBaseLabel,
                  errorText: _baseController.text.isEmpty || _base != null
                      ? null
                      : l10n.agentCustomBaseInvalid,
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          withSemanticsId(
            AgentSettingsIds.agentKeyInput,
            TextField(
              key: AgentSettingsKeys.agentKeyInput(p.id),
              controller: _controllers[p],
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(labelText: l10n.agentKeyLabel),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              withSemanticsId(
                AgentSettingsIds.agentKeySave,
                FilledButton(
                  key: AgentSettingsKeys.agentKeySave(p.id),
                  onPressed: () => _save(p),
                  child: Text(
                    masked == null ? l10n.agentKeySave : l10n.agentKeyReplace,
                  ),
                ),
              ),
              if (masked != null)
                withSemanticsId(
                  AgentSettingsIds.agentKeyRemove,
                  OutlinedButton(
                    key: AgentSettingsKeys.agentKeyRemove(p.id),
                    onPressed: () => _remove(p),
                    child: Text(l10n.agentKeyRemove),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = BCPalette.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: AppBar(title: Text(l10n.agentSettingsTitle)),
      body: BCSettingsTheme(
        child: BCSettingsList(
        children: [
          BCSettingsTitle(l10n.agentProvidersTitle),
          for (final p in AgentProvider.values) _providerRow(l10n, p),
          const SizedBox(height: 16),
          Text(
            l10n.agentKeyNote,
            style: TextStyle(fontSize: BCTokens.sizeBodySmall, color: t.ink3),
          ),
          const SizedBox(height: BCTokens.space12),
          BCSettingsCard(title: l10n.agentWorkTitle, children: [
          Text(
            l10n.agentDefaultsNote,
            style: TextStyle(fontSize: BCTokens.sizeBodySmall, color: t.ink3),
          ),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: InputDecoration(labelText: l10n.agentProviderLabel),
            child: withSemanticsId(
              AgentSettingsIds.agentProviderSelect,
              DropdownButton<AgentProvider>(
                icon: const BCIcon(BCIcons.chevD),
                key: AgentSettingsKeys.agentProviderSelect,
                value: _provider,
                isExpanded: true,
                isDense: true,
                underline: const SizedBox.shrink(),
                items: [
                  for (final p in AgentProvider.values)
                    DropdownMenuItem(
                      value: p,
                      child: Text(
                        _masked[p] == null && _masked.isNotEmpty
                            ? '${p.title} (${l10n.agentProviderNoKey})'
                            : p.title,
                      ),
                    ),
                ],
                onChanged: _pickProvider,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: withSemanticsId(
                  AgentSettingsIds.agentModelField,
                  TextField(
                    key: AgentSettingsKeys.agentModelField,
                    controller: _modelController,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) => _persist(),
                    decoration: InputDecoration(
                      labelText: l10n.agentModelLabel,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              withSemanticsId(
                AgentSettingsIds.agentModelLoad,
                OutlinedButton(
                  key: AgentSettingsKeys.agentModelLoad,
                  onPressed: _loadModels,
                  child: Text(l10n.agentModelLoad),
                ),
              ),
            ],
          ),
          if (_loadError != null) Text(_loadError!),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: InputDecoration(labelText: l10n.agentEffortLabel),
            child: withSemanticsId(
              AgentSettingsIds.agentEffortSelect,
              DropdownButton<AgentEffort>(
                icon: const BCIcon(BCIcons.chevD),
                key: AgentSettingsKeys.agentEffortSelect,
                value: _effort,
                isExpanded: true,
                isDense: true,
                underline: const SizedBox.shrink(),
                items: [
                  for (final e in AgentEffort.values)
                    DropdownMenuItem(
                      value: e,
                      child: Text(agentEffortText(l10n, e)),
                    ),
                ],
                onChanged: (e) async {
                  if (e == null) return;
                  final was = _effort;
                  setState(() => _effort = e);
                  final l10n = L10n.of(context);
                  final ok = await _store.saveEffort(e);
                  if (!ok && mounted) {
                    if (_effort == e) setState(() => _effort = was);
                    _showError(l10n.agentSelectionSaveFailed);
                  }
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
          withSemanticsId(
            AgentSettingsIds.agentMaxTokensField,
            TextField(
              key: AgentSettingsKeys.agentMaxTokensField,
              controller: _maxTokensController,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onChanged: _onMaxTokens,
              decoration: InputDecoration(
                labelText: l10n.agentMaxTokensLabel,
                helperText: l10n.agentMaxTokensHelp,
                helperMaxLines: 3,
                errorText: _maxTokensInvalid
                    ? l10n.agentMaxTokensInvalid(
                        AgentClient.minMaxTokens,
                        AgentClient.maxMaxTokens,
                      )
                    : null,
              ),
            ),
          ),
          ]),
          BCSettingsCard(title: l10n.agentAccessTitle, children: [
          if (_allowedRooms.isEmpty)
            withSemanticsId(
              AgentSettingsIds.agentAccessEmpty,
              Text(
                l10n.agentAccessEmpty,
                key: AgentSettingsKeys.agentAccessEmpty,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: t.ink3,
                ),
              ),
            ),
          for (final id in _allowedRooms)
            () {
              final name = (widget.roomName ?? _backendRoomName)(id) ?? id;
              return withContainerSemanticsId(
                AgentSettingsIds.agentAccessRoom,
                ListTile(
                  key: AgentSettingsKeys.agentAccessRoom(id),
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: withSemanticsId(
                    AgentSettingsIds.agentAccessRevoke,
                    IconButton(
                      key: AgentSettingsKeys.agentAccessRevoke(id),
                      icon: const BCIcon(BCIcons.x),
                      tooltip: l10n.agentAccessRevoke(name),
                      onPressed: () => _revoke(id),
                    ),
                  ),
                ),
              );
            }(),
          ]),
        ],
        ),
      ),
    );
  }
}
