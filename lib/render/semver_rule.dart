// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_SEMVER_RULE
/// purpose: Правило отображения «одно число ↔ semver» (§3.1): версия
///   набора виджетов — одно значение в двух представлениях. Число =
///   major·10000 + minor·100 + patch (minor, patch ≤ 99), производное от
///   semver; единственный источник числа — semver. Число, расходящееся с
///   производным от semver, — повреждение: рендер не начинается,
///   текстовый фолбэк. Здесь же совместимость версий: клиент рисует
///   описание, только если мажор набора тот же и версия клиента не старше
///   требуемой указателем; иначе — текст из описания, не пустой экран.
// END_SEMVER_RULE

import 'dart:core';

final RegExp _semverRe = RegExp(
  r'^(\d+)\.(\d+)\.(\d+)(?:-([\w.\-]+))?(?:\+([\w.\-]+))?$',
);

/// Семантическая версия с контролем: minor, patch ≤ 99.
class Semver {
  final int major;
  final int minor;
  final int patch;
  final String? pre;
  final String? build;

  Semver(this.major, this.minor, this.patch, {this.pre, this.build});

  /// Числовое представление: major·10000 + minor·100 + patch.
  int get asNumber => major * 10000 + minor * 100 + patch;

  /// Порядок версий: сначала major, затем minor, затем patch.
  int compareTo(Semver other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  /// Версия [have] не старше [need].
  bool atLeast(Semver need) => compareTo(need) >= 0;

  @override
  String toString() {
    var s = '$major.$minor.$patch';
    if (pre != null) s += '-$pre';
    if (build != null) s += '+$build';
    return s;
  }

  static Semver? tryParse(String text) {
    final match = _semverRe.firstMatch(text);
    if (match == null) return null;
    final major = int.parse(match.group(1)!);
    final minor = int.parse(match.group(2)!);
    final patch = int.parse(match.group(3)!);
    if (minor > 99 || patch > 99) return null;
    return Semver(
      major,
      minor,
      patch,
      pre: match.group(4),
      build: match.group(5),
    );
  }
}

/// Число версии набора, производное от semver (единственный источник):
/// major·10000 + minor·100 + patch; null для неразборчивой версии. Этим числом
/// пользуются, когда явного числа в данных/указателе нет.
int? widgetSetNumber(String version) => Semver.tryParse(version)?.asNumber;

/// Результат сверки числа с семантической версией.
enum SemverCheck { ok, divergence, unparseable }

/// Сверка «число ↔ semver»: число, если задано, должно совпадать с
/// производным от semver; иначе — повреждение.
SemverCheck checkNumberVsSemver(String version, int? number) {
  final semver = Semver.tryParse(version);
  if (semver == null) return SemverCheck.unparseable;
  if (number == null) return SemverCheck.ok;
  return number == semver.asNumber ? SemverCheck.ok : SemverCheck.divergence;
}

/// Хватает ли клиенту версии набора: мажор совпадает и версия клиента не
/// ниже требуемой указателем. Неразборчивая версия — не хватает.
bool widgetSetSupported({required String required, required String client}) {
  final need = Semver.tryParse(required);
  final have = Semver.tryParse(client);
  if (need == null || have == null) return false;
  return need.major == have.major && have.atLeast(need);
}
