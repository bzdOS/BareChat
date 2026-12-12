// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_runner.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Auto-detected defaults with user overrides kept in preferences.
class HubConfigStore {
  static const _k = ['agent_hub_dir', 'agent_hub_node', 'agent_hub_bin', 'agent_hub_git'];
  // START_MRGD_CARRIER_PREFS
  // purpose: Persist the mrgd carrier env contract so hub git calls carry it.
  static const _m = ['agent_hub_mrgd_hs', 'agent_hub_mrgd_token', 'agent_hub_mrgd_room', 'agent_hub_mrgd_user', 'agent_hub_mrgd_self', 'agent_hub_mrgd_configured'];
  // END_MRGD_CARRIER_PREFS

  static String defaultNode() {
    final h = Platform.localHostname.toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]'), '-');
    return h.isEmpty ? 'device' : h;
  }

  static Future<HubConfig> load() async {
    final p = await SharedPreferences.getInstance();
    final dir = p.getString(_k[0]) ?? '${(await getApplicationSupportDirectory()).path}/hub';
    final base = HubConfig.detect(hubDir: dir, node: p.getString(_k[1]) ?? defaultNode());
    final hub = p.getString(_k[2]) ?? base.hubBin;
    return HubConfig(
      hubDir: dir,
      node: base.node,
      hubBin: hub,
      gitBin: p.getString(_k[3]) ?? base.gitBin,
      bashBin: base.bashBin,
      syncScript: HubConfig.locateSyncScript(hubBin: hub),
      syncVia: p.getBool(_m[5]) == true ? 'mrgd' : null,
      mrgdGitHs: p.getString(_m[0]),
      mrgdGitToken: p.getString(_m[1]),
      mrgdGitRoom: p.getString(_m[2]),
      mrgdGitUser: p.getString(_m[3]),
      mrgdGitSelf: p.getString(_m[4]),
    );
  }

  static Future<void> save({String? dir, String? node, String? hubBin, String? gitBin}) async {
    final p = await SharedPreferences.getInstance();
    final v = [dir, node, hubBin, gitBin];
    for (var i = 0; i < 4; i++) {
      final s = v[i]?.trim();
      if (s == null || s.isEmpty) {
        await p.remove(_k[i]);
      } else {
        await p.setString(_k[i], s);
      }
    }
  }

  // START_MRGD_CARRIER_ENSURE
  // purpose: On first successful device-to-server connect, add the mrgd carrier
  // remote next to origin (never replace origin) and persist the env contract
  // (MRGD_GIT_HS/TOKEN/ROOM/USER/SELF) for hub git calls. Idempotent.
  static Future<void> ensureCarrierRemote({
    required String homeserver,
    required String token,
    required String userId,
    String? hubDir,
    String remoteName = 'mrgd',
  }) async {
    final p = await SharedPreferences.getInstance();
    final dir = hubDir ?? p.getString(_k[0]) ?? '${(await getApplicationSupportDirectory()).path}/hub';
    final node = p.getString(_k[1]) ?? defaultNode();
    final room = 'mrgd-git-transport-${node.toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]'), '-')}';
    final hs = homeserver.trim().isEmpty ? 'http://127.0.0.1:8448' : homeserver.trim();
    final cfg = HubConfig.detect(hubDir: dir, node: node).copyWith(
      syncVia: remoteName,
      mrgdGitHs: hs,
      mrgdGitToken: token,
      mrgdGitRoom: room,
      mrgdGitUser: userId,
      mrgdGitSelf: node,
    );
    // Persist env contract for later hub git/mesh-sync calls.
    await p.setString(_m[0], hs);
    await p.setString(_m[1], token);
    await p.setString(_m[2], room);
    await p.setString(_m[3], userId);
    await p.setString(_m[4], node);
    await p.setBool(_m[5], true);
    // Add carrier remote next to origin; idempotent (add then set-url).
    final runner = HubRunner(cfg);
    await runner.setCarrierRemote(remoteName, 'mrgd://$room');
  }
  // END_MRGD_CARRIER_ENSURE
}
