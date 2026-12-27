// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: REQ-FIND-007 (issue #700) — a real keyword GIF search UI: type
/// e.g. "laugh", matching GIFs appear in a results grid, tap one to send
/// it. Replaces the previous entry point's bare native file picker
/// restricted to `.gif` (that path is kept as an explicit fallback for
/// when no API key is configured or the network call fails).
import 'dart:async';

import 'package:barechat/barechat/domain/tenor_gif_service.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Returned by [BCGifSearchSheet] when the user opts to pick a local
/// `.gif` file instead (no key configured, network trouble, or just
/// preference) — distinct from `null`, which means the sheet was
/// dismissed with nothing chosen.
const Object kBrowseGifFileRequested = Object();

class BCGifSearchSheet extends StatefulWidget {
  /// Injectable for tests; defaults to a real [TenorGifService] using
  /// AppConfig.tenorApiKey.
  final TenorGifService? service;
  const BCGifSearchSheet({super.key, this.service});

  @override
  State<BCGifSearchSheet> createState() => _BCGifSearchSheetState();
}

class _BCGifSearchSheetState extends State<BCGifSearchSheet> {
  late final TenorGifService _service = widget.service ?? TenorGifService();
  final _ctrl = TextEditingController();
  Timer? _debounce;
  List<TenorGif> _results = [];
  bool _loading = false;
  String? _error;
  bool _searchedOnce = false;

  bool get _configured => _service.isConfigured;

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    if (widget.service == null) _service.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => _search(value));
  }

  Future<void> _search(String query) async {
    if (query.trim().isEmpty) {
      setState(() {
        _results = [];
        _error = null;
        _searchedOnce = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await _service.search(query);
      if (!mounted) return;
      setState(() {
        _results = results;
        _loading = false;
        _searchedOnce = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is GifSearchUnavailable
            ? e.message
            : 'GIF search failed: $e';
        _loading = false;
        _results = [];
        _searchedOnce = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.7,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        (maybeL10n(context)?.gifSearchTitle ?? 'GIF search'),
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.folder_open_outlined),
                      label: Text((maybeL10n(context)?.gifPickFileInstead ?? 'Pick a .gif file instead')),
                      onPressed: () =>
                          Navigator.pop(context, kBrowseGifFileRequested),
                    ),
                  ],
                ),
              ),
              if (!_configured)
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.gif_outlined,
                            size: 48,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            (maybeL10n(context)?.gifSearchUnavailable ?? 'GIF search is unavailable — no Tenor API key is configured for this build.'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.tonalIcon(
                            icon: const Icon(Icons.folder_open_outlined),
                            label: Text((maybeL10n(context)?.gifPickFileInstead ?? 'Pick a .gif file instead')),
                            onPressed: () =>
                                Navigator.pop(context, kBrowseGifFileRequested),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    controller: _ctrl,
                    autofocus: true,
                    onChanged: _onChanged,
                    decoration: InputDecoration(
                      hintText: (maybeL10n(context)?.gifSearchHint ?? 'Search GIFs (e.g. "laugh")...'),
                      isDense: true,
                      prefixIcon: const BCIcon(BCIcons.search, size: 20),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                        )
                      : !_searchedOnce
                      ? Center(
                          child: Text(
                            (maybeL10n(context)?.gifSearchPrompt ?? 'Type a keyword to search for GIFs'),
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : _results.isEmpty
                      ? Center(
                          child: Text(
                            (maybeL10n(context)?.gifNoResults ?? 'No GIFs found'),
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : GridView.builder(
                        addAutomaticKeepAlives: false,
                          padding: const EdgeInsets.all(8),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisSpacing: 6,
                                crossAxisSpacing: 6,
                                childAspectRatio: 1.4,
                              ),
                          itemCount: _results.length,
                          itemBuilder: (context, i) {
                            final gif = _results[i];
                            // REQ-THEME-019: was a bare
                            // GestureDetector — mouse/touch only,
                            // no keyboard focus path and no
                            // screen-reader label for what a
                            // sighted user sees as an image
                            // preview. Material + InkWell (same
                            // fix as theme_settings.dart's
                            // swatches) is focusable and
                            // Enter/Space-activatable by default.
                            return Semantics(
                              button: true,
                              label: gif.description.isEmpty
                                  ? (maybeL10n(context)?.gifResultLabel ?? 'GIF result')
                                  : (maybeL10n(context)?.gifResultLabelWithDescription(gif.description) ?? 'GIF: ${gif.description}'),
                              child: Material(
                                type: MaterialType.transparency,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () => Navigator.pop(context, gif),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.network(
                                      gif.previewUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, _, _) =>
                                          const BCIcon(BCIcons.imageOff),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
