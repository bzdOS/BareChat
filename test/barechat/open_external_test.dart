// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// What a message can make the app open: a web page, its media fetched by mxc,
// a place made of numbers. Nothing else leaves the app.
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/download_history.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:barechat/barechat/ui/bug_report_page.dart';
import 'package:barechat/barechat/ui/open_media.dart';
import 'package:barechat/barechat/features/internet_mark.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:barechat/barechat/features/open_external.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/ui/widgets/location_map_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'support/fake_media_download.dart';

class _Launcher extends UrlLauncherPlatform {
  final List<String> opened = [];

  /// What Android 11 answers for an address the manifest does not list.
  bool can = true;
  bool takes = true;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => can;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return takes;
  }
}

/// Decrypts, as the core does, into a file named after no one and with no
/// extension.
class _Decrypting extends FakeMediaDownload {
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async {
    final file = File('$temporary/0a1b2c')..writeAsStringSync('<html></html>');
    return file.path;
  }
}

const _hostile = [
  'file://host/share/x.exe',
  'file:///data/data/app/files/s',
  'intent://x#Intent;end',
  'javascript:alert(1)',
  'ms-settings:network',
  'smb://host/share',
  'https:///no-host',
  '//host/path',
  'x.exe',
  '',
];

void main() {
  late _Launcher launcher;
  late FakeMediaDownload backend;

  setUp(() {
    launcher = _Launcher();
    final before = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = launcher;
    backend = FakeMediaDownload();
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => UrlLauncherPlatform.instance = before);
  });

  test('a link is opened without asking whether it can be', () async {
    launcher.can = false;
    expect(await openOutside(Uri.parse('https://a.example/sso')), isTrue);
    expect(launcher.opened, ['https://a.example/sso']);
    launcher.takes = false;
    expect(await openOutside(Uri.parse('https://a.example/sso')), isFalse);
  });

  for (final takes in [true, false]) {
    testWidgets(
      'a pressed link ${takes ? 'opens' : 'that opens nothing says so'}',
      (tester) async {
        launcher
          ..can = false
          ..takes = takes;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCBugReportPage(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(IconButton),
          ),
        );
        await tester.pumpAndSettle();
        expect(launcher.opened, hasLength(1));
        expect(find.byType(SnackBar), takes ? findsNothing : findsOneWidget);
      },
    );
  }

  test('only a web page is opened as an address', () async {
    for (final text in _hostile) {
      expect(await openWebAddress(text), isFalse, reason: text);
    }
    expect(launcher.opened, isEmpty);
    expect(await openWebAddress('https://a.example/p'), isTrue);
    expect(launcher.opened, ['https://a.example/p']);
  });

  test('media is fetched by mxc and the local file is opened', () async {
    for (final url in [..._hostile, 'https://a.example/x.png']) {
      expect(
        await openEventMedia('\$e', {'url': url}, name: 'a.pdf'),
        MediaOpening.notFetched,
        reason: url,
      );
    }
    expect(backend.asked, isEmpty);
    expect(launcher.opened, isEmpty);

    await openEventMedia('\$e', {'url': 'mxc://s.example/abc'}, name: 'a.pdf');
    await openEventMedia('\$e', {
      'url': 'mxc://s.example/def',
    }, name: '../x.pdf');
    expect(backend.asked, ['mxc://s.example/abc', 'mxc://s.example/def']);
    expect(launcher.opened, hasLength(2));
    expect(launcher.opened.every((u) => u.startsWith('file://')), isTrue);
    expect(launcher.opened.first, endsWith('/a.pdf'));
    expect(launcher.opened.last, endsWith('_x.pdf'));
  });

  test('a file opened twice is downloaded once', () async {
    final content = {'url': 'mxc://s.example/once'};
    for (var i = 0; i < 2; i++) {
      expect(
        await openEventMedia('\$e', content, name: 'a.pdf'),
        MediaOpening.opened,
      );
    }
    expect(backend.asked, hasLength(1));
    expect(launcher.opened.toSet(), hasLength(1));
  });

  test('downloads live in a directory of the run, closed to others', () async {
    await openEventMedia('\$e', {'url': 'mxc://s.example/p'}, name: 'a.pdf');
    final file = File.fromUri(Uri.parse(launcher.opened.single));
    final run = file.parent.parent;
    expect(run.path.split('/').last, startsWith('bc_open-'));
    expect(run.statSync().mode & 63, 0, reason: run.statSync().modeString());

    final temporary = run.parent;
    final left = Directory('${temporary.path}/bc_open-left/m')
      ..createSync(recursive: true);
    final other = Directory('${temporary.path}/bc_opened')..createSync();
    Link('${temporary.path}/bc_open-link').createSync(other.path);
    await TempCleanup.pruneOpened(temporary);
    expect(left.parent.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    expect(file.existsSync(), isTrue, reason: 'this run keeps its own');

    await TempCleanup.forgetOpened();
    expect(file.existsSync(), isFalse);
  });

  test('a saved file keeps the name it was sent with', () async {
    for (final sent in ['app.apk', 'notes.json', 'plan.dwg', 'mock.psd']) {
      final saved = await saveEventMedia('\$e', {
        'url': 'mxc://s.example/$sent',
      }, name: sent);
      expect(saved.split('/').last, sent);
    }
    final turned = await saveEventMedia('\$e', {
      'url': 'mxc://s.example/turned',
    }, name: 'ann\u202Eexe.jpg');
    expect(turned.split('/').last, 'annexe.jpg');
  });

  test('the caption of a picture, video or sound is not its name', () async {
    Map<String, dynamic> media(String kind, String? mimetype) => {
      'url': 'mxc://s.example/$kind',
      'msgtype': 'm.$kind',
      'info': {'mimetype': ?mimetype},
    };
    for (final (content, name) in [
      (media('video', 'video/mp4'), 'video.mp4'),
      (media('image', 'image/jpeg'), 'image.jpg'),
      (media('audio', 'audio/ogg; codecs=opus'), 'audio.ogg'),
      (media('video', 'application/x-msdownload'), 'video'),
      ({...media('video', 'video/mp4'), 'filename': 'clip.mov'}, 'clip.mov'),
    ]) {
      final saved = await saveEventMedia('\$e', content, name: 'v1.2 демо');
      // a later save of the same name gets a number before the extension
      final kept = saved.split('/').last.replaceFirst(RegExp(r'_\d+'), '');
      expect(kept, name);
    }
    expect(
      sentFileName({'msgtype': 'm.image'}, 'IMG_1.JPG'),
      'IMG_1.JPG',
      reason: 'a client without the filename field sends the name as the body',
    );
    final captioned = media('video', 'video/mp4');
    expect(
      await openEventMedia('\$e', captioned, name: 'v1.2 демо'),
      MediaOpening.opened,
    );
    expect(launcher.opened.single, endsWith('/video.mp4'));
    expect(
      sentFileName({'msgtype': 'm.file'}, 'report v1.2.pdf'),
      'report v1.2.pdf',
    );
    expect(
      MediaAutoSave.fileName(
        BCEvent(
          '\$a',
          body: 'see v1.2.demo',
          messageType: 'm.video',
          eventType: 'm.room.message',
          content: media('video', 'video/mp4'),
          originServerTs: 0,
        ),
        AutoSaveKind.video,
      ),
      'video.mp4',
    );
  });

  test('an encrypted attachment is opened under its checked name', () async {
    backend = _Decrypting();
    final content = {
      'file': {'url': 'mxc://s.example/enc'},
      'info': {'mimetype': 'image/png'},
    };
    for (final (sent, opened) in [
      ('photo.png', 'photo.png'),
      ('photo', 'photo.png'),
    ]) {
      launcher.opened.clear();
      expect(
        await openEventMedia('\$e', content, name: sent),
        MediaOpening.opened,
      );
      expect(launcher.opened.single, endsWith('/$opened'), reason: sent);
      final copy = File.fromUri(Uri.parse(launcher.opened.single));
      expect(copy.readAsStringSync(), '<html></html>');
      expect(copy.parent.parent.path, contains('/bc_open-'));
    }
    final copy = File.fromUri(Uri.parse(launcher.opened.single));
    await TempCleanup.forgetOpened();
    expect(copy.existsSync(), isFalse);
  });

  test('media that gives no type is opened as its kind', () async {
    for (final (kind, opened) in [
      ('image', 'image.jpg'),
      ('video', 'video.mp4'),
      ('audio', 'audio.ogg'),
    ]) {
      launcher.opened.clear();
      expect(
        await openEventMedia('\$e', {
          'msgtype': 'm.$kind',
          'url': 'mxc://s.example/bare-$kind',
        }),
        MediaOpening.opened,
      );
      expect(launcher.opened.single, endsWith('/$opened'));
    }
  });

  test('a name with no extension and no media type is not opened', () async {
    expect(
      await openEventMedia('\$e', {'url': 'mxc://s.example/x'}, name: 'notes'),
      MediaOpening.notOpenable,
    );
    expect(isOpenableName('notes'), isFalse);
    expect(backend.asked, isEmpty);
  });

  test('a file the system could run is not opened or fetched', () async {
    for (final sent in ['a.exe', 'b.desktop', 'c.pdf.lnk', 'd.html', 'e.apk']) {
      expect(
        await openEventMedia('\$e', {'url': 'mxc://s.example/x'}, name: sent),
        MediaOpening.notOpenable,
        reason: sent,
      );
    }
    expect(backend.asked, isEmpty);
    expect(launcher.opened, isEmpty);
    expect(await DownloadHistory.open('${backend.temporary}/old.exe'), isFalse);
  });

  test('a saved file is marked as one from the internet', () async {
    final ran = <List<String>>[];
    final before = markRunner;
    addTearDown(() {
      debugMarkSystem = null;
      markRunner = before;
    });
    final source = File('${backend.temporary}/sent')..writeAsStringSync('x');

    debugMarkSystem = 'windows';
    final onWindows = await saveLocalFileToDisk(
      source.path,
      suggestedName: 'a.exe',
    );
    expect(
      File('$onWindows:Zone.Identifier').readAsStringSync(),
      contains('ZoneId=3'),
    );

    debugMarkSystem = 'macos';
    markRunner = (command, args) async {
      ran.add([command, ...args]);
      return ProcessResult(0, 0, '', '');
    };
    final onMac = await saveImageToDisk('mxc://s.example/pic');
    expect(ran.single, contains('com.apple.quarantine'));
    expect(ran.single.last, onMac);

    await PlatformAutoSaveSink(
      downloadsDir: () async => Directory(backend.temporary),
      gallery: false,
    ).save(source.path, 'v.mp4', AutoSaveKind.video);
    expect(ran.last.last, endsWith('/BareChat/v.mp4'));
  });

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('a file of such a kind is offered for saving', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const Key('open'),
              onPressed: () => openMediaOrSay(context, r'$e', {
                'url': 'mxc://s.example/app',
              }, name: 'app.apk'),
              child: const SizedBox(width: 40, height: 40),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open')));
    await frames(tester);
    await tester.tap(find.byType(SnackBarAction));
    await frames(tester);
    expect(File('${backend.temporary}/app.apk').existsSync(), isTrue);
    expect(launcher.opened, isEmpty);
  });

  testWidgets('a second refusal takes the place of the first: "Save" saves '
      'the file it names', (tester) async {
    Widget button(String name) => Builder(
      builder: (context) => TextButton(
        key: Key(name),
        onPressed: () => openMediaOrSay(context, '\$$name', {
          'url': 'mxc://s.example/$name',
        }, name: name),
        child: const SizedBox(width: 40, height: 40),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Column(children: [button('a.apk'), button('b.apk')]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('a.apk')));
    await frames(tester);
    await tester.tap(find.byKey(const Key('b.apk')));
    await frames(tester);
    await tester.tap(find.byType(SnackBarAction));
    await frames(tester);
    expect(File('${backend.temporary}/b.apk').existsSync(), isTrue);
    expect(File('${backend.temporary}/a.apk').existsSync(), isFalse);
  });

  testWidgets('a download that failed is said', (tester) async {
    backend.failure = 'gone';
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const Key('open'),
              onPressed: () => openMediaOrSay(context, r'$e', {
                'url': 'mxc://s.example/gone',
              }),
              child: const SizedBox(width: 40, height: 40),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open')));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.byType(SnackBar), findsOneWidget);
    expect(launcher.opened, isEmpty);
  });

  test('a place is two numbers in range, parameters allowed', () {
    expect(parseGeoUri('geo:1.5,-2;u=3')?.accuracyMeters, 3);
    expect(parseGeoUri('geo:1,2,30;crs=wgs84')?.lat, 1);
    for (final text in [
      'file://host/share/x.exe?geo:1,2',
      'geo:1,2?q=x',
      'geo:91,0',
      'xgeo:1,2',
    ]) {
      expect(parseGeoUri(text), isNull, reason: text);
    }
  });

  Future<void> pumpPlace(WidgetTester tester, String geoUri) =>
      tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              event: BCEvent(
                '1',
                senderId: '@a:s',
                body: 'place',
                messageType: 'm.location',
                eventType: 'm.room.message',
                content: {'msgtype': 'm.location', 'geo_uri': geoUri},
                originServerTs: 0,
              ),
              roomId: '!r:s',
              outgoing: false,
              canRedactOthers: false,
              reactions: const [],
              resolveMxc: (s) => s,
              isImage: false,
              encrypted: false,
              isPinned: false,
              ogDataList: const [],
              autoLoadImage: false,
              showCaptions: true,
              onReact: (_) {},
              onDelete: () {},
              threadReplyCount: 0,
            ),
          ),
        ),
      );

  testWidgets('the map button opens numbers, never the event string', (
    tester,
  ) async {
    // only a place with numbers has buttons of this kind, the map one first
    final buttons = find.byType(IconButton);
    await pumpPlace(tester, 'file://host/share/x.exe?geo:1,2');
    expect(buttons, findsNothing);
    expect(launcher.opened, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await pumpPlace(tester, 'geo:1,2;u=5');
    await tester.pumpAndSettle();
    expect(buttons, findsNWidgets(3));
    await tester.tap(buttons.first);
    // the bubble waits for a second tap before it lets the first one through
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(launcher.opened, ['geo:1.0,2.0']);
  });
}
