// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_VIDEO_PLATFORM
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter/foundation.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/file_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';

/// Whether this platform has a working `video_player` backend. `video_player`
/// ships native code for Android, iOS and macOS, plus an HTML backend for
/// web; Linux and Windows have no federated implementation, so video there
/// keeps the pre-existing external-launch behavior rather than throwing a
/// MissingPluginException. Mirrors the identical check in
/// [VoiceUseCase.isSupported] for the same reason.
bool get inAppVideoAvailable =>
    kIsWeb || Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

/// REQ-MEDIA-009: true on the two platforms where `video_player` delegates
/// to Apple's AVFoundation (iOS, macOS) — the one native backend among
/// [inAppVideoAvailable]'s platforms with no WebM (VP8/VP9-in-Matroska)
/// decoder at all, unlike Android's ExoPlayer or Chromium's web backend.
/// A plain getter (not gated behind `inAppVideoAvailable`, so it stays
/// correct if that check's platform list ever changes) used only to decide
/// whether to skip the in-app player for a WebM video specifically.
bool get appleVideoBackend =>
    !kIsWeb && (Platform.isIOS || Platform.isMacOS);

/// Whether [event] is (or very likely is) a WebM-container video, from its
/// declared MIME type or filename extension — the same two signals
/// [fileTypeColor] already uses for file-type icons.
bool _isWebmVideo(BCEvent event) {
  if (fileMimeType(event) == 'video/webm') return true;
  return (event.body ?? '').toLowerCase().endsWith('.webm');
}

/// REQ-MEDIA-009: whether opening [event] should skip the in-app player
/// and fall back to the external-launch path instead, given
/// [appleBackend] (normally [appleVideoBackend] — a parameter so this
/// pure decision is unit-testable independent of the actual `Platform.is*`
/// values, which are fixed by whatever OS the test happens to run on).
/// AVFoundation has no native WebM decoder, so pushing the in-app player
/// for a WebM video on iOS/macOS previously always hit
/// `VideoPlayerController.initialize()`'s error path, showing a "Failed to
/// load video" widget — exactly what this requirement's own `<verify>`
/// says must not happen. Falling back to the external launch here (the
/// same behavior Linux/Windows already have for every video, since
/// `video_player` has no backend there at all) means the OS's own
/// (possibly WebM-capable) default player gets a chance instead of a
/// guaranteed in-app failure.
bool webmNeedsFallback(bool appleBackend, BCEvent event) =>
    appleBackend && _isWebmVideo(event);
