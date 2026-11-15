// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MEDIA_SHEET
/// purpose: Media attach bottom sheet for the chat composer.
///
/// REQ-FIND-008 (unified_media_picker_req): "Image from Gallery" and "Video"
/// used to be two separate entries, each opening a different single-file
/// picker. They're merged into one "Photos & Videos" entry backed by
/// image_picker's `pickMultipleMedia()`, which opens a single native picker
/// that lists (and lets the user multi-select from) both photos and videos
/// together — so this also covers multi-select for the gallery path
/// (REQ-CHAT-002, REQ-MEDIA-042, REQ-FIND-015) for free, rather than needing
/// a second, separate "select multiple" affordance. Camera stays its own
/// entry (a single capture, not a browsable library) and File stays separate
/// too (documents aren't part of the photo/video library the OS picker
/// surfaces), but both now also support selecting more than one item.
// END_MEDIA_SHEET
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

class BCMediaSheet extends StatelessWidget {
  final VoidCallback onCamera;
  final VoidCallback onMedia;
  final VoidCallback onFile;
  final VoidCallback onLocation;
  final VoidCallback onGif;

  /// REQ-CHAT-046/REQ-MISC-006: MSC3489 live/continuously-updating location
  /// share — a distinct entry from the pre-existing one-shot [onLocation]
  /// pin, gated by the same [showLocation] setting (a user who's opted out
  /// of location sharing entirely shouldn't see either).
  final VoidCallback onLiveLocation;

  /// REQ-MISC-006 (FC #64/#581/#1592/#2489): location sharing wasn't gated
  /// by any setting at all — always available from this sheet regardless
  /// of preference. Defaults to true (unchanged existing behavior) so this
  /// is opt-out, not opt-in; see requirements/settings.xml's
  /// `locationSharingEnabled` (Privacy section).
  final bool showLocation;

  /// REQ-MEDIA-052: the running `image_picker` backend has no camera
  /// delegate registered (real Linux/Windows desktop builds — see
  /// requirements/audit/media_files.xml's entry for this ID) can't
  /// possibly complete a camera capture; a `StateError` is guaranteed, not
  /// just possible. Rather than offer a capability known in advance to
  /// fail, the caller passes `false` here (computed from
  /// `ImagePicker().supportsImageSource(ImageSource.camera)`, following the
  /// same "check before offering" precedent as
  /// `ShareIntentHandler.isSupported`/`GalleryIntegration.isSupported`) and
  /// this sheet simply omits the tile — same pattern [showLocation]
  /// already uses. Defaults to true so every existing call site (Android/
  /// iOS/macOS, where a camera delegate IS registered) is unaffected.
  final bool showCamera;

  const BCMediaSheet({
    super.key,
    required this.onCamera,
    required this.onMedia,
    required this.onFile,
    required this.onLocation,
    required this.onLiveLocation,
    required this.onGif,
    this.showLocation = true,
    this.showCamera = true,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showCamera)
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Camera'),
              onTap: () {
                Navigator.pop(context);
                onCamera();
              },
            ),
          ListTile(
            leading: const Icon(Icons.perm_media),
            title: Text(l10n?.photos ?? 'Photos & Videos'),
            onTap: () {
              Navigator.pop(context);
              onMedia();
            },
          ),
          ListTile(
            leading: const Icon(Icons.attach_file),
            title: Text(l10n?.files ?? 'Files'),
            onTap: () {
              Navigator.pop(context);
              onFile();
            },
          ),
          if (showLocation) ...[
            ListTile(
              leading: const Icon(Icons.location_on),
              title: Text(l10n?.location ?? 'Location'),
              onTap: () {
                Navigator.pop(context);
                onLocation();
              },
            ),
            ListTile(
              leading: const Icon(Icons.location_history),
              title: Text(l10n?.chatViewLabelLiveLocation ?? 'Live Location'),
              onTap: () {
                Navigator.pop(context);
                onLiveLocation();
              },
            ),
          ],
          ListTile(
            leading: const Icon(Icons.gif_box),
            title: Text(l10n?.gif ?? 'GIF'),
            onTap: () {
              Navigator.pop(context);
              onGif();
            },
          ),
        ],
      ),
    );
  }
}
