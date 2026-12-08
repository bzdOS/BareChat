// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Compile-time switch for the hub overview view (HubOverviewPage and the app
/// bar button that opens it from the agent chat).
///
/// BareChat 0.6 ships Matrix chat and agents. The hub view is unfinished, so
/// it stays out of release builds: the button is not built at all unless the
/// app is built with `--dart-define=BARECHAT_HUB_VIEW=true`. The hub code and
/// the hub agent tools are untouched.
const bool kHubViewEnabled = bool.fromEnvironment('BARECHAT_HUB_VIEW');
