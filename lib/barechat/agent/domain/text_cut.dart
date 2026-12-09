// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// [t] with every run of whitespace turned into one space, cut to [max]
/// characters (the cut ends in "…").
String oneLine(String t, int max) => cutText(t.replaceAll(RegExp(r'\s+'), ' '), max);

/// [t] trimmed and cut to [max] characters (the cut ends in "…"); line breaks
/// stay.
String cutText(String t, int max) {
  final s = t.trim();
  return s.length <= max ? s : '${s.substring(0, max - 1).trimRight()}…';
}
