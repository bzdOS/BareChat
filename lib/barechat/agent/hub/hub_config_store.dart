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
}
