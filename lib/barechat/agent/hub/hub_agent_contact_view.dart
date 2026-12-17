// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_AGENT_CONTACT_VIEW
// purpose: Agent-contact screen of the hub plugin view for the rfw renderer.
// intent: Show one agent contact with its tool/step rows, a one-tap "task in hub"
//   action, and an honest sync status line. This is the only hub surface kept in the
//   Matrix client (agent contact + sync in chat list context); the hub itself is
//   rendered by the rfw plugin, not as Matrix rooms.
// contract: Regions carry FleetHubIds semantics identifiers and the task button
//   carries FleetHubKeys.hubTaskButton; colours come only from BCPalette.of(context).
//   Presentational: no backend, no MCP call, no network read in build. onHubTask
//   reports the tap to the host.
// invariant: Same tree renders in light and dark palettes; no Matrix room model.
// END_HUB_AGENT_CONTACT_VIEW

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:flutter/material.dart';

class HubAgentStep {
  final String tool;
  final String detail;
  final String duration;
  final String tone;
  const HubAgentStep({
    required this.tool,
    required this.detail,
    required this.duration,
    this.tone = 'acc',
  });
}

class HubAgentContactData {
  final String name;
  final String title;
  final String status;
  final String stepsTitle;
  final String hubButtonLabel;
  final bool online;
  final String syncLabel;
  final List<HubAgentStep> steps;
  const HubAgentContactData({
    required this.name,
    required this.title,
    required this.status,
    required this.stepsTitle,
    required this.hubButtonLabel,
    required this.online,
    required this.syncLabel,
    required this.steps,
  });
}

const hubAgentContactDemo = HubAgentContactData(
  name: 'dev-1',
  title: 'исполнитель',
  status: 'на связи',
  stepsTitle: 'Шаги и инструменты',
  hubButtonLabel: 'задача в хаб',
  online: false,
  syncLabel: 'не подключено · показан последний снимок',
  steps: [
    HubAgentStep(tool: 'чтение', detail: 'проверка очереди', duration: '0,2 с', tone: 'acc'),
    HubAgentStep(tool: 'правка', detail: 'фиксация статуса', duration: '0,8 с', tone: 'blue'),
    HubAgentStep(tool: 'тест', detail: 'прогон проверки', duration: '2,1 с', tone: 'violet'),
  ],
);

Color _toneFg(BCPalette p, String tone) => switch (tone) {
      'blue' => p.blue,
      'violet' => p.violet,
      'red' => p.red,
      'amber' => p.amber,
      'slate' => p.slate,
      _ => p.acc,
    };

/// Sync status line for the chat list / agent screen. Honest: reflects the real
/// connectivity mode, never claims sync when offline.
class HubSyncStatusLine extends StatelessWidget {
  final bool online;
  final String label;
  const HubSyncStatusLine({super.key, required this.online, required this.label});

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final color = online ? p.acc : p.amber;
    final bg = online ? p.accSoft : p.amberSoft;
    final icon = online ? Icons.cloud_done_outlined : Icons.cloud_off_outlined;
    return Semantics(
      identifier: FleetHubIds.sync,
      container: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class HubAgentContactCard extends StatelessWidget {
  final String name;
  final String title;
  final String status;
  const HubAgentContactCard({super.key, required this.name, required this.title, required this.status});

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final initial = name.isNotEmpty ? name[0] : '?';
    return Semantics(
      identifier: FleetHubIds.agentContact,
      container: true,
      button: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: p.sur,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: p.bd),
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: p.blueSoft, shape: BoxShape.circle),
              child: Text(initial, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: p.blue)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: p.ink),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text('$title · $status', style: TextStyle(fontSize: 11, color: p.ink2),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: p.ink3),
          ],
        ),
      ),
    );
  }
}

/// Agent chat visual: step/tool rows, sync status, and one-tap "task in hub".
/// No MCP backend: [onHubTask] only reports the tap to the host.
class HubAgentContactView extends StatelessWidget {
  final HubAgentContactData data;
  final VoidCallback? onHubTask;
  const HubAgentContactView({super.key, required this.data, this.onHubTask});

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(title: Text(data.name), backgroundColor: p.bg1, foregroundColor: p.ink),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          HubAgentContactCard(name: data.name, title: data.title, status: data.status),
          const SizedBox(height: 10),
          HubSyncStatusLine(online: data.online, label: data.syncLabel),
          const SizedBox(height: 14),
          Text(data.stepsTitle,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(height: 10),
          for (final step in data.steps)
            Semantics(
              identifier: FleetHubIds.agentStep,
              container: true,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                decoration: BoxDecoration(
                  color: p.sur,
                  border: Border(bottom: BorderSide(color: p.bd)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.bolt, size: 15, color: _toneFg(p, step.tone)),
                    const SizedBox(width: 8),
                    Text(step.tool, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.ink)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(step.detail, style: TextStyle(fontSize: 11.5, color: p.ink2),
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    const SizedBox(width: 8),
                    Text(step.duration, style: TextStyle(fontSize: 10.5, color: p.ink3)),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 16),
          Semantics(
            identifier: FleetHubIds.hubTaskButton,
            button: true,
            child: ElevatedButton.icon(
              key: const ValueKey<String>('fleet_hub_task_button'),
              onPressed: onHubTask,
              icon: const Icon(Icons.add_task, size: 18),
              label: Text(data.hubButtonLabel),
              style: ElevatedButton.styleFrom(
                backgroundColor: p.acc,
                foregroundColor: p.accInk,
                minimumSize: const Size(0, 44),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
