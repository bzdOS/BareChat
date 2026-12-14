// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_PRECONDITIONS
/// purpose: Предусловия рендера (§2.4, §3.1 ADR) — все до первого
///   пикселя: (1) sha256 пакета вида сверяется с указателем ДО рендера;
///   (2) null в данных запрещён — отсутствие значения, не null;
///   (3) лимиты размера и глубины пакета соблюдены. Нарушение любого —
///   текстовый фолбэк, никогда пустой экран.
// END_PRECONDITIONS
import 'dart:convert';
import 'package:crypto/crypto.dart';

/// Лимит размера пакета вида (байт).
const int kMaxPackageSize = 1024 * 1024;
/// Лимит глубины вложенности данных вида.
const int kMaxDataDepth = 32;

/// Нарушение одного предусловия рендера.
class PreconditionViolation {
  final String rule;
  final String detail;
  PreconditionViolation(this.rule, this.detail);
}

/// Проверка предусловий рендера. Пустой список — рендер разрешён.
List<PreconditionViolation> verifyPreconditions({
  required List<int> packageBytes,
  required String pointerSha256,
  required dynamic dataDoc,
}) {
  final violations = <PreconditionViolation>[];

  if (packageBytes.length > kMaxPackageSize) {
    violations.add(PreconditionViolation(
      'package_size',
      'пакет ${packageBytes.length} байт превышает лимит $kMaxPackageSize',
    ));
  }

  final digest = sha256.convert(packageBytes).toString();
  if (digest != pointerSha256) {
    violations.add(PreconditionViolation(
      'package_sha256',
      'хеш пакета $digest не совпадает с указателем $pointerSha256',
    ));
  }

  final depthViolations = <PreconditionViolation>[];
  _checkNoNull(dataDoc, 0, depthViolations);
  violations.addAll(depthViolations);
  return violations;
}

int _checkNoNull(dynamic value, int depth, List<PreconditionViolation> out) {
  if (depth > kMaxDataDepth) {
    out.add(PreconditionViolation(
      'data_depth',
      'глубина $depth превышает лимит $kMaxDataDepth',
    ));
    return depth;
  }
  if (value == null) {
    out.add(PreconditionViolation('no_null', 'null в данных запрещён'));
    return depth;
  }
  if (value is List<dynamic>) {
    for (final element in value) {
      _checkNoNull(element, depth + 1, out);
    }
  } else if (value is Map<dynamic, dynamic>) {
    for (final element in value.values) {
      _checkNoNull(element, depth + 1, out);
    }
  }
  return depth;
}

String packageSha256(List<int> bytes) => sha256.convert(bytes).toString();
