// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DIALOGS
/// purpose: Shared dialog widgets — input prompt, create room form.
// END_DIALOGS
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/material.dart';

class BCInputDialog extends StatefulWidget {
  final String title;
  final String label;
  final String hint;

  /// REQ-AUTH-026: mask input for password prompts (UIA retries, etc).
  final bool obscureText;

  /// REQ-EMOJI-004: pre-fill the field (e.g. sticker_manager.dart defaults
  /// a new pack's name to its .zip filename, still fully editable —
  /// including to a non-Latin name, since this is a plain TextField with
  /// no charset filtering).
  final String initialValue;
  const BCInputDialog({
    super.key,
    required this.title,
    required this.label,
    this.hint = '',
    this.obscureText = false,
    this.initialValue = '',
  });

  @override
  State<BCInputDialog> createState() => _BCInputDialogState();
}

class _BCInputDialogState extends State<BCInputDialog> {
  late final _controller = TextEditingController(text: widget.initialValue);
  late final _focusNode = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: hideValueFromSemantics(
        label: widget.label,
        tapFocuses: _focusNode,
        child: TextField(
          controller: _controller,
          focusNode: _focusNode,
          decoration: InputDecoration(
            labelText: widget.label,
            hintText: widget.hint,
          ),
          autofocus: true,
          obscureText: widget.obscureText,
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(L10n.of(context).cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('Ok'),
        ),
      ],
    );
  }
}

/// Create-space dialog (REQ-ROOM-001) — same shape as [BCCreateRoomDialog]
/// but requires a non-empty name, since a space is meaningless without one.
class BCCreateSpaceDialog extends StatefulWidget {
  const BCCreateSpaceDialog({super.key});

  @override
  State<BCCreateSpaceDialog> createState() => _BCCreateSpaceDialogState();
}

class _BCCreateSpaceDialogState extends State<BCCreateSpaceDialog> {
  final _nameCtrl = TextEditingController();
  final _topicCtrl = TextEditingController();
  final _invitesCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    _topicCtrl.dispose();
    _invitesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Space'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Spaces group related rooms together, like a folder.',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nameCtrl,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Space name',
              hintText: 'Required',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _topicCtrl,
            decoration: const InputDecoration(labelText: 'Topic (optional)'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _invitesCtrl,
            decoration: const InputDecoration(
              labelText: 'Invite users (comma-separated)',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(L10n.of(context).cancel),
        ),
        FilledButton(
          onPressed: _nameCtrl.text.trim().isEmpty
              ? null
              : () {
                  final invites = _invitesCtrl.text
                      .split(',')
                      .map((s) => s.trim())
                      .where((s) => s.isNotEmpty)
                      .toList();
                  Navigator.pop(context, (
                    name: _nameCtrl.text.trim(),
                    topic: _topicCtrl.text,
                    invites: invites,
                  ));
                },
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class BCCreateRoomDialog extends StatefulWidget {
  const BCCreateRoomDialog({super.key});

  @override
  State<BCCreateRoomDialog> createState() => _BCCreateRoomDialogState();
}

class _BCCreateRoomDialogState extends State<BCCreateRoomDialog> {
  final _nameCtrl = TextEditingController();
  final _topicCtrl = TextEditingController();
  final _invitesCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    _topicCtrl.dispose();
    _invitesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Group'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(labelText: 'Room name'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _topicCtrl,
            decoration: const InputDecoration(labelText: 'Topic (optional)'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _invitesCtrl,
            decoration: const InputDecoration(
              labelText: 'Invite users (comma-separated)',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(L10n.of(context).cancel),
        ),
        FilledButton(
          onPressed: () {
            final invites = _invitesCtrl.text
                .split(',')
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList();
            Navigator.pop(context, (
              name: _nameCtrl.text,
              topic: _topicCtrl.text,
              invites: invites,
            ));
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}
