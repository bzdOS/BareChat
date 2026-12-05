// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-071 / REQ-MEDIA-052: the "Video message" attach item is absent
// where the camera is unsupported.
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/widgets/video_note_recorder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

class _Platform extends ImagePickerPlatform {
  _Platform(this.camera);
  final bool camera;
  @override
  bool supportsImageSource(ImageSource source) =>
      source != ImageSource.camera || camera;
}

void main() {
  Widget host(VoidCallback onRecord) => MaterialApp(
    home: Scaffold(body: VideoNoteAttachTile(onRecord: onRecord)),
  );

  // covers: REQ-MEDIA-071
  testWidgets('absent when the camera is unsupported', (tester) async {
    ImagePickerPlatform.instance = _Platform(false);
    await tester.pumpWidget(host(() {}));
    expect(find.byKey(ChatKeys.attachVideoNote), findsNothing);
  });

  testWidgets('present when supported and starts recording on tap', (
    tester,
  ) async {
    ImagePickerPlatform.instance = _Platform(true);
    var recorded = 0;
    await tester.pumpWidget(host(() => recorded++));
    expect(find.byKey(ChatKeys.attachVideoNote), findsOneWidget);
    expect(find.text('Video message'), findsOneWidget);
    await tester.tap(find.byKey(ChatKeys.attachVideoNote));
    await tester.pump();
    expect(recorded, 1);
  });
}
