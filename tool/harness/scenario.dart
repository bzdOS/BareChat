// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Core scenario model for the BareChat requirements harness.
///
/// A [Scenario] is a declared object, not a code path: it states which
/// `REQ-` IDs it verifies, which [Participant]s it needs, and runs a body
/// that reports PASS/FAIL/BLOCKED per assertion via a [ScenarioContext].
///
/// Why this exists (see the task brief this was built from): three real
/// defects escaped BareChat's existing suites because (1) a single FFI
/// handle was used to "prove" a two-party protocol, (2) there was no UI
/// layer at all so a false on-screen claim was invisible, and (3) results
/// were printed prose, not structured evidence, so BLOCKED and PASS were
/// indistinguishable in the audit trail. This model exists to make each of
/// those mistakes structurally harder, not just discouraged in review.
library;

/// What kind of driver a participant needs. `api` participants get their
/// own independent `barechat_core` FFI handle (own on-disk store, own
/// device) — see `ffi_client.dart`. `ui` participants drive an already
/// running Flutter app instance over the Dart VM Service — see
/// `ui_client.dart`.
enum ParticipantKind { api, ui }

/// A participant a scenario needs before it can run. Declaring these
/// up front (rather than a scenario body just reaching for however many
/// clients it feels like creating) is what makes "one client asked to prove
/// two-party behaviour" a structural, checkable property instead of
/// something a reviewer has to notice by reading the body.
class ParticipantSpec {
  final String id;
  final ParticipantKind kind;
  const ParticipantSpec(this.id, this.kind);

  @override
  String toString() => '$id:${kind.name}';
}

/// Requirement IDs that are inherently two-party: they describe something
/// only observable when a SECOND, independent party receives/reads/sees
/// what the first party produced. A scenario that claims to cover one of
/// these with fewer than two participants is a scenario-authoring bug —
/// caught by [Scenario.validate], not by a reviewer's judgement call.
///
/// This is a deliberately small, explicit allowlist, not a classifier over
/// all ~385 requirements (out of scope for this pass — see the harness
/// report for what a full classification would take). Entries here are the
/// ones this pass's two proving scenarios actually touch, plus their
/// obvious siblings already visible in tool/e2e_server_check.dart's own
/// REQ- coverage.
const Set<String> kTwoPartyRequirements = {
  'REQ-E2EE-003', // decrypt-on-receive: sender always holds its own session
  'REQ-E2EE-004', // per-room encryption indicators: meaningless with 1 party
  'REQ-E2EE-001', // device verification: verifies ANOTHER device/user
  'REQ-E2EE-008', // cross-account trust: same
  'REQ-CHAT-050', // SAS verification UX: same
};

/// PASS/FAIL are the two outcomes every existing suite has. BLOCKED is the
/// one this harness adds as a first-class citizen: "could not establish
/// whether this requirement holds" (missing homeserver feature, environment
/// precondition never met, race that never resolved) must never render the
/// same as "asserted and held". Every BLOCKED carries [reason].
enum Verdict { pass, fail, blocked }

class StepResult {
  final String description;
  final Verdict verdict;
  final String? reason;
  final DateTime at;
  StepResult(this.description, this.verdict, [this.reason])
      : at = DateTime.now().toUtc();

  Map<String, Object?> toJson() => {
        'description': description,
        'verdict': verdict.name,
        if (reason != null) 'reason': reason,
        'at': at.toIso8601String(),
      };
}

/// Accumulates [StepResult]s during a scenario body. `check`/`blocked` are
/// the only ways to record an outcome — there is no way to "print a PASS"
/// without it becoming structured evidence.
class ScenarioContext {
  final List<StepResult> steps = [];
  final void Function(String) log;
  ScenarioContext(this.log);

  void check(String description, bool ok, {String? reasonIfFail}) {
    final v = ok ? Verdict.pass : Verdict.fail;
    steps.add(StepResult(description, v, ok ? null : reasonIfFail));
    log('${ok ? 'PASS' : 'FAIL'}  $description'
        '${(!ok && reasonIfFail != null) ? ' — $reasonIfFail' : ''}');
  }

  /// Records a BLOCKED outcome: the assertion could not be evaluated at
  /// all (missing precondition, environment limit, a race that never
  /// resolved within budget). [reason] is required — an unexplained BLOCKED
  /// is exactly the "empty log read as a pass" failure mode this exists to
  /// prevent.
  void blocked(String description, String reason) {
    steps.add(StepResult(description, Verdict.blocked, reason));
    log('BLOCKED  $description — $reason');
  }
}

class Scenario {
  final String id;
  final String title;
  final List<String> reqIds;
  final List<ParticipantSpec> participants;
  final Future<void> Function(ScenarioContext ctx, Map<String, Object> clients)
      body;

  const Scenario({
    required this.id,
    required this.title,
    required this.reqIds,
    required this.participants,
    required this.body,
  });

  /// Structural check: any declared reqId that is known two-party must have
  /// >= 2 declared participants. Returns a human-readable problem, or null
  /// if the scenario is well-formed.
  String? validate() {
    final twoParty = reqIds.where(kTwoPartyRequirements.contains).toList();
    if (twoParty.isNotEmpty && participants.length < 2) {
      return 'scenario "$id" claims two-party requirement(s) '
          '${twoParty.join(", ")} but declares only '
          '${participants.length} participant(s) '
          '(${participants.map((p) => p.id).join(", ")}) — a single-party '
          'scenario cannot prove a two-party requirement; this is exactly '
          'how REQ-E2EE-003 was mis-verified previously';
    }
    return null;
  }
}
