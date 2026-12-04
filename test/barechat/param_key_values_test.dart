// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The per-row keys are generated functions. Their values are what the widgets
// are found by in tests and on a device, so the strings stay as they were
// before the keys were generated. The test calls the generated functions and
// compares the values they return.
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:flutter/foundation.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parametrised keys return the strings the widgets were keyed with', () {
    final cases = <String, ValueKey<String>>{
      'spaces-sidebar-row-X': SpacesSidebarKeys.row('X'),
      'spaces-sidebar-toggle-X': SpacesSidebarKeys.toggle('X'),
      'story-media-X': StoryViewerKeys.storyMedia('X'),
      'story-avatar-X': StoriesBarKeys.storyAvatar('X'),
      'bc-url-preview-X': UrlPreviewKeys.preview('X'),
      'bc-url-preview-stack-X': ChatKeys.urlPreviewStack('X'),
      'x_edit_version_3': ChatKeys.xEditVersion(3),
      'tt_X': ChatlistKeys.roomTooltip('X'),
    };
    cases.forEach((want, key) => expect(key.value, want));
  });

  test('keys built from different ids are different keys', () {
    expect(SpacesSidebarKeys.row('a'), isNot(SpacesSidebarKeys.row('b')));
    expect(SpacesSidebarKeys.row('a'), SpacesSidebarKeys.row('a'));
    expect(SpacesSidebarKeys.row('a'), isNot(SpacesSidebarKeys.toggle('a')));
  });
}
