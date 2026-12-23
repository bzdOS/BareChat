// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_failure.dart
// purpose: How a failure of the hub is told to a person: a phrase of the app's
//   language chosen by the core's `kind` field, and the core's own words in a
//   window the person opens and copies from.
// intent: nothing is read out of the text of an error. A kind the app does not
//   know, or none, is "other".
// END_AI_HEADER

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum HubFailureKind {
  noLink,
  silent,
  address,
  revoked,
  refused,
  serverKey,
  noSpace,
  keyLocked,
  joined,
  record,
  busy,
  readOnly,
  other,
}

// START_HUB_FAILURE_KIND
/// purpose: the core's `kind` of a verdict or of a failed call, as one of the
///   app's. `local` and what the app does not know are "other".
HubFailureKind hubFailureKind(String? kind) => switch (kind) {
  'offline' => HubFailureKind.noLink,
  'silent' => HubFailureKind.silent,
  'address' => HubFailureKind.address,
  'revoked' => HubFailureKind.revoked,
  'refused' => HubFailureKind.refused,
  'server-key' => HubFailureKind.serverKey,
  'no-space' => HubFailureKind.noSpace,
  'key-locked' => HubFailureKind.keyLocked,
  'joined' => HubFailureKind.joined,
  'record' => HubFailureKind.record,
  'busy' => HubFailureKind.busy,
  'read-only' => HubFailureKind.readOnly,
  _ => HubFailureKind.other,
};
// END_HUB_FAILURE_KIND

// START_HUB_FAILURE_TEXT
/// purpose: the phrase of a kind, written to stand after a colon.
String hubFailureText(L10n l10n, HubFailureKind kind) => switch (kind) {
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
  HubFailureKind.other => l10n.hubFailOther,
};
// END_HUB_FAILURE_TEXT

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
