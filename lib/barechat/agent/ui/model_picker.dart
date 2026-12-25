// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AGENT_MODEL_PICKER
// purpose: Dialog to choose an LLM model from a loaded list or by typing its name (REQ-MISC-036).
// intent: Same picker for the settings page and the chat header; manual entry is always available because a provider's list call can fail.
// END_AGENT_MODEL_PICKER

import 'dart:async';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatIds, AgentChatKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// purpose: Localized label of an effort level.
/// input: l10n; e.
/// output: String.
/// sideEffects: none.
String agentEffortText(L10n l10n, AgentEffort e) => switch (e) {
  AgentEffort.auto => l10n.agentEffortAuto,
  AgentEffort.low => l10n.agentEffortLow,
  AgentEffort.medium => l10n.agentEffortMedium,
  AgentEffort.high => l10n.agentEffortHigh,
  AgentEffort.xhigh => l10n.agentEffortXhigh,
  AgentEffort.max => l10n.agentEffortMax,
};

/// purpose: The semantics id of one entry of the reasoning-effort menu.
/// input: e: AgentEffort.
/// output: String - the id that carries the effort value (stand scenarios).
/// sideEffects: none.
String _effortOptionId(AgentEffort e) => switch (e) {
  AgentEffort.auto => AgentChatIds.agentEffortOptionAuto,
  AgentEffort.low => AgentChatIds.agentEffortOptionLow,
  AgentEffort.medium => AgentChatIds.agentEffortOptionMedium,
  AgentEffort.high => AgentChatIds.agentEffortOptionHigh,
  AgentEffort.xhigh => AgentChatIds.agentEffortOptionXhigh,
  AgentEffort.max => AgentChatIds.agentEffortOptionMax,
};

/// purpose: Why the model list did not come, in the words the chat uses for a
///   failed send; null when the error does not say.
String? _failureReason(L10n l10n, Object e) => switch (e) {
  AgentException(kind: AgentErrorKind.badKey) => l10n.agentErrorBadKey,
  AgentException(kind: AgentErrorKind.network) => l10n.agentErrorNetwork,
  AgentException(kind: AgentErrorKind.http, :final status) =>
    l10n.agentErrorHttp(status ?? 0),
  AgentException(kind: AgentErrorKind.noSubscription) =>
    l10n.agentErrorNoSubscription,
  _ => null,
};

/// purpose: Ask the user for a model name.
/// input: context; models: ids to offer (may be empty); load: fetches the ids while the dialog is already open (a failure shows why and a retry); current: preselected id; note: other reason text shown above the manual field (e.g. no key saved); provider/onProvider/noKey: when [onProvider] is given the dialog also offers every provider (those in [noKey] marked "no key"); choosing one calls [onProvider] and closes the dialog with null so the caller can reopen it for the new provider.
/// output: `Future<String?>` - chosen model id, null when dismissed or the provider was changed.
/// sideEffects: shows a dialog.
Future<String?> showAgentModelPicker(
  BuildContext context, {
  List<String> models = const [],
  Future<List<String>> Function()? load,
  String? current,
  String? note,
  AgentEffort? effort,
  void Function(AgentEffort)? onEffort,
  AgentProvider? provider,
  Set<AgentProvider> noKey = const {},
  void Function(AgentProvider)? onProvider,
}) {
  final l10n = L10n.of(context);
  var eff = effort ?? AgentEffort.auto;
  final controller = TextEditingController(text: current ?? '');
  // The field opens with the current model in it; the list is filtered only
  // by what the user types, so every model is offered until then.
  var typed = false;
  // The dialog never waits for the network: a provider that is slow or cannot
  // be reached must not leave the tap with nothing to show for it.
  var list = models;
  var loading = false;
  Object? failure;
  StateSetter? update;
  BuildContext? dialog;
  void refresh() {
    if (dialog?.mounted ?? false) update?.call(() {});
  }

  Future<void> fetch() async {
    loading = true;
    failure = null;
    refresh();
    try {
      list = await load!();
    } catch (e) {
      failure = e;
    }
    loading = false;
    refresh();
  }

  if (load != null) unawaited(fetch());
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        update = setState;
        dialog = ctx;
        final q = typed ? controller.text.trim().toLowerCase() : '';
        final shown = [
          for (final m in list)
            if (q.isEmpty || m.toLowerCase().contains(q)) m,
        ];
        final free = [
          for (final m in shown)
            if (provider != null && isFreeModel(provider, m)) m,
        ];
        final paid = [
          for (final m in shown)
            if (!free.contains(m)) m,
        ];
        Widget tile(String m) => withSemanticsId(
          AgentChatIds.agentModelOption,
          ListTile(
            key: AgentChatKeys.agentModelOption(m),
            dense: true,
            title: Text(m),
            selected: m == current,
            onTap: () => Navigator.of(ctx).pop(m),
          ),
        );
        return AlertDialog(
          title: withSemanticsId(
            AgentChatIds.agentModelPicker,
            Text(l10n.agentModelPickTitle),
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (onProvider != null)
                  InputDecorator(
                    decoration: InputDecoration(
                      labelText: l10n.agentProviderLabel,
                    ),
                    child: withSemanticsId(
                      AgentChatIds.agentProviderSelect,
                      DropdownButton<AgentProvider>(
                        icon: const BCIcon(BCIcons.chevD),
                        key: AgentChatKeys.agentProviderSelect,
                        value: provider,
                        isExpanded: true,
                        isDense: true,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final p in AgentProvider.values)
                            DropdownMenuItem(
                              value: p,
                              child: Text(
                                noKey.contains(p)
                                    ? '${p.title} (${l10n.agentProviderNoKey})'
                                    : p.title,
                              ),
                            ),
                        ],
                        onChanged: (p) {
                          if (p == null) return;
                          if (p != provider) onProvider(p);
                          Navigator.of(ctx).pop();
                        },
                      ),
                    ),
                  ),
                if (loading) const LinearProgressIndicator(),
                if (failure case final e?) ...[
                  withSemanticsId(
                    AgentChatIds.agentModelFailed,
                    Text(
                      l10n.agentModelLoadFailed,
                      key: AgentChatKeys.agentModelFailed,
                    ),
                  ),
                  if (_failureReason(l10n, e) case final why?)
                    withSemanticsId(
                      AgentChatIds.agentModelFailedWhy,
                      Text(why, key: AgentChatKeys.agentModelFailedWhy),
                    ),
                  withSemanticsId(
                    AgentChatIds.agentModelRetry,
                    TextButton(
                      key: AgentChatKeys.agentModelRetry,
                      onPressed: fetch,
                      child: Text(l10n.retry),
                    ),
                  ),
                ],
                if (note != null) Text(note),
                if (onEffort != null)
                  InputDecorator(
                    decoration: InputDecoration(labelText: l10n.agentEffortLabel),
                    child: withSemanticsId(
                      AgentChatIds.agentEffortSelect,
                      DropdownButton<AgentEffort>(
                        icon: const BCIcon(BCIcons.chevD),
                        key: AgentChatKeys.agentEffortSelect,
                        value: eff,
                        isExpanded: true,
                        isDense: true,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final e in AgentEffort.values)
                            DropdownMenuItem(
                              value: e,
                              child: withSemanticsId(
                                _effortOptionId(e),
                                Text(agentEffortText(l10n, e)),
                              ),
                            ),
                        ],
                        onChanged: (e) {
                          if (e == null) return;
                          setState(() => eff = e);
                          onEffort(e);
                        },
                      ),
                    ),
                  ),
                withSemanticsId(
                  AgentChatIds.agentModelManual,
                  TextField(
                    key: AgentChatKeys.agentModelManual,
                    controller: controller,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) => setState(() => typed = true),
                    decoration: InputDecoration(
                      labelText: l10n.agentModelManual,
                    ),
                  ),
                ),
                if (shown.isNotEmpty)
                  Flexible(
                    child: SizedBox(
                      height: 260,
                      child: ListView(
                        children: [
                          if (free.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Text(
                                l10n.agentModelFreeSection,
                                style: Theme.of(ctx).textTheme.labelLarge,
                              ),
                            ),
                            for (final m in free) tile(m),
                            const Divider(),
                          ],
                          for (final m in paid) tile(m),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            withSemanticsId(
              AgentChatIds.agentModelUse,
              FilledButton(
                key: AgentChatKeys.agentModelUse,
                onPressed: controller.text.trim().isEmpty
                    ? null
                    : () => Navigator.of(ctx).pop(controller.text.trim()),
                child: Text(l10n.agentModelUse),
              ),
            ),
          ],
        );
      },
    ),
  );
}
