// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_MENU_MEDIA_TILES

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/ui/widgets/bubble/facts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/location_content.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleMenuMediaTiles on BCMessageBubbleInputs {
  /// Image, sticker, voice, video and location actions.
  List<Widget> mediaTiles(BuildContext context, {required BuildContext ctx, required L10n? l10n, required String locationLabel, required String menuGeoUri}) => [
      if (event.messageType == 'm.image')
        ListTile(
          leading: const BCIcon(BCIcons.link),
          title: Text(
            l10n?.chatViewCopyImageUrlAction ?? 'Copy image URL',
          ),
          onTap: () {
            Clipboard.setData(
              ClipboardData(
                text: resolveMxc(
                  event.content?['url']?.toString() ?? '',
                ),
              ),
            );
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewImageUrlCopiedMessage ??
                      'Image URL copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      if (event.messageType == 'm.image' &&
          event.body != null &&
          event.body!.isNotEmpty &&
          !isUrl(event.body!))
        Tooltip(
          message:
              l10n?.chatViewCopyAltTextTooltip ??
              'Copy the image description',
          child: ListTile(
            leading: const Icon(Icons.notes_outlined),
            title: Text(
              l10n?.chatViewCopyAltTextAction ?? 'Copy alt text',
            ),
            onTap: () {
              Clipboard.setData(ClipboardData(text: event.body!));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewAltTextCopiedMessage ??
                        'Alt text copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
      if (event.messageType == 'm.sticker')
        Tooltip(
          message:
              l10n?.chatViewCopyStickerUrlTooltip ??
              'Copy the sticker image URL',
          child: ListTile(
            leading: const BCIcon(BCIcons.image),
            title: Text(
              l10n?.chatViewCopyStickerUrlAction ??
                  'Copy sticker URL',
            ),
            onTap: () {
              Clipboard.setData(
                ClipboardData(
                  text: resolveMxc(
                    event.content?['url']?.toString() ?? '',
                  ),
                ),
              );
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewStickerUrlCopiedMessage ??
                        'Sticker URL copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
      if (event.messageType == 'm.sticker')
        Tooltip(
          message:
              l10n?.chatViewSaveStickerTooltip ??
              'Save this sticker to your personal collection for quick reuse',
          child: ListTile(
            leading: const BCIcon(BCIcons.bookmark),
            title: Text(
              l10n?.chatViewSaveStickerAction ?? 'Save sticker',
            ),
            onTap: () async {
              final url = resolveMxc(
                event.content?['url']?.toString() ?? '',
              );
              Navigator.pop(ctx);
              if (url.isEmpty) return;
              final alreadySaved = AppState().savedStickers.contains(
                url,
              );
              await AppState().addSavedSticker(url);
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    alreadySaved
                        ? (l10n?.messageStickerAlreadySaved ?? 'Already in your saved stickers')
                        : (l10n?.messageStickerSaved ?? 'Sticker saved'),
                  ),
                  duration: const Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
      if (event.messageType == 'm.sticker' &&
          event.body != null &&
          event.body!.isNotEmpty &&
          !isUrl(event.body!))
        ListTile(
          leading: const Icon(Icons.notes_outlined),
          title: Text(
            l10n?.chatViewCopyStickerAltAction ?? 'Copy sticker alt',
          ),
          onTap: () {
            Clipboard.setData(ClipboardData(text: event.body!));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewStickerAltCopiedMessage ??
                      'Sticker alt copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      if (event.messageType == 'm.audio')
        ListTile(
          leading: const BCIcon(BCIcons.link),
          title: Text(
            l10n?.chatViewCopyAudioUrlAction ?? 'Copy audio URL',
          ),
          onTap: () {
            Clipboard.setData(
              ClipboardData(
                text: resolveMxc(
                  event.content?['url']?.toString() ?? '',
                ),
              ),
            );
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewAudioUrlCopiedMessage ??
                      'Audio URL copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      if (event.messageType == 'm.video')
        ListTile(
          leading: const BCIcon(BCIcons.link),
          title: Text(
            l10n?.chatViewCopyVideoUrlAction ?? 'Copy video URL',
          ),
          onTap: () {
            Clipboard.setData(
              ClipboardData(
                text: resolveMxc(
                  event.content?['url']?.toString() ?? '',
                ),
              ),
            );
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewVideoUrlCopiedMessage ??
                      'Video URL copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      if (event.messageType == 'm.video')
        Tooltip(
          message:
              l10n?.chatViewDownloadVideoTooltip ??
              'Downloads and saves the video to your device — the saved path is shown in the confirmation',
          child: ListTile(
            leading: const BCIcon(BCIcons.download),
            title: Text(
              l10n?.chatViewDownloadVideoAction ?? 'Download video',
            ),
            onTap: () async {
              Navigator.pop(ctx);
              // REQ-MEDIA-013: write the video to device storage from
              // within the app (matching the "Save image"/"Save file"
              // actions) instead of only handing the URL off to the
              // OS/browser via launchUrl.
              try {
                final String path;
                final file = event.content?['file'];
                if (file is Map) {
                  final decryptedPath =
                      await EncryptedMediaCache.resolve(
                        event.id,
                        file.cast<String, dynamic>(),
                      );
                  if (decryptedPath == null)
                    throw Exception('decrypt failed');
                  path = await saveLocalFileToDisk(
                    decryptedPath,
                    extensionHint: '.mp4',
                    suggestedName: event.body,
                  );
                } else {
                  final url = resolveMxc(
                    event.content?['url']?.toString() ?? '',
                  );
                  path = await saveImageToDisk(url);
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.imagePreviewSavedTo(path) ?? 'Saved to $path')),
                  );
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.messageBubbleSaveFailed('$e') ?? 'Failed to save: $e')),
                  );
                }
              }
            },
          ),
        ),
      // REQ-CHAT-046/REQ-MISC-006: this block used to be gated on
      // `m.location` alone — extended to `m.beacon` position updates
      // too (their geo URI lives at a different content path, ruma's
      // nested `org.matrix.msc3488.location.uri` rather than a
      // top-level `geo_uri` key; see [menuGeoUri] and
      // message_bubble.dart's own beacon-rendering comment for why).
      if (event.messageType == 'm.location' ||
          beaconEventTypes.contains(event.eventType)) ...[
        Tooltip(
          message:
              l10n?.chatViewCopyGeoUriTooltip ?? 'Copy the geo link',
          child: ListTile(
            leading: const Icon(Icons.my_location_outlined),
            title: Text(
              l10n?.chatViewCopyGeoUriAction ?? 'Copy geo URI',
            ),
            onTap: () {
              Clipboard.setData(ClipboardData(text: menuGeoUri));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewGeoUriCopiedMessage ??
                        'Geo URI copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
        ListTile(
          leading: const Icon(Icons.my_location_outlined),
          title: Text(
            l10n?.chatViewCopyCoordinatesAction ?? 'Copy coordinates',
          ),
          onTap: () {
            Clipboard.setData(ClipboardData(text: menuGeoUri));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewCoordinatesCopiedMessage ??
                      'Coordinates copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
        if (locationLabel.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.label_outline),
            title: Text(
              l10n?.chatViewCopyLocationLabelAction ??
                  'Copy location label',
            ),
            onTap: () {
              Clipboard.setData(ClipboardData(text: locationLabel));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewLocationLabelCopiedMessage ??
                        'Location label copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        Tooltip(
          message:
              l10n?.chatViewCopyLocationUrlTooltip ??
              'Copy the map link',
          child: ListTile(
            leading: const BCIcon(BCIcons.link),
            title: Text(
              l10n?.chatViewCopyLocationUrlAction ??
                  'Copy location URL',
            ),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: osmUrl(menuGeoUri)),
              );
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewLocationUrlCopiedMessage ??
                        'Location URL copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
        // REQ-CHAT-046/REQ-MISC-006: the primary way to view a
        // location is now tapping the bubble itself (opens the
        // in-app map — see _LocationContent's `onTap`); this stays
        // as the explicit "still open externally too" action, same
        // as this app already offers for other media (e.g. a
        // video's fallback external-player launch).
        ListTile(
          leading: const Icon(Icons.map_outlined),
          title: Text(l10n?.openInMaps ?? 'Open in Maps'),
          onTap: () {
            Navigator.pop(ctx);
            openOsm(menuGeoUri);
          },
        ),
      ],
  ];

  /// File attachment actions.
  List<Widget> fileTiles(BuildContext context, {required BuildContext ctx, required L10n? l10n, required String mimeType}) => [
      if (event.messageType == 'm.file') ...[
        // Visible ListTile title already states this, so no Tooltip
        // on top of it (would just repeat the same words).
        ListTile(
          leading: const BCIcon(BCIcons.link),
          title: Text(
            l10n?.chatViewCopyFileUrlAction ?? 'Copy file URL',
          ),
          onTap: () {
            Clipboard.setData(
              ClipboardData(
                text: resolveMxc(
                  event.content?['url']?.toString() ?? '',
                ),
              ),
            );
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewFileUrlCopied ?? 'File URL copied',
                ),
                duration: const Duration(seconds: 2),
              ),
            );
          },
        ),
        ListTile(
          leading: const BCIcon(BCIcons.external),
          title: Text(l10n?.open ?? 'Open'),
          onTap: () async {
            Navigator.pop(ctx);
            final file = event.content?['file'];
            if (file is Map) {
              final path = await EncryptedMediaCache.resolve(
                event.id,
                file.cast<String, dynamic>(),
              );
              if (path != null) await launchUrl(Uri.file(path));
              return;
            }
            final url = resolveMxc(
              event.content?['url']?.toString() ?? '',
            );
            if (await canLaunchUrl(Uri.parse(url)))
              await launchUrl(Uri.parse(url));
          },
        ),
        Tooltip(
          message:
              l10n?.chatViewSaveFileTooltip ??
              'Downloads and saves the file to your device — the saved path is shown in the confirmation',
          child: ListTile(
            leading: const BCIcon(BCIcons.download),
            title: Text(l10n?.saveFile ?? 'Save file'),
            onTap: () async {
              Navigator.pop(ctx);
              try {
                final String path;
                final file = event.content?['file'];
                if (file is Map) {
                  final decryptedPath =
                      await EncryptedMediaCache.resolve(
                        event.id,
                        file.cast<String, dynamic>(),
                      );
                  if (decryptedPath == null)
                    throw Exception('decrypt failed');
                  path = await saveLocalFileToDisk(
                    decryptedPath,
                    suggestedName: event.body,
                  );
                } else {
                  final url = resolveMxc(
                    event.content?['url']?.toString() ?? '',
                  );
                  path = await saveImageToDisk(url);
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.imagePreviewSavedTo(path) ?? 'Saved to $path')),
                  );
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.messageBubbleSaveFailed('$e') ?? 'Failed to save: $e')),
                  );
                }
              }
            },
          ),
        ),
        if (mimeType.isNotEmpty)
          ListTile(
            leading: const BCIcon(BCIcons.info),
            title: Text(
              l10n?.chatViewCopyMimeTypeAction ?? 'Copy MIME type',
            ),
            onTap: () {
              Clipboard.setData(ClipboardData(text: mimeType));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewMimeTypeCopiedMessage ??
                        'MIME type copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
      ],
  ];
}
