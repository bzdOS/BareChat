// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: html_link
// PURPOSE: what a press on a link of a formatted_body runs.
// END_AI_HEADER

import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/features/open_external.dart';
import 'package:flutter/gestures.dart';

/// Tap recognizers of HTML links, reused across rebuilds. The spans are built
/// inside build(), where nothing can dispose what is created there; a fresh
/// recognizer per build would pile up. An idle one holds no timer or pointer
/// route, so keeping a bounded number (oldest dropped) is safe.
final Map<String, TapGestureRecognizer> _recognizers = {};

/// The recognizer of the link to [uri] in the message [owner]; [onLink] is
/// what a press does, without it the link leaves the app.
TapGestureRecognizer htmlLinkRecognizer(
  Uri uri,
  Object? owner,
  void Function(Uri uri)? onLink,
) {
  // one per link and owner: what a press does belongs to that message
  final key = '${identityHashCode(owner)} $uri';
  final r = _recognizers.remove(key) ?? TapGestureRecognizer();
  r.onTap = () => onLink != null
      ? onLink(uri)
      : uri.scheme == 'matrix'
      ? DeepLinkHandler.instance.follow(uri)
      : openOutside(uri);
  _recognizers[key] = r; // re-insert: most recently used last
  if (_recognizers.length > 256) {
    _recognizers.remove(_recognizers.keys.first);
  }
  return r;
}
