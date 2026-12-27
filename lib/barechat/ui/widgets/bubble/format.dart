// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_FORMAT

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/locale_fallbacks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:intl/intl.dart' as intl;

String formatSize(num? bytes) {
  if (bytes == null || bytes < 0) return '';
  final v = bytes.toDouble();
  if (v < 1024) return '${v.toStringAsFixed(0)} B';
  if (v < 1024 * 1024) {
    final kb = v / 1024;
    return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB';
  }
  if (v < 1024 * 1024 * 1024) {
    final mb = v / (1024 * 1024);
    return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
  }
  final gb = v / (1024 * 1024 * 1024);
  return '${gb.toStringAsFixed(gb >= 100 ? 0 : 1)} GB';
}

/// Whether [text] is a content/fetch URL rather than a caption — used to
/// decide if an m.image body is a meaningful alt-text description.
bool isUrl(String text) =>
    text.startsWith('mxc://') ||
    text.startsWith('http://') ||
    text.startsWith('https://');

/// MIME type from the event's `info` block (e.g. 'application/pdf'),
/// or empty string when absent.
String fileMimeType(BCEvent event) {
  final mime = event.content?['info']?['mimetype'];
  if (mime is String && mime.isNotEmpty) return mime;
  return '';
}

/// REQ-E2EE-010: human "time left" label for the self-destruct countdown
/// badge, e.g. '45s', '3m', '2h', '1d'. [now] is a parameter rather than
/// reading `DateTime.now()` internally so this is unit-testable without a
/// real clock. Public (no leading underscore) so it can be exercised
/// directly from tests without going through a full widget pump.
String selfDestructLabel(DateTime expiresAt, DateTime now) {
  final remaining = expiresAt.difference(now);
  if (remaining.isNegative) return '0s';
  if (remaining.inSeconds < 60) return '${remaining.inSeconds}s';
  if (remaining.inMinutes < 60) return '${remaining.inMinutes}m';
  if (remaining.inHours < 24) return '${remaining.inHours}h';
  return '${remaining.inDays}d';
}

/// REQ-L10N-003/REQ-SMALL-003: the time under a message, as the design draws
/// it: the clock time in the locale's own 12h/24h convention. The day is on
/// the timeline's date separator, the full date in the tooltip.
String clockTime(DateTime dt, Locale locale) =>
    intl.DateFormat.jm(dateLocaleName(locale)).format(dt);

/// REQ-L10N-003/REQ-SMALL-003: full date/time for the timestamp tooltip,
/// e.g. 'Aug 2, 2:30 PM' in en_US or a 24h '2 août, 14:30'-style rendering
/// in fr_FR — via intl's [DateFormat] for [locale], which picks the
/// locale-appropriate month name, day/month order, and 12h/24h clock
/// convention, instead of the single hardcoded English/24h format this
/// used to always produce regardless of the device's locale.
String fullTimestamp(DateTime dt, Locale locale) {
  return '${intl.DateFormat.MMMd(dateLocaleName(locale)).format(dt)}, '
      '${intl.DateFormat.jm(dateLocaleName(locale)).format(dt)}';
}
