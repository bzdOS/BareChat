// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/render/hub_view.dart
// purpose: Host of the hub plugin view: takes the version pointer from the
//   plugin room's state event and the view package from its media, checks them
//   with [Renderer] and draws them with `createHubWidgetLibrary()`.
// intent: the view of the hub arrives as data; a new pointer in the room
//   changes the open page without a new build. Never an empty screen and never
//   a crash: while there is no view (no pointer, or any failure) the page keeps
//   the local screen under a line saying the view has not arrived.
// contract: format in lib/widgets/hub/WIDGETS.md ("View delivery from the
//   plugin room"). Read only: nothing is sent to the room, widget events are
//   not wired.
// END_AI_HEADER

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:rfw/rfw.dart';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/preconditions.dart';
import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/version_pointer.dart';
import 'package:barechat/widgets/hub/hub_widget_library.dart';

/// The hub plugin's room: the fixed id the bridge seeds on every node.
const String kHubPluginRoomId = '!hubd-hub:hubd';

/// State event that carries the version pointer of the view (state key "").
const String kHubViewEventType = 'net.hubd.view';

const LibraryName _widgetsName = LibraryName(<String>['ui', 'widgets']);
const LibraryName _viewName = LibraryName(<String>['hub', 'view']);
final LocalWidgetLibrary _library = createHubWidgetLibrary();

/// The renderer's base containers are drawn by the library's own.
const Map<String, String> _baseContainers = <String, String>{
  'Column': 'HubColumn',
  'Row': 'HubRow',
};

/// Nested widgets of one package entry as an rfw call; null when the client has
/// no builder for some name in it. `HubFallback` entries are dropped.
// START_HUB_VIEW_CALLS
List<ConstructorCall>? _calls(List<Object?> entries) {
  final calls = <ConstructorCall>[];
  for (final entry in entries) {
    if (entry is! Map) return null;
    final type = _baseContainers[entry['type']] ?? entry['type'];
    if (type == 'HubFallback') continue;
    if (type is! String || !_library.widgets.containsKey(type)) return null;
    final data = entry['data'];
    final args = <String, Object?>{
      if (data is Map) ...data.cast<String, Object?>(),
    };
    final children = args['children'];
    if (children is List) {
      final nested = _calls(children);
      if (nested == null) return null;
      args['children'] = nested;
    }
    calls.add(ConstructorCall(type, args));
  }
  return calls;
}
// END_HUB_VIEW_CALLS

/// The page body of the hub plugin view. Re-reads the pointer whenever the
/// backend reports a sync.
class HubPluginView extends StatefulWidget {
  /// What the page shows until there is a view: the app's local hub screen.
  final Widget local;
  const HubPluginView({super.key, required this.local});

  @override
  State<HubPluginView> createState() => _HubPluginViewState();
}

class _HubPluginViewState extends State<HubPluginView> {
  final BareChatBackend _backend = BareChatBackend();
  final Runtime _runtime = Runtime();
  final DynamicContent _content = DynamicContent();

  /// The drawn view; null while there is none.
  List<Widget>? _view;

  /// A read ended without a view: [HubPluginView.local] is on screen. Both
  /// unset while the first read runs.
  bool _pending = false;

  /// Pointer content already drawn; a failed read is not remembered, so the
  /// next sync tries again.
  String? _drawn;
  bool _reading = false;
  bool _stale = false;

  @override
  void initState() {
    super.initState();
    _runtime.update(_widgetsName, _library);
    _backend.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    _backend.removeListener(_refresh);
    _runtime.dispose();
    super.dispose();
  }

  // START_HUB_VIEW_REFRESH
  /// purpose: one read at a time; a sync that lands during a read runs one more.
  Future<void> _refresh() async {
    if (_reading) {
      _stale = true;
      return;
    }
    _reading = true;
    try {
      do {
        _stale = false;
        await _read();
      } while (_stale && mounted);
    } finally {
      _reading = false;
    }
  }
  // END_HUB_VIEW_REFRESH

  // START_HUB_VIEW_READ
  /// purpose: pointer from the room, package from its media, checks, tree.
  Future<void> _read() async {
    try {
      final joined = _backend.rooms.any(
        (r) => r.id == kHubPluginRoomId && r.membership == BCMembership.join,
      );
      final raw = joined
          ? await _backend.getStateEvent(kHubPluginRoomId, kHubViewEventType)
          : null;
      final json = raw == null ? null : jsonDecode(raw);
      if (json is! Map<String, dynamic> || json.isEmpty) return _show();
      if (raw == _drawn) return;
      final pointer = VersionPointer.fromJson(json);
      if (pointer.mxcUris.isEmpty) return _show();
      final bytes = await Renderer.loadPackageFromMxc(
        pointer.mxcUris.first,
        fetch: _fetch,
      );
      final description = Renderer(pointer).describe(packageBytes: bytes);
      if (description == null) return _show();
      final view = <Widget>[];
      final declarations = <WidgetDeclaration>[];
      for (final w in description.widgets) {
        if (w.type == 'Text') {
          view.add(Text('${w.data}'));
          continue;
        }
        final calls = _calls(<Object?>[
          <String, Object?>{'type': w.type, 'data': w.data},
        ]);
        if (calls == null) return _show();
        if (calls.isEmpty) continue;
        final name = 'w${declarations.length}';
        declarations.add(WidgetDeclaration(name, null, calls.single));
        view.add(
          // The key carries the package hash: a new package is a new subtree.
          RemoteWidget(
            key: ValueKey<String>('${pointer.sha256}/$name'),
            runtime: _runtime,
            data: _content,
            widget: FullyQualifiedWidgetName(_viewName, name),
          ),
        );
      }
      if (view.isEmpty) return _show();
      if (!mounted) return;
      _runtime.update(
        _viewName,
        RemoteWidgetLibrary(const <Import>[Import(_widgetsName)], declarations),
      );
      _drawn = raw;
      setState(() {
        _view = view;
        _pending = false;
      });
    } catch (e, stack) {
      // Errors too: a package or a core answer of an unexpected shape throws
      // TypeError, and the page must stay a screen that the next sync can
      // replace.
      debugPrint('[HubPluginView] view not loaded: $e\n$stack');
      _show();
    }
  }
  // END_HUB_VIEW_READ

  /// The package bytes: the core downloads the media to a file (it owns the
  /// token), the read stops past the size limit. No file call blocks the UI.
  // START_HUB_VIEW_FETCH
  Future<Stream<List<int>>> _fetch(String mxcUri) async {
    final dir = await Directory.systemTemp.createTemp('bc_hub_view');
    try {
      final file = File('${dir.path}/package');
      final answer = await _backend.downloadMedia(<String, dynamic>{
        'mxc': mxcUri,
        'dest': file.path,
      });
      if (answer['error'] != null || !await file.exists()) {
        throw FileSystemException('media download failed: ${answer['error']}');
      }
      if (await file.length() > kMaxPackageSize) {
        throw PackageLimitExceeded(kMaxPackageSize);
      }
      return Stream<List<int>>.value(await file.readAsBytes());
    } finally {
      await dir.delete(recursive: true);
    }
  }
  // END_HUB_VIEW_FETCH

  /// No view to draw: the local screen until a later sync brings one.
  void _show() {
    _drawn = null;
    if (!mounted) return;
    setState(() {
      _view = null;
      _pending = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    if (view != null) {
      return Semantics(
        identifier: FleetHubIds.hubBoard,
        container: true,
        explicitChildNodes: true,
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: <Widget>[
            for (final w in view)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: w),
          ],
        ),
      );
    }
    if (!_pending) return const Center(child: CircularProgressIndicator());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Semantics(
          identifier: HubOverviewIds.viewPending,
          container: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: Text(
              L10n.of(context).agentHubViewPending,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
        Expanded(child: widget.local),
      ],
    );
  }
}
