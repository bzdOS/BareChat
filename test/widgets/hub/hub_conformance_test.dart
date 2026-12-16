// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_CONFORMANCE_TEST
/// purpose: Conformance of the hub plugin view package with the client
///   renderer: the SAME description, parsed by the client model, keeps the
///   server's tree, uses only names of the client vocabulary (or HubFallback),
///   and every name has a registered builder. The canonical dump is compared
///   byte for byte against a committed reference, so any drift on either side
///   fails.
/// intent: one package, one view. Platform independence is by construction:
///   pure Dart, UTF-8 JSON, no fonts, no screen, no rfw Runtime.
/// fixture: test/widgets/hub/fixtures/hub_view_package.json is the REAL
///   hub_view_package output of plugins/hub (hub-widgets 1.0.0) over the
///   fixture hub catalog; its sha256 d15588a1...f6f1 equals the pointer's.
///   Not synthetic: the bytes are the server's, the pointer is the server's.
/// accepted: the test is green; sema; private greps empty.
// END_HUB_CONFORMANCE_TEST
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/render/preconditions.dart';
import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/version_pointer.dart';
import 'package:barechat/widgets/hub/hub_widget_library.dart';
import 'package:barechat/widgets/hub/widget_vocab.dart';

const String _fixtures = 'test/widgets/hub/fixtures';

Map<String, dynamic> _json(String name) =>
    jsonDecode(File('$_fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

List<int> _bytes() => File('$_fixtures/hub_view_package.json').readAsBytesSync();

/// Recursively sorts map keys and folds integral doubles to int, so the dump is
/// one canonical byte string for one tree (map order never matters).
Object? _normalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return <String, Object?>{for (final key in keys) key: _normalize(value[key])};
  }
  if (value is List) {
    return <Object?>[for (final element in value) _normalize(element)];
  }
  if (value is double && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  return value;
}

/// The server package parsed into the client's description model, normalized.
/// A widget without data has the key absent (the client contract: no null).
Map<String, Object?> _canonicalDescription(RfwDescription description) {
  final out = <String, Object?>{
    'widgets': <Object?>[
      for (final widget in description.widgets)
        <String, Object?>{
          'type': widget.type,
          if (widget.data != null) 'data': widget.data,
        },
    ],
  };
  if (description.data != null) out['data'] = description.data;
  return _normalize(out)! as Map<String, Object?>;
}

String _dump(Object? value) => jsonEncode(value);

/// Compares with the committed reference; with UPDATE_CONFORMANCE=1 it writes
/// the reference instead (used once, after a reviewed change).
void _expectGolden(String name, String actual) {
  final file = File('$_fixtures/$name');
  if (Platform.environment['UPDATE_CONFORMANCE'] == '1') {
    file.writeAsStringSync('$actual\n');
    return;
  }
  expect(actual, file.readAsStringSync().trim());
}

void main() {
  group('hub view package conformance', () {
    test('bytes are the server package the pointer hashes', () {
      final pointer = VersionPointer.fromJson(_json('pointer.json'));
      expect(packageSha256(_bytes()), pointer.sha256);
    });

    test('every type is in the client vocabulary or HubFallback', () {
      final description = RfwDescription.fromJson(_json('hub_view_package.json'));
      final allowed = <String>{...kHubWidgetNames, 'HubFallback'};
      for (final widget in description.widgets) {
        expect(allowed, contains(widget.type), reason: widget.type);
      }
    });

    test('every type has a registered builder (or is HubFallback)', () {
      final description = RfwDescription.fromJson(_json('hub_view_package.json'));
      final builders = createHubWidgetLibrary().widgets.keys.toSet();
      for (final widget in description.widgets) {
        expect(
          widget.type == 'HubFallback' || builders.contains(widget.type),
          isTrue,
          reason: '${widget.type} has no builder',
        );
      }
    });

    test('canonical dump of the description matches the reference', () {
      final description = RfwDescription.fromJson(_json('hub_view_package.json'));
      _expectGolden(
        'hub_view_package.canonical.json',
        _dump(_canonicalDescription(description)),
      );
    });

    test('server data keys per type are pinned (argument-key record)', () {
      final description = RfwDescription.fromJson(_json('hub_view_package.json'));
      final actual = <String, List<String>>{};
      for (final widget in description.widgets) {
        if (widget.data is Map) {
          actual[widget.type] =
              (widget.data as Map).keys.map((key) => key.toString()).toList()
                ..sort();
        }
      }
      _expectGolden('hub_view_package.data_keys.json', _dump(actual));
    });

    test('the renderer accepts the real package (pointer 1.0.0 vs client)', () {
      final pointer = VersionPointer.fromJson(_json('pointer.json'));
      final package = _json('hub_view_package.json');
      final result = Renderer(pointer).render(
        packageBytes: _bytes(),
        dataDoc: package['data'],
      );
      expect(result.kind, RenderResultKind.rendered);
    });
  });
}
