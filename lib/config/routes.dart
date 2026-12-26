// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/restore_log.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/ui/account_switch.dart';
import 'package:barechat/barechat/ui/app_lock_screen.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/barechat/ui/call_screen.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/devices_page.dart';
import 'package:barechat/barechat/ui/download_history_page.dart';
import 'package:barechat/barechat/ui/image_preview.dart';
import 'package:barechat/barechat/ui/local_home.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/media_library.dart';
import 'package:barechat/barechat/ui/media_settings.dart';
import 'package:barechat/barechat/ui/member_list.dart';
import 'package:barechat/barechat/ui/notification_settings_page.dart';
import 'package:barechat/barechat/ui/platform_settings_page.dart';
import 'package:barechat/barechat/ui/room_directory.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/barechat/ui/share_target_page.dart';
import 'package:barechat/barechat/ui/space_browser.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart';
import 'package:barechat/barechat/ui/widgets/location_map_view.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:barechat/barechat/ui/video_preview.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// The room id a `/bc/rooms/…` navigation actually named, recovered whole.
///
/// Measured, task 461: a room id containing `#` arrives at `:roomid`
/// truncated to the part before it. `#` starts a URI fragment, so
/// `go('/bc/rooms/!#seed433-decrypt:localhost:localhost')` parses as path
/// `/bc/rooms/!` + fragment `seed433-decrypt:localhost:localhost` —
/// `state.pathParameters['roomid']` is then `!`, and everything downstream
/// (the timeline's `/messages` request, room settings, the media library)
/// addresses a room called `!`. That is exactly what the audit recorded:
/// `GET /_matrix/client/v3/rooms/!/messages?dir=b&limit=30` for a room whose
/// own `/state` requests went out correctly percent-encoded.
///
/// The id is not lost — `state.uri` still carries the whole location — so it
/// is put back together here, once, where the route is resolved. Doing it here
/// rather than at each `context.go` call site also covers deep links, which
/// arrive as a URI and never passed through our interpolation. Encoding at the
/// call sites is still the right thing (`Uri.encodeComponent(roomId)`; two
/// sites already do), but no call site can fix the half that arrives from
/// outside.
///
/// A genuine fragment on this route would be joined onto the id: the app never
/// navigates to `/bc/rooms/…` with one, and none of these routes reads one.
String roomIdFromRoute(GoRouterState state) {
  final raw = state.pathParameters['roomid'] ?? '';
  final fragment = state.uri.fragment;
  if (fragment.isEmpty) return raw;
  // A query string after a `#` belongs to the FRAGMENT, not to the URI's
  // query: `…/bc/rooms/!#seed:localhost?event=$evt1` parses with a fragment of
  // `seed:localhost?event=$evt1`. The id therefore stops at the `?`…
  return '$raw#${fragment.split('?').first}';
}

/// A query value from this route, read from the fragment too when one is
/// present — the tail after a `#` never reaches `uri.queryParameters`, so a
/// deep link naming both a `#`-bearing room and an event would otherwise lose
/// the event. See [roomIdFromRoute] for why the fragment can be non-empty.
String? routeQueryValue(GoRouterState state, String key) {
  final fromQuery = state.uri.queryParameters[key];
  if (fromQuery != null) return fromQuery;
  final fragment = state.uri.fragment;
  final tail = fragment.contains('?') ? fragment.split('?').last : '';
  if (tail.isEmpty) return null;
  return Uri.splitQueryString(tail)[key];
}

/// purpose: true for a location that is a foreign-scheme uri (content:, file:,
/// or any scheme the app does not take as a deep link). Flutter's Android
/// embedding hands an intent's DATA uri to the router as a deep link, so a
/// share/view from another app would otherwise replace the screen with the
/// router's "Page Not Found". Schemes the app handles (none, http(s) such as
/// matrix.to, matrix:, im.barechat:) and `/bc/...` paths are not foreign.
bool isForeignUriLocation(Uri uri) {
  const handled = {'', 'http', 'https', 'matrix', 'im.barechat'};
  return !handled.contains(uri.scheme.toLowerCase());
}

/// A foreign uri, or a link into the app: [DeepLinkHandler] reads that one, and
/// the router would log it and show it as a page it cannot find.
bool _notForRouter(Uri uri) =>
    isForeignUriLocation(uri) || isAppLink(uri.toString());

/// purpose: keeps a foreign-uri push (content:/file:) from reaching the
/// router on a WARM app. The share page is pushed imperatively with its files
/// only in `extra`; a later pushRouteInformation for the intent's data uri
/// would otherwise rebuild the stack from a string and lose them. Register it
/// BEFORE the router exists so it is asked first (the first observer that
/// returns true wins).
class ForeignUriPushObserver with WidgetsBindingObserver {
  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) {
    if (!_notForRouter(routeInformation.uri)) return Future.value(false);
    debugPrint(
      'router: consumed foreign uri push ${routeInformation.uri.scheme}:',
    );
    return Future.value(true);
  }
}

/// purpose: top-level GoRouter.redirect. A foreign uri location is ignored:
/// the router stays on [currentLocation] (the share handler shows its own
/// page); with nothing on screen yet (cold start, null) it goes to '/'. Every
/// other location (including unknown /bc/... paths) is left alone (null), so
/// it matches or shows the error page exactly as before.
String? ignoreForeignUriRedirect(Uri target, String? currentLocation) {
  if (!_notForRouter(target)) return null;
  debugPrint('router: ignoring foreign uri location ${target.scheme}:');
  return currentLocation ?? '/';
}

/// purpose: whether a start with no session shows the sign-in form first: not
/// the shell without an account ([localMode]), not an app holding other
/// accounts, not a launch by a link. Only then may the store open beside the
/// first screen: every other first screen asks the core at once.
bool signInFormIsFirst({
  required bool localMode,
  required bool hasAccounts,
  required String launchRoute,
}) => !localMode && !hasAccounts && launchRoute == '/';

/// purpose: the route `/` leads to. Signed in: the chat list. Signed out: the
/// chat shell without an account when the user chose to continue without one
/// ([localMode]), else the sign-in form. Both signed-out starts are logged, so a
/// relaunch that does not restore a session always leaves a restore line
/// behind.
String startupRoute(bool isLoggedIn, {bool localMode = false}) {
  if (isLoggedIn) return '/bc/rooms';
  if (localMode) {
    restoreLog(restoreLocalModeShownLine);
    return '/bc/local';
  }
  restoreLog(restoreSignInShownLine);
  return '/bc/login';
}

abstract class AppRoutes {
  AppRoutes();

  static final List<RouteBase> routes = [
    GoRoute(
      path: '/',
      redirect: (context, state) {
        return startupRoute(
          BareChatBackend().isLoggedIn,
          localMode: AppState().localMode,
        );
      },
    ),
    // The chat shell without a Matrix account: the same frame as `/bc/rooms`
    // (tabs on a phone, rail + list + open chat when wide) holding the agent's
    // conversations. `/bc/local/:conv` is one conversation open: on a phone it
    // is the whole screen, on a wide window it fills the shell's right pane.
    GoRoute(
      path: '/bc/local',
      pageBuilder: (context, state) => const MaterialPage(child: BCLocalHome()),
      routes: [
        GoRoute(
          path: ':conv',
          pageBuilder: (context, state) => MaterialPage(
            child: BCLocalHome(conversationId: state.pathParameters['conv']),
          ),
        ),
      ],
    ),
    GoRoute(
      path: accountSwitchingRoute,
      // No transition: the screens below are gone with the next frame.
      pageBuilder: (context, state) =>
          const NoTransitionPage(child: BCAccountSwitching()),
    ),
    GoRoute(
      path: '/bc/login',
      pageBuilder: (context, state) => MaterialPage(
        // `?add=1`: opened over a signed-in session to add one more account
        // (pushed, so Back returns to where the user was).
        child: BCLogin(addAccount: state.uri.queryParameters['add'] == '1'),
      ),
    ),
    GoRoute(
      path: '/bc/rooms',
      // REQ-ROOM-020: the spaces rail sits alongside the plain room list
      // too, not just an open chat — see BCSpacesRailShell's own doc
      // comment for why this needs a dedicated shell rather than reusing
      // AdaptiveChatShell (which only ever wraps the `:roomid` route below).
      pageBuilder: (context, state) =>
          MaterialPage(child: BCSpacesRailShell(child: const BCChatList())),
      routes: [
        GoRoute(
          path: ':roomid',
          pageBuilder: (context, state) {
            // FC #276: story_reply.dart pushes here with `extra: {'replyTo':
            // <BCEvent>}` after opening/finding a DM with a story's author,
            // so the composer opens already pointed at the real story event
            // instead of a blank composer.
            final extra = state.extra;
            final replyTo = extra is Map ? extra['replyTo'] : null;
            // #41/#117/#210/#636 (REQ-PUSH-001/REQ-MISC-005): a notification
            // tap (via BCChatListController.onChatTapById) or a matrix.to
            // permalink/im.barechat:// deep link naming a specific event
            // (message_bubble.dart's _openUrl / main.dart's navigateToRoom)
            // both append `?event=<id>` rather than an `extra:` map — a
            // plain query param, unlike `extra`, survives a real OS-level
            // deep link/URL launch, not just an in-app `context.go`. See
            // BCChatViewController._maybeJumpToNotificationEvent for where
            // this actually scrolls/highlights.
            final eventId = routeQueryValue(state, 'event');
            return MaterialPage(
              // REQ-ROOM-020: the spaces rail (BCSpacesRailShell, its own
              // setting/width gate) wraps AdaptiveChatShell here so both
              // sidebars can coexist — space rail, then room-list sidebar,
              // then chat — see BCSpacesRailShell's doc comment for why its
              // own breakpoint accounts for AdaptiveChatShell nested inside.
              child: BCSpacesRailShell(
                // REQ-MISC-003: on wide screens with the "Room list sidebar"
                // setting on, keeps the room list visible next to the chat
                // instead of replacing the whole screen — see
                // AdaptiveChatShell for the breakpoint/setting gate.
                child: AdaptiveChatShell(
                  chat: BCChatView(
                    roomId: roomIdFromRoute(state),
                    initialReplyTo: replyTo is BCEvent ? replyTo : null,
                    initialEventId: eventId != null && eventId.isNotEmpty
                        ? eventId
                        : null,
                  ),
                ),
              ),
            );
          },
          routes: [
            GoRoute(
              path: 'settings',
              pageBuilder: (context, state) => MaterialPage(
                child: BCRoomSettings(roomId: roomIdFromRoute(state)),
              ),
            ),
            GoRoute(
              path: 'members',
              pageBuilder: (context, state) => MaterialPage(
                child: BCMemberList(roomId: roomIdFromRoute(state)),
              ),
            ),
            GoRoute(
              path: 'media',
              // REQ-ROOM-043: a room's media-library screen is one of the
              // three surfaces that requirement's <verify> names by name
              // ("a room's /media (media library) screen") — see
              // BCSpacesRailShell's own doc comment for the shell itself.
              pageBuilder: (context, state) => MaterialPage(
                child: BCSpacesRailShell(
                  child: BCMediaLibrary(roomId: roomIdFromRoute(state)),
                ),
              ),
            ),
            GoRoute(
              path: 'call',
              pageBuilder: (context, state) {
                final roomId = roomIdFromRoute(state);
                // CallUseCase is an app-wide singleton (see its own doc
                // comment) — every call site below resolves to the same
                // instance regardless of what's passed here, but the
                // `extra` shape below is still how REQ-CALL-002's incoming-
                // call handler (wired in main.dart) tells this route it's
                // opening for an *incoming* call: it must reuse the real
                // call id from the `m.call.invite` (so answerCall()/
                // declineCall() reference the right call), not a freshly
                // minted one, and it knows from the invite's own content
                // whether it's audio or video (no `?video=` query param on
                // that path).
                final extra = state.extra;
                final extraMap = extra is Map
                    ? extra
                    : const <String, dynamic>{};
                final incoming = extraMap['incoming'] == true;
                final video = incoming
                    ? extraMap['video'] == true
                    : state.uri.queryParameters['video'] == 'true';
                final callId =
                    extraMap['callId'] as String? ??
                    'call_${DateTime.now().millisecondsSinceEpoch}';
                final useCase = CallUseCase(BareChatBackend().backend);
                return MaterialPage(
                  child: BCCallScreen(
                    roomId: roomId,
                    callId: callId,
                    incoming: incoming,
                    video: video,
                    callUseCase: useCase,
                  ),
                );
              },
            ),
          ],
        ),
      ],
    ),
    // REQ-ROOM-043: /bc/settings and every one of its sub-routes are named
    // directly in that requirement's own <verify> text ("Navigate to
    // /bc/settings (and its sub-routes) ... verify the rail is still
    // visible alongside each rather than disappearing") — each pageBuilder
    // below is its own separate MaterialPage (nesting under '/bc/settings'
    // in the route tree does not itself carry a parent's rail down to a
    // child route), so each needs its own BCSpacesRailShell wrap. See
    // BCSpacesRailShell's own doc comment for the shell itself, and this
    // ID's audit entry for the per-screen verification pass that went with
    // this wrap (existing widget tests re-run per screen, tablet-width
    // coverage already in place for several of these from REQ-PLAT-048).
    GoRoute(
      path: '/bc/settings',
      pageBuilder: (context, state) => MaterialPage(
        child: BCSpacesRailShell(
          child: const BCSettingsShell(section: '', child: BCUserSettings()),
        ),
      ),
      routes: [
        GoRoute(
          path: 'devices',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'devices',
                child: BCDevicesPage(),
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'notifications',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'notifications',
                child: BCNotificationSettings(),
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'backup',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'backup',
                child: BCBackupPage(),
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'platform',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'platform',
                child: BCPlatformSettings(),
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'theme',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'theme',
                child: BCThemeSettings(),
              ),
            ),
          ),
        ),
        GoRoute(
          path: 'applock/setup',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: PinSetupScreen(onDone: (saved) => context.pop(saved)),
            ),
          ),
        ),
        GoRoute(
          path: 'downloads',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'downloads',
                child: BCDownloadHistory(),
              ),
            ),
          ),
        ),
        // REQ-MEDIA-034: BCMediaSettings (auto-load images/videos, link
        // previews, image captions, sticker size, media cache) existed but
        // was never reachable from anywhere in the app — see
        // user_settings.dart's "Media & Display" button below.
        GoRoute(
          path: 'media',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'media',
                child: BCMediaSettings(),
              ),
            ),
          ),
        ),
        // REQ-THEME-017/REQ-PLAT-033: BCAppSettings (every generated
        // `page="settings"` row from requirements/settings.xml — includes
        // "Hide app content in recents" and "Room list sidebar on wide
        // screens", among ~30 others) existed and was fully implemented,
        // but had no route and no button anywhere in the running app to
        // reach it — discovered while trying to toggle these two settings
        // for real on-device verification and finding no way to do so
        // through the UI at all. Same class of bug REQ-MEDIA-034 already
        // fixed once for BCMediaSettings (see the "Media & Display" button
        // in user_settings.dart) — that fix didn't cover this second,
        // separate settings screen.
        GoRoute(
          path: 'app',
          pageBuilder: (context, state) => MaterialPage(
            child: BCSpacesRailShell(
              child: const BCSettingsShell(
                section: 'app',
                child: BCAppSettings(),
              ),
            ),
          ),
        ),
      ],
    ),
    GoRoute(
      path: '/bc/whatsnew',
      pageBuilder: (context, state) =>
          MaterialPage(child: const WhatsNewSheet()),
    ),
    GoRoute(
      path: '/bc/share-target',
      pageBuilder: (context, state) {
        final extra = state.extra;
        final files = extra is List<SharedMediaFile>
            ? extra
            : const <SharedMediaFile>[];
        return MaterialPage(child: BCShareTargetPage(files: files));
      },
    ),
    GoRoute(
      path: '/bc/directory',
      // REQ-ROOM-043: named directly in that requirement's <verify> text.
      pageBuilder: (context, state) => MaterialPage(
        child: BCSpacesRailShell(child: const BCRoomDirectory()),
      ),
    ),
    GoRoute(
      path: '/bc/spaces/:spaceid',
      // REQ-ROOM-020: this is the exact route the requirement's audit
      // flagged as lacking any persistent sidebar at all — drilling into a
      // sub-space used to replace the whole screen with no hierarchy
      // visible alongside it. BCSpacesRailShell fixes that directly.
      pageBuilder: (context, state) => MaterialPage(
        child: BCSpacesRailShell(
          child: BCSpaceBrowser(spaceId: state.pathParameters['spaceid']!),
        ),
      ),
    ),
    GoRoute(
      path: '/bc/image',
      pageBuilder: (context, state) {
        final extra = state.extra is Map
            ? state.extra! as Map
            : const <String, dynamic>{};
        final file = extra['file'];
        return MaterialPage(
          child: BCImagePreview(
            imageUrl: extra['url'] as String?,
            imageFile: file is Map ? Map<String, dynamic>.from(file) : null,
            heroTag: extra['hero'] as String?,
            filename: extra['filename'] as String?,
            // REQ-CHAT-026: set when opened via a double-tap on the
            // timeline thumbnail (message_bubble.dart) rather than a
            // single tap — triggers an immediate zoom-in animation.
            initialZoom: extra['zoom'] == true,
          ),
        );
      },
    ),
    GoRoute(
      path: '/bc/video',
      pageBuilder: (context, state) {
        final extra = state.extra is Map
            ? state.extra! as Map
            : const <String, dynamic>{};
        final file = extra['file'];
        return MaterialPage(
          child: BCVideoPreview(
            videoUrl: extra['url'] as String?,
            videoFile: file is Map ? Map<String, dynamic>.from(file) : null,
            jobId: extra['jobId'] as String?,
            aspectRatio: extra['aspectRatio'] as double?,
          ),
        );
      },
    ),
    // REQ-CHAT-046/REQ-MISC-006: in-app map for a one-shot `m.location`
    // share ('live': false, no 'beaconInfoEventId') or an active MSC3489
    // beacon's position updates ('live': true) — see message_bubble.dart's
    // `_LocationContent` for the two call sites that push here instead of
    // launching an external OpenStreetMap browser tab directly.
    GoRoute(
      path: '/bc/map',
      pageBuilder: (context, state) {
        final extra = state.extra is Map
            ? state.extra! as Map
            : const <String, dynamic>{};
        final live = extra['live'] == true;
        final roomId = extra['roomId'] as String?;
        final beaconInfoEventId = extra['beaconInfoEventId'] as String?;
        // A live share's position stream only exists when both the room
        // and the specific beacon_info event it relates to are known —
        // otherwise the map still opens, it just never moves after the
        // initial position (e.g. a historical/already-ended beacon bubble
        // reached via search or a permalink, not the live timeline).
        final positionStream =
            (live && roomId != null && beaconInfoEventId != null)
            ? beaconPositionStream(
                BareChatBackend().onSync,
                roomId: roomId,
                beaconInfoEventId: beaconInfoEventId,
              )
            : null;
        return MaterialPage(
          child: BCLocationMapView(
            geoUri: extra['geoUri'] as String? ?? '',
            label: extra['label'] as String?,
            live: live,
            positionStream: positionStream,
          ),
        );
      },
    ),
  ];
}
