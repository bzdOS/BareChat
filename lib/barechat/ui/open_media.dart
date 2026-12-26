// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: opening a message's media from a widget, saying so when it did not
/// open.
library;

import 'package:barechat/barechat/features/open_external.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/ui/snack_instead.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

/// Says so where [opening] a link outside the app comes to nothing.
Future<void> sayIfNotOpened(BuildContext context, Future<bool> opening) async {
  // taken before the wait: the widget may be gone by the time it ends
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = Localizations.of<L10n>(context, L10n);
  if (await opening) return;
  if (messenger == null || !messenger.mounted) return;
  messenger.showSnackBar(
    SnackBar(
      content: Text(l10n?.couldNotOpenLink ?? 'Could not open the link'),
    ),
  );
}

Future<void> openMediaOrSay(
  BuildContext context,
  String eventId,
  Map<String, dynamic>? content, {
  String? name,
}) async {
  // taken before the wait: the bubble may be gone by the time it ends
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = Localizations.of<L10n>(context, L10n);
  final result = await openEventMedia(eventId, content, name: name);
  if (messenger == null || !messenger.mounted) return;
  void say(String text, {Widget? content, SnackBarAction? action}) =>
      showInstead(
        messenger,
        SnackBar(content: content ?? Text(text), action: action),
      );
  switch (result) {
    case MediaOpening.opened:
      break;
    case MediaOpening.notFetched:
      say(l10n?.chatViewCouldNotOpenFile ?? 'Could not download this file');
    case MediaOpening.noProgram:
      say(
        l10n?.noAppAvailableToOpenFile ?? 'No app available to open this file',
      );
    case MediaOpening.notOpenable:
      final refusal =
          l10n?.chatViewFileTypeNotOpened ??
          "This kind of file isn't opened from the chat. You can save it.";
      // the name it would be saved under, one line as in the bubble
      final file = safeFileName(sentFileName(content, name) ?? '');
      say(
        refusal,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(file, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(refusal),
          ],
        ),
        action: SnackBarAction(
          label: l10n?.saveFile ?? 'Save file',
          onPressed: () async {
            try {
              final path = await saveEventMedia(eventId, content, name: name);
              if (messenger.mounted) {
                say(l10n?.imagePreviewSavedTo(path) ?? 'Saved to $path');
              }
            } catch (e) {
              if (messenger.mounted) {
                say(
                  l10n?.messageBubbleSaveFailed('$e') ?? 'Failed to save: $e',
                );
              }
            }
          },
        ),
      );
  }
}
