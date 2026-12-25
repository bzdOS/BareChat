// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_LOCATION_CONTENT
/// purpose: Location pin, live-location announcement and the external map link.
// END_BUBBLE_LOCATION_CONTENT
import 'dart:async';

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:url_launcher/url_launcher.dart';

/// OpenStreetMap URL for a Matrix geo-uri (e.g. 'geo:lat,lon'), or the
/// OSM homepage when the uri can't be parsed.
String osmUrl(String geoUri) {
  final match = RegExp(r'geo:([-0-9.]+),([-0-9.]+)').firstMatch(geoUri);
  if (match != null) {
    return 'https://www.openstreetmap.org/?mlat=${match.group(1)}&mlon=${match.group(2)}#map=15/${match.group(1)}/${match.group(2)}';
  }
  return 'https://www.openstreetmap.org/';
}

/// Open the OpenStreetMap page for a geo-uri in the external browser.
Future<void> openOsm(String geoUri) async {
  final url = osmUrl(geoUri);
  if (await canLaunchUrl(Uri.parse(url))) await launchUrl(Uri.parse(url));
}

/// REQ-CHAT-046/REQ-MISC-006: renders one `m.beacon_info` state-event
/// change — "X started/stopped sharing their live location" — with a
/// live/ended distinction computed from that event's own content, per
/// MSC3489's `live && ts + timeout > now` liveness rule (the same
/// computation ruma's own `BeaconInfoEventContent::is_live()` does
/// server/client-side; duplicated here in Dart since this is the render
/// side of the FFI boundary, not a place that can call into ruma).
class BeaconInfoContent extends StatelessWidget {
  final String senderName;
  final bool live;
  final int tsMs;
  final int timeoutMs;
  final bool outgoing;
  const BeaconInfoContent({super.key, 
    required this.senderName,
    required this.live,
    required this.tsMs,
    required this.timeoutMs,
    required this.outgoing,
  });

  bool get _isLive =>
      live && DateTime.now().millisecondsSinceEpoch < tsMs + timeoutMs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    final mutedColor = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    if (!live) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_off_outlined, size: 16, color: mutedColor),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              (maybeL10n(context)?.messageLiveLocationStopped(senderName) ?? '$senderName stopped sharing their live location'),
              style: TextStyle(
                fontSize: 13,
                color: color,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      );
    }
    if (!_isLive) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_off_outlined, size: 16, color: mutedColor),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              (maybeL10n(context)?.messageLiveLocationEnded(senderName) ?? '$senderName\'s live location share has ended'),
              style: TextStyle(
                fontSize: 13,
                color: color,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      );
    }
    final expiresAt = DateTime.fromMillisecondsSinceEpoch(tsMs + timeoutMs);
    final until =
        '${expiresAt.hour.toString().padLeft(2, '0')}:${expiresAt.minute.toString().padLeft(2, '0')}';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.location_on,
          size: 16,
          color: outgoing ? color : BCPalette.of(context).red,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            (maybeL10n(context)?.messageLiveLocationSharing(senderName, until) ?? '$senderName is sharing their live location · until $until'),
            style: TextStyle(fontSize: 13, color: color),
          ),
        ),
      ],
    );
  }
}

class LocationContent extends StatelessWidget {
  final String geoUri;
  final String label;
  final Object? uncertainty;
  final bool outgoing;
  // REQ-CHAT-046/REQ-MISC-006: opens the in-app map
  // (lib/barechat/ui/widgets/location_map_view.dart) — the call sites in
  // build() above wire this to `context.push('/bc/map', extra: {...})`
  // with either a static (`live: false`) or live-beacon (`live: true`)
  // payload, so this widget itself stays presentation-only and doesn't
  // need to know which case it's rendering.
  final VoidCallback onTap;
  const LocationContent({super.key, 
    required this.geoUri,
    this.label = '',
    this.uncertainty,
    required this.outgoing,
    required this.onTap,
  });

  /// Muted '±N m' suffix for the MSC3488 location uncertainty, or null when
  /// absent/unparseable.
  String? get _uncertaintyLabel {
    final u = uncertainty;
    if (u == null) return null;
    final numVal = u is num ? u : double.tryParse(u.toString());
    if (numVal == null) return null;
    return '±${numVal.round()} m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    final match = RegExp(r'geo:([-0-9.]+),([-0-9.]+)').firstMatch(geoUri);
    final label = match != null
        ? '${match.group(1)}, ${match.group(2)}'
        : geoUri.isEmpty
        ? (maybeL10n(context)?.locationNoCoordinates ?? 'No coordinates')
        : (maybeL10n(context)?.location ?? 'Location');
    final copyLabel = label.isNotEmpty ? label : geoUri;
    return Tooltip(
      message: l10n?.chatViewViewMapTooltip ?? 'View map',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.location_on, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Tooltip(
                                message:
                                    l10n?.chatViewTapToCopyTooltip ??
                                    'Tap to copy',
                                child: SelectableText(
                                  label,
                                  maxLines: 1,
                                  style: TextStyle(color: color, fontSize: 13),
                                ),
                              ),
                            ),
                            if (_uncertaintyLabel != null) ...[
                              const SizedBox(width: 4),
                              Tooltip(
                                message:
                                    Localizations.of<L10n>(context, L10n)?.messageBubbleLocationAccuracyTooltip(_uncertaintyLabel!) ??
                                    'Location accuracy: ${_uncertaintyLabel!}',
                                child: Text(
                                  _uncertaintyLabel!,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        Tooltip(
                          message:
                              l10n?.chatViewOpenInMapAppTooltip ??
                              'Open in a map app',
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.zoom_in,
                                size: 14,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                l10n?.chatViewOpenMapLabel ?? 'Open map',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (match != null) ...[
                    Tooltip(
                      message:
                          l10n?.chatViewOpenInMapsAppTooltip ??
                          'Open in maps app',
                      child: IconButton(
                        icon: Icon(
                          Icons.navigation,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        // REQ-PLAT-039: 48dp minimum tap target. No
                        // `visualDensity: VisualDensity.compact` — it would
                        // shrink this same constraint back below the minimum
                        // (see VisualDensity.effectiveConstraints); the icon
                        // stays visually the same size regardless.
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () async {
                          final uri = Uri.parse(geoUri);
                          if (await canLaunchUrl(uri)) await launchUrl(uri);
                        },
                      ),
                    ),
                    Tooltip(
                      message:
                          l10n?.chatViewCopyCoordinatesAction ??
                          'Copy coordinates',
                      child: IconButton(
                        icon: Icon(
                          Icons.copy,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        // REQ-PLAT-039: see the "Open in maps app" button above.
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: label));
                          ScaffoldMessenger.of(context)
                            ..hideCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(
                                  l10n?.chatViewCoordinatesCopiedMessage ??
                                      'Coordinates copied',
                                ),
                                duration: Duration(seconds: 2),
                              ),
                            );
                        },
                      ),
                    ),
                  ],
                  if (copyLabel.isNotEmpty)
                    Tooltip(
                      message:
                          l10n?.chatViewCopyLocationLabelAction ??
                          'Copy location label',
                      child: IconButton(
                        icon: Icon(
                          Icons.edit_location_alt,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        // REQ-PLAT-039: see the location-row buttons above.
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: copyLabel));
                          ScaffoldMessenger.of(context)
                            ..hideCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(
                                  l10n?.chatViewLocationCopiedMessage ??
                                      'Location copied',
                                ),
                                duration: Duration(seconds: 2),
                              ),
                            );
                        },
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n?.chatViewTapToOpenLabel ?? 'Tap to open',
                    style: TextStyle(
                      fontSize: 10,
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.6,
                      ),
                    ),
                  ),
                  if (match != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(
                        l10n?.chatViewTapToCopyCoordinatesLabel ??
                            'Tap to copy coordinates',
                        style: TextStyle(
                          fontSize: 10,
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
