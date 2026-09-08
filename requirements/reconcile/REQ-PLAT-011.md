<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
# REQ-PLAT-011 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PLAT-011`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Debian packages: .deb builds published for x86_64 and aarch64 | DEVICE-TODO | DEVICE-TODO | Requires real package publishing and installation. Audit evidence shows `scripts/build-deb.sh` and CI workflow. |
| C2 | Play Store: delivered Android package sized per CPU architecture (not one oversized universal APK) | DEVICE-TODO | DEVICE-TODO | Requires real Play Store. Audit evidence shows appbundle build + Fastlane deploy. |
| C3 | Linux archives: tar.gz builds published for x64 and arm64 | DEVICE-TODO | DEVICE-TODO | Requires real package publishing. Audit evidence shows CI matrix build. Re-checked this pass: `.github/workflows/release.yaml` `build_linux` job genuinely has `strategy.matrix.arch: [x64, arm64]` (release.yaml:58-90), running the arm64 leg on `ubuntu-24.04-arm` and producing `fluffychat-linux-${{ matrix.arch }}.tar.gz` for each — so arm64 is not merely aspirational, it's a real matrix leg building a real arm64 bundle, same as x64. What remains genuinely unverifiable from this host: whether that workflow has ever actually run against a real GitHub release (`git remote -v` / `gh release list` -> "no git remotes found" — this checkout has no GitHub remote at all, so there is no live release to inspect for actually-published assets). The clause is about *published* artifacts, and publication can't be observed without a real remote; stays DEVICE-TODO for that reason specifically, not because arm64 is missing from the build definition. |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | All clauses require real distribution channels |

## Duplicates
None.

## ESCALATE
None.

## Notes
Distribution channel verification is inherently a release/CI concern, not a widget-test concern.

SUMMARY: REQ-PLAT-011 clauses=3 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=3 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
