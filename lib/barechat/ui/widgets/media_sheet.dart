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
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatIds, ChatKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

class BCMediaSheet extends StatelessWidget {
  final VoidCallback onCamera;
  final VoidCallback onMedia;
  final VoidCallback onFile;
  final VoidCallback onLocation;
  final VoidCallback onGif;

  /// Schedules the typed text; null while there is nothing to schedule, which
  /// leaves the entry visible and disabled.
  final VoidCallback? onScheduleSend;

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
  /// delegate registered (real Linux/Windows desktop builds) can't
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
    this.onScheduleSend,
    this.showLocation = true,
    this.showCamera = true,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    return SafeArea(
      // the entries scroll where the window is too short for all of them
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showCamera)
            Semantics(
              identifier: ChatIds.attachSheetCamera,
              child: ListTile(
                key: ChatKeys.attachSheetCamera,
                leading: const BCIcon(BCIcons.camera),
                title: Text(l10n?.attachSheetCamera ?? 'Camera'),
                onTap: () {
                  Navigator.pop(context);
                  onCamera();
                },
              ),
            ),
          Semantics(
            identifier: ChatIds.attachSheetPhotos,
            child: ListTile(
              key: ChatKeys.attachSheetPhotos,
              leading: const BCIcon(BCIcons.album),
              title: Text(l10n?.photos ?? 'Photos & Videos'),
              onTap: () {
                Navigator.pop(context);
                onMedia();
              },
            ),
          ),
          Semantics(
            identifier: ChatIds.attachSheetFiles,
            child: ListTile(
              key: ChatKeys.attachSheetFiles,
              leading: const BCIcon(BCIcons.clip),
              title: Text(l10n?.files ?? 'Files'),
              onTap: () {
                Navigator.pop(context);
                onFile();
              },
            ),
          ),
          if (showLocation) ...[
            Semantics(
              identifier: ChatIds.attachSheetLocation,
              child: ListTile(
                key: ChatKeys.attachSheetLocation,
                leading: const BCIcon(BCIcons.mapPin),
                title: Text(l10n?.location ?? 'Location'),
                onTap: () {
                  Navigator.pop(context);
                  onLocation();
                },
              ),
            ),
            Semantics(
              identifier: ChatIds.attachSheetLiveLocation,
              child: ListTile(
                key: ChatKeys.attachSheetLiveLocation,
                leading: const Icon(Icons.location_history_outlined),
                title: Text(l10n?.chatViewLabelLiveLocation ?? 'Live Location'),
                onTap: () {
                  Navigator.pop(context);
                  onLiveLocation();
                },
              ),
            ),
          ],
          Semantics(
            identifier: ChatIds.attachSheetGif,
            child: ListTile(
              key: ChatKeys.attachSheetGif,
              leading: const Icon(Icons.gif_box_outlined),
              title: Text(l10n?.gif ?? 'GIF'),
              onTap: () {
                Navigator.pop(context);
                onGif();
              },
            ),
          ),
          Semantics(
            identifier: ChatIds.attachSheetScheduleSend,
            child: ListTile(
              key: ChatKeys.attachSheetScheduleSend,
              leading: const BCIcon(BCIcons.clock),
              title: Text(
                l10n?.chatInputScheduleSendTooltip ?? 'Send later',
              ),
              enabled: onScheduleSend != null,
              onTap: () {
                Navigator.pop(context);
                onScheduleSend?.call();
              },
            ),
          ),
        ],
      )),
    );
  }
}
