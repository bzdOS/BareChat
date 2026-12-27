// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DIALOGS
/// purpose: Shared dialog widgets — input prompt, create room form.
// END_DIALOGS
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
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

  /// What the confirming button says; "OK" when null.
  final String? okLabel;
  const BCInputDialog({
    super.key,
    required this.title,
    required this.label,
    this.hint = '',
    this.obscureText = false,
    this.initialValue = '',
    this.okLabel,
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
          child: Text(widget.okLabel ?? L10n.of(context).ok),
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
      title: Text(L10n.of(context).chatListNewSpaceMenuItem),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            L10n.of(context).newSpaceExplainer,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nameCtrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: L10n.of(context).newSpaceNameLabel,
              hintText: L10n.of(context).fieldRequiredHint,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _topicCtrl,
            decoration: InputDecoration(labelText: L10n.of(context).newGroupTopicLabel),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _invitesCtrl,
            decoration: InputDecoration(
              labelText: L10n.of(context).newGroupInvitesLabel,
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
          child: Text(L10n.of(context).create),
        ),
      ],
    );
  }
}

class BCCreateRoomDialog extends StatefulWidget {
  /// Initial position of the Encrypt switch: the caller passes the user's
  /// "encrypt new rooms by default" setting, so dialog and setting agree.
  final bool initialEncrypt;
  const BCCreateRoomDialog({super.key, this.initialEncrypt = true});

  @override
  State<BCCreateRoomDialog> createState() => _BCCreateRoomDialogState();
}

class _BCCreateRoomDialogState extends State<BCCreateRoomDialog> {
  final _nameCtrl = TextEditingController();
  final _topicCtrl = TextEditingController();
  final _invitesCtrl = TextEditingController();

  /// Starts from the caller's default; the choice is sent as the room's
  /// initial m.room.encryption state.
  late bool _encrypt = widget.initialEncrypt;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _topicCtrl.dispose();
    _invitesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.chatListNewGroupMenuItem),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameCtrl,
            decoration: InputDecoration(labelText: l10n.roomSettingsRoomName),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _topicCtrl,
            decoration: InputDecoration(labelText: l10n.newGroupTopicLabel),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _invitesCtrl,
            decoration: InputDecoration(labelText: l10n.newGroupInvitesLabel),
          ),
          withSemanticsId(
            DialogIds.newGroupEncryptSwitch,
            SwitchListTile(
              key: DialogKeys.newGroupEncryptSwitch,
              contentPadding: EdgeInsets.zero,
              value: _encrypt,
              onChanged: (v) => setState(() => _encrypt = v),
              title: Text(l10n.newGroupEncryptLabel),
              subtitle: Text(l10n.newGroupEncryptHint),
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
              encrypt: _encrypt,
            ));
          },
          child: Text(l10n.create),
        ),
      ],
    );
  }
}
