// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_FORMAT

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/l10n/l10n.dart';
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

/// REQ-L10N-003/REQ-SMALL-003: relative "2m ago" style timestamp. The
/// relative *wording* ('just now'/'m ago'/'h ago'/'d ago') goes through
/// [l10n] (lib/l10n/intl_en.arb's `justNow`/`minutesAgo`/`hoursAgo`/
/// `daysAgo` keys) instead of hardcoded English literals when available —
/// see those ARB entries' `@`-metadata for the exact ICU plural forms.
/// [l10n] is nullable (see its call site's doc comment: the generated
/// `L10n` delegate is deferred-loaded, so it may genuinely not have
/// resolved yet on a widget's very first frame) — the `??` fallback on
/// each branch below is the exact same English literal this function
/// always returned before this pass, so a null [l10n] is a no-op, not a
/// regression. Once a message is more than a week old this falls back to
/// an absolute day/month, which goes through [DateFormat] for [locale]
/// instead of a hardcoded 'D/M' (e.g. that reads as day-then-month in
/// most locales, but month-then-day in e.g. en_US).
String relativeTime(DateTime dt, Locale locale, L10n? l10n) {
  final diff = DateTime.now().difference(dt);
  if (diff.inSeconds < 60) return l10n?.justNow ?? 'just now';
  if (diff.inMinutes < 60)
    return l10n?.minutesAgo(diff.inMinutes) ?? '${diff.inMinutes}m ago';
  if (diff.inHours < 24)
    return l10n?.hoursAgo(diff.inHours) ?? '${diff.inHours}h ago';
  if (diff.inDays < 7)
    return l10n?.daysAgo(diff.inDays) ?? '${diff.inDays}d ago';
  return intl.DateFormat.Md(locale.toString()).format(dt);
}

/// REQ-L10N-003/REQ-SMALL-003: full date/time for the timestamp tooltip,
/// e.g. 'Aug 2, 2:30 PM' in en_US or a 24h '2 août, 14:30'-style rendering
/// in fr_FR — via intl's [DateFormat] for [locale], which picks the
/// locale-appropriate month name, day/month order, and 12h/24h clock
/// convention, instead of the single hardcoded English/24h format this
/// used to always produce regardless of the device's locale.
String fullTimestamp(DateTime dt, Locale locale) {
  final tag = locale.toString();
  return '${intl.DateFormat.MMMd(tag).format(dt)}, ${intl.DateFormat.jm(tag).format(dt)}';
}
