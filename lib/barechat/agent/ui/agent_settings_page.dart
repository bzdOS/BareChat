// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentSettingsIds, AgentSettingsKeys;
import 'package:barechat/barechat/ui/utils.dart';

/// Add, replace or remove the API key. The saved key is only ever shown masked.
class AgentSettingsPage extends StatefulWidget {
  final AgentStore? store;
  const AgentSettingsPage({super.key, this.store});

  @override
  State<AgentSettingsPage> createState() => _AgentSettingsPageState();
}

class _AgentSettingsPageState extends State<AgentSettingsPage> {
  late final AgentStore _store = widget.store ?? AgentStore.instance;
  final _controller = TextEditingController();
  String? _masked;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final k = await _store.readKey();
    if (mounted) setState(() => _masked = k == null ? null : AgentStore.mask(k));
  }

  Future<void> _save() async {
    final v = _controller.text.trim();
    if (v.isEmpty) return;
    await _store.saveKey(v);
    _controller.clear();
    await _reload();
  }

  Future<void> _remove() async {
    await _store.removeKey();
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.agentSettingsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            leading: const Icon(Icons.key),
            title: Text(l10n.agentKeyLabel),
            subtitle: withSemanticsId(AgentSettingsIds.agentKeyMasked, Text(
              _masked ?? l10n.agentKeyNotSet,
              key: AgentSettingsKeys.agentKeyMasked,
            )),
          ),
          withSemanticsId(AgentSettingsIds.agentKeyInput, TextField(
            key: AgentSettingsKeys.agentKeyInput,
            controller: _controller,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(labelText: l10n.agentKeyLabel),
          )),
          const SizedBox(height: 12),
          Row(
            children: [
              withSemanticsId(AgentSettingsIds.agentKeySave, FilledButton(
                key: AgentSettingsKeys.agentKeySave,
                onPressed: _save,
                child: Text(
                  _masked == null ? l10n.agentKeySave : l10n.agentKeyReplace,
                ),
              )),
              const SizedBox(width: 12),
              if (_masked != null)
                withSemanticsId(AgentSettingsIds.agentKeyRemove, OutlinedButton(
                  key: AgentSettingsKeys.agentKeyRemove,
                  onPressed: _remove,
                  child: Text(l10n.agentKeyRemove),
                )),
            ],
          ),
          const SizedBox(height: 16),
          Text(l10n.agentKeyNote),
        ],
      ),
    );
  }
}
