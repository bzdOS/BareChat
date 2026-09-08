// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Executes [Scenario]s and emits machine-readable [ScenarioResult]s.
///
/// Provenance (property 6 of the harness brief) is attached HERE, once, to
/// every result — not left to each scenario author to remember: build id,
/// server, accounts used, a timestamp. A scenario supplies the
/// accounts/server it actually used via [ScenarioContext] extras (kept
/// deliberately minimal — see `main.dart` for how a scenario reports its
/// account list).
library;

import 'dart:convert';
import 'dart:io';

import 'scenario.dart';

class ScenarioResult {
  final Scenario scenario;
  final Verdict overall; // pass iff every step passed and none blocked/failed
  final List<StepResult> steps;
  final Map<String, Object?> provenance;
  final String? crashDetail; // non-null if the scenario body threw

  ScenarioResult(this.scenario, this.steps, this.provenance, this.crashDetail)
      : overall = crashDetail != null
            ? Verdict.blocked
            : steps.isEmpty
                ? Verdict.blocked
                : steps.any((s) => s.verdict == Verdict.fail)
                    ? Verdict.fail
                    : steps.any((s) => s.verdict == Verdict.blocked)
                        ? Verdict.blocked
                        : Verdict.pass;

  Map<String, Object?> toJson() => {
        'scenarioId': scenario.id,
        'title': scenario.title,
        'reqIds': scenario.reqIds,
        'participants': scenario.participants
            .map((p) => {'id': p.id, 'kind': p.kind.name})
            .toList(),
        'overall': overall.name,
        if (crashDetail != null) 'crash': crashDetail,
        'steps': steps.map((s) => s.toJson()).toList(),
        'provenance': provenance,
      };
}

/// Static provenance fields common to a whole run (build id, server) — see
/// `main.dart` for how these are gathered (`devctl.py build-id`, the
/// `--server` flag).
class RunProvenance {
  final String buildId;
  final String server;
  final DateTime startedAt;
  RunProvenance({required this.buildId, required this.server})
      : startedAt = DateTime.now().toUtc();

  Map<String, Object?> toJson() => {
        'buildId': buildId,
        'server': server,
        'startedAt': startedAt.toIso8601String(),
      };
}

Future<ScenarioResult> runScenario(
  Scenario scenario,
  RunProvenance run,
  Map<String, Object> clients, {
  Map<String, Object?> extraProvenance = const {},
}) async {
  final invalid = scenario.validate();
  if (invalid != null) {
    return ScenarioResult(
      scenario,
      [],
      {...run.toJson(), ...extraProvenance},
      invalid,
    );
  }
  final ctx = ScenarioContext((line) => stdout.writeln(line));
  String? crash;
  try {
    await scenario.body(ctx, clients);
  } catch (e, st) {
    crash = '$e\n$st';
    stdout.writeln('BLOCKED  scenario "${scenario.id}" crashed: $e');
  }
  return ScenarioResult(
    scenario,
    ctx.steps,
    {...run.toJson(), ...extraProvenance},
    crash,
  );
}

void writeResultsJson(String path, List<ScenarioResult> results) {
  final file = File(path);
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ')
        .convert({'results': results.map((r) => r.toJson()).toList()}),
  );
}
