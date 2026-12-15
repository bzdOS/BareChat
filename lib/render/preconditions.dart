// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_PRECONDITIONS
/// purpose: Предусловия рендера (§2.4, §3.1 ADR) — все до первого
///   пикселя: (1) sha256 пакета вида сверяется с указателем ДО рендера;
///   (2) null в данных запрещён — отсутствие значения, не null;
///   (3) лимиты размера и глубины пакета соблюдены. Чтение mxc-вложения
///   ограничено по размеру на потоке: сверх лимита байты не читаются.
///   Нарушение любого — текстовый фолбэк, никогда пустой экран.
// END_PRECONDITIONS
import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';

/// Лимит размера пакета вида (байт).
const int kMaxPackageSize = 1024 * 1024;

/// Лимит глубины вложенности данных вида.
const int kMaxDataDepth = 32;

/// Лимит глубины вложенности JSON пакета описания.
const int kMaxPackageDepth = 32;

/// Пакет больше лимита: лишние байты не буферизуются.
class PackageLimitExceeded implements Exception {
  final int maxSize;
  PackageLimitExceeded(this.maxSize);

  @override
  String toString() => 'PackageLimitExceeded: пакет больше $maxSize байт';
}

/// Читает поток байтов не больше [maxSize]: при превышении — ошибка
/// [PackageLimitExceeded], остаток потока отменяется и не буферизуется.
Future<List<int>> readAllLimited(
  Stream<List<int>> stream, {
  int maxSize = kMaxPackageSize,
}) {
  final bytes = <int>[];
  final done = Completer<List<int>>();
  late final StreamSubscription<List<int>> subscription;
  subscription = stream.listen(
    (chunk) {
      if (bytes.length + chunk.length > maxSize) {
        if (!done.isCompleted) {
          done.completeError(PackageLimitExceeded(maxSize));
          scheduleMicrotask(() => subscription.cancel().ignore());
        }
        return;
      }
      bytes.addAll(chunk);
    },
    onDone: () {
      if (!done.isCompleted) done.complete(bytes);
    },
    onError: (Object error, StackTrace stackTrace) {
      if (!done.isCompleted) done.completeError(error, stackTrace);
    },
    cancelOnError: true,
  );
  return done.future;
}

/// Максимальная глубина JSON-скобок вне строк. Считается по байтам ДО
/// разбора: разбор глубокого документа сам по себе не безопасен.
int jsonMaxDepth(List<int> bytes) {
  final text = utf8.decode(bytes, allowMalformed: true);
  var depth = 0;
  var maxDepth = 0;
  var inString = false;
  var escaped = false;
  for (final unit in text.codeUnits) {
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (unit == 0x5C) {
        escaped = true;
      } else if (unit == 0x22) {
        inString = false;
      }
      continue;
    }
    if (unit == 0x22) {
      inString = true;
    } else if (unit == 0x5B || unit == 0x7B) {
      depth++;
      if (depth > maxDepth) maxDepth = depth;
    } else if ((unit == 0x5D || unit == 0x7D) && depth > 0) {
      depth--;
    }
  }
  return maxDepth;
}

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
    violations.add(
      PreconditionViolation(
        'package_size',
        'пакет ${packageBytes.length} байт превышает лимит $kMaxPackageSize',
      ),
    );
  }

  final digest = sha256.convert(packageBytes).toString();
  if (digest != pointerSha256) {
    violations.add(
      PreconditionViolation(
        'package_sha256',
        'хеш пакета $digest не совпадает с указателем $pointerSha256',
      ),
    );
  }

  final packageDepth = jsonMaxDepth(packageBytes);
  if (packageDepth > kMaxPackageDepth) {
    violations.add(
      PreconditionViolation(
        'package_depth',
        'глубина пакета $packageDepth превышает лимит $kMaxPackageDepth',
      ),
    );
  }

  final depthViolations = <PreconditionViolation>[];
  _checkNoNull(dataDoc, 0, depthViolations);
  violations.addAll(depthViolations);
  return violations;
}

int _checkNoNull(dynamic value, int depth, List<PreconditionViolation> out) {
  if (depth > kMaxDataDepth) {
    out.add(
      PreconditionViolation(
        'data_depth',
        'глубина $depth превышает лимит $kMaxDataDepth',
      ),
    );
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
