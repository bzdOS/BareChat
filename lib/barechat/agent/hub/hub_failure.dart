// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_failure.dart
// purpose: How a failure of the hub is told to a person: a phrase of the app's
//   language chosen by the core's `kind` field, which says what to do, and the
//   core's own words in a window the person opens and copies from.
// intent: nothing is read out of the text of an error. Of a kind the app does
//   not know, or none, the core's words themselves are shown.
// END_AI_HEADER

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum HubFailureKind {
  noLink('offline'),
  silent('silent'),
  address('address'),
  revoked('revoked'),
  refused('refused'),
  serverKey('server-key'),
  noSpace('no-space'),
  keyLocked('key-locked'),
  joined('joined'),
  record('record'),
  busy('busy'),
  readOnly('read-only'),
  conflict('conflict'),
  local('local');

  /// The core's word of the kind.
  final String word;
  const HubFailureKind(this.word);
}

// START_HUB_FAILURE_KIND
/// purpose: the core's `kind` of a verdict or of a failed call, as one of the
///   app's; null for what the app does not know.
HubFailureKind? hubFailureKind(String? kind) =>
    HubFailureKind.values.where((k) => k.word == kind).firstOrNull;
// END_HUB_FAILURE_KIND

// START_HUB_FAILURE_TEXT
/// purpose: what the screen says of a failure: the sentences of its kind, else
///   [message], else that the details tell it.
String hubFailureText(L10n l10n, String? kind, String? message) =>
    switch (hubFailureKind(kind)) {
      HubFailureKind.noLink => l10n.hubFailNoLink,
      HubFailureKind.silent => l10n.hubFailSilent,
      HubFailureKind.address => l10n.hubFailAddress,
      HubFailureKind.revoked => l10n.hubFailRevoked,
      HubFailureKind.refused => l10n.hubFailRefused,
      HubFailureKind.serverKey => l10n.hubFailServerKey,
      HubFailureKind.noSpace => l10n.hubFailNoSpace,
      HubFailureKind.keyLocked => l10n.hubFailKeyLocked,
      HubFailureKind.joined => l10n.hubFailJoined,
      HubFailureKind.record => l10n.hubFailRecord,
      HubFailureKind.busy => l10n.hubFailBusy,
      HubFailureKind.readOnly => l10n.hubFailReadOnly,
      HubFailureKind.conflict => l10n.hubFailConflict,
      HubFailureKind.local => l10n.hubFailLocal,
      null =>
        message == null || message.trim().isEmpty ? l10n.hubFailOther : message,
    };
// END_HUB_FAILURE_TEXT

// START_HUB_FAILURE_WORD
/// purpose: the one word of a connection that carries no changes, the same on
///   the hub page and on the chat list's line; null while it may carry them.
String? hubFailureWord(L10n l10n, HubSyncState sync) {
  if (sync.revoked) return l10n.hubKeyRevoked;
  if (sync.refusal != null) return l10n.hubStateRefused;
  return null;
}
// END_HUB_FAILURE_WORD

// START_HUB_FAILURE_DETAILS
/// purpose: the core's words about a failure, to read and to send on.
Future<void> showHubDetails(BuildContext context, String text) =>
    showDialog<void>(
      context: context,
      builder: (context) {
        final l10n = L10n.of(context);
        return AlertDialog(
          title: Text(l10n.hubDetails),
          content: Semantics(
            identifier: HubOverviewIds.errorDetailsText,
            container: true,
            child: SingleChildScrollView(child: SelectableText(text)),
          ),
          actions: [
            Semantics(
              identifier: HubOverviewIds.errorDetailsCopy,
              button: true,
              child: TextButton(
                onPressed: () => Clipboard.setData(ClipboardData(text: text)),
                child: Text(l10n.copy),
              ),
            ),
            Semantics(
              identifier: HubOverviewIds.errorDetailsClose,
              button: true,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  MaterialLocalizations.of(context).closeButtonLabel,
                ),
              ),
            ),
          ],
        );
      },
    );
// END_HUB_FAILURE_DETAILS
