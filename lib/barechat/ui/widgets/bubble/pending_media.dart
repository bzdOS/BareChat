// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_PENDING_MEDIA
/// purpose: The picture of an own image or video that is not on the server
///   yet (held bytes, else the queue's file). It goes inside the same widget
///   the delivered media uses, so delivery changes neither size nor padding.
// END_BUBBLE_PENDING_MEDIA
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:flutter/material.dart';

/// An image or video event with no server source yet.
bool isPendingMedia(BCEvent event) {
  if (event.messageType != 'm.image' && event.messageType != 'm.video') {
    return false;
  }
  if (event.content?['url'] != null || event.content?['file'] != null) {
    return false;
  }
  return event.status != BCEventStatus.sent ||
      event.content?['x_local_media'] != null;
}

class PendingPicture extends StatelessWidget {
  final BCEvent event;

  /// Shown when there is no picture to show.
  final Widget fallback;
  const PendingPicture({
    super.key,
    required this.event,
    required this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    final held = OutgoingPreview.of(event);
    if (held != null && event.content?['x_local_media'] == null) {
      return _picture(held);
    }
    final video = event.messageType == 'm.video';
    final local = event.content?[video ? 'x_local_thumbnail' : 'x_local_media'];
    final without = held != null ? _picture(held) : fallback;
    if (local is! String) return without;
    final file = <String, dynamic>{'url': local};
    return FutureBuilder<String?>(
      future: EncryptedMediaCache.resolve(event.id, {
        ...file,
        'room_id': ?EncryptedMediaCache.roomOf(event.id),
      }),
      initialData: EncryptedMediaCache.known(file),
      builder: (context, snapshot) {
        final path = snapshot.data ?? EncryptedMediaCache.known(file);
        if (path == null) return without;
        return _picture(
          OutgoingPreview.file(path),
          under: held,
          onShown: () => OutgoingPreview.keepFile(event, path),
        );
      },
    );
  }

  Widget _picture(
    ImageProvider source, {
    ImageProvider? under,
    VoidCallback? onShown,
  }) => Image(
    image: source,
    width: double.infinity,
    fit: BoxFit.contain,
    gaplessPlayback: true,
    frameBuilder: (context, child, frame, sync) {
      if (frame != null || sync) {
        onShown?.call();
        return child;
      }
      return under == null
          ? child
          : Image(image: under, width: double.infinity, fit: BoxFit.contain);
    },
    errorBuilder: (context, _, _) => fallback,
  );
}

/// Name and size: all there is to show of a picture without its bytes.
class PendingName extends StatelessWidget {
  final BCEvent event;
  final Color color;
  const PendingName({super.key, required this.event, required this.color});

  @override
  Widget build(BuildContext context) {
    final size = event.content?['info']?['size'];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        BCIcon(BCIcons.image, size: 24, color: color),
        const SizedBox(width: BCTokens.space8),
        Flexible(
          child: Text(
            [event.body ?? '', if (size is num) formatSize(size)].join('\n'),
            style: TextStyle(fontSize: BCTokens.sizeBody, color: color),
          ),
        ),
      ],
    );
  }
}

/// A video without a poster: the icon the delivered one shows.
class PendingPosterMissing extends StatelessWidget {
  const PendingPosterMissing({super.key});

  @override
  Widget build(BuildContext context) => Center(
    child: BCIcon(
      BCIcons.video,
      size: 32,
      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.6),
    ),
  );
}
