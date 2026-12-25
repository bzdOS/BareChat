// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Attach-sheet entry for recording a video note (REQ-MEDIA-071).
import 'package:barechat/barechat/features/video_note.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// The "Video message" tile, or nothing where the camera is unsupported
/// (REQ-MEDIA-052: the action is absent, not broken).
class VideoNoteAttachTile extends StatelessWidget {
  final VoidCallback onRecord;
  final ImagePicker? picker;
  const VideoNoteAttachTile({super.key, required this.onRecord, this.picker});

  @override
  Widget build(BuildContext context) {
    if (!videoNoteSupported(picker)) return const SizedBox.shrink();
    final l10n = Localizations.of<L10n>(context, L10n);
    return withSemanticsId(
      ChatIds.attachVideoNote,
      ListTile(
        key: ChatKeys.attachVideoNote,
        leading: const BCIcon(BCIcons.video),
        title: Text(l10n?.videoNoteAttach ?? 'Video message'),
        onTap: () {
          Navigator.pop(context);
          onRecord();
        },
      ),
    );
  }
}
