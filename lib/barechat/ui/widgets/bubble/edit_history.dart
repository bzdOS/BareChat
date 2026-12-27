// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_EDIT_HISTORY
/// purpose: The edit history dialog.
// END_BUBBLE_EDIT_HISTORY
import 'dart:async';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;

/// local-history: lists every kept version of an edited message, original first.
Future<void> showEditHistoryDialog(BuildContext context, BCEvent event) {
  final l10n = Localizations.of<L10n>(context, L10n);
  final versions = event.editHistory;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: ChatKeys.xEditHistoryDialog,
      title: Text(l10n?.chatViewEditHistoryTitle ?? 'Edit history'),
      content: SizedBox(
        width: 360,
        child: ListView(
          addAutomaticKeepAlives: false,
          shrinkWrap: true,
          children: [
            for (var i = 0; i < versions.length; i++)
              Semantics(
                identifier: i == 0 ? ChatIds.xEditVersion : null,
                child: ListTile(
                  key: ChatKeys.xEditVersion(i),
                  title: Text('${versions[i]['body']}'),
                  subtitle: i == 0
                      ? Text(l10n?.chatViewEditHistoryOriginal ?? 'Original')
                      : null,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(MaterialLocalizations.of(ctx).closeButtonLabel),
        ),
      ],
    ),
  );
}
