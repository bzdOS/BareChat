// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_STORY_VISIBILITY_SETTINGS
/// purpose: "Who can view my story" settings (REQ-MISC-018).
/// intent: Explicit, manual invite-only viewer management — the author adds
///   people one at a time. This deliberately avoids FluffyChat's old
///   mistake (FC #272: "Who can view my story suggests bots and bridged
///   users") by never auto-suggesting anyone, in either direction — no
///   "people you might want to add" list, full stop. It also addresses
///   FC #265's general privacy-implications concern by making the model
///   legible in the UI itself (see the blurb in build()), not just correct
///   under the hood.
///
/// REQ-MISC-018's other goal element — "excluding bots and bridged users" —
/// is handled by [BCStoryViewer.isBridged]/`_excludeBridgedViewers` below:
/// already-added viewers whose id matches `bridgeNameFromUserId`'s ghost-user
/// pattern are flagged in the list, and a bulk action lets the author remove
/// all of them in one confirmed step. This is *not* the same shape as
/// auto-suggesting people (which stays banned per the paragraph above) — it
/// never adds anyone, it only offers to remove viewers who are already on
/// the list and match a real, existing bot/bridge signal, and only after an
/// explicit confirm.
// END_STORY_VISIBILITY_SETTINGS
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// One entry from `BareChatBackend.listStoryViewers()`'s list.
class BCStoryViewer {
  final String userId;
  final String? displayName;
  final String? avatarUrl;
  const BCStoryViewer(this.userId, {this.displayName, this.avatarUrl});

  factory BCStoryViewer.fromJson(Map<String, dynamic> json) => BCStoryViewer(
    json['user_id']?.toString() ?? '',
    displayName: (json['display_name']?.toString().isNotEmpty ?? false)
        ? json['display_name'].toString()
        : null,
    avatarUrl: (json['avatar_url']?.toString().isNotEmpty ?? false)
        ? json['avatar_url'].toString()
        : null,
  );

  /// REQ-MISC-018 "excluding bots and bridged users": the bridge name
  /// (e.g. `telegram`) when [userId] matches the
  /// `@_(bridge)_(remoteId):(server)` ghost-user pattern
  /// `bridgeNameFromUserId` recognizes — the same signal `_addViewer`'s
  /// add-time warning already uses — or null for what looks like an
  /// ordinary account. Exposed on the model (rather than re-deriving it
  /// inline at each call site) so the viewer list can flag already-added
  /// bridged viewers and `_excludeBridgedViewers` can find them.
  String? get bridgeName => bridgeNameFromUserId(userId);

  /// True when [bridgeName] is non-null — this viewer looks like a bridge
  /// ghost user rather than a person.
  bool get isBridged => bridgeName != null;
}

/// Thin seam over `BareChatBackend`'s viewer-list API. Since S1's real,
/// story-room-backed implementation calls into the native FFI and needs a
/// live logged-in session, this page's widget tests inject a fake instead
/// of hitting the real singleton (the way story_composer.dart's
/// `StoryPoster` seam already does for the same reason).
abstract class StoryViewerBackend {
  Future<List<Map<String, dynamic>>> listStoryViewers();
  Future<void> inviteStoryViewer(String userId);
  Future<void> removeStoryViewer(String userId);
}

class _LiveStoryViewerBackend implements StoryViewerBackend {
  const _LiveStoryViewerBackend();

  @override
  Future<List<Map<String, dynamic>>> listStoryViewers() async {
    // ignore: avoid_dynamic_calls — S1's real implementation lands on
    // BareChatBackend from a parallel worktree; see this file's merge note.
    final dynamic backend = BareChatBackend.screen();
    final result = await backend.listStoryViewers();
    return List<Map<String, dynamic>>.from(
      (result as List).map((v) => Map<String, dynamic>.from(v as Map)),
    );
  }

  @override
  Future<void> inviteStoryViewer(String userId) async {
    // ignore: avoid_dynamic_calls
    final dynamic backend = BareChatBackend.screen();
    await backend.inviteStoryViewer(userId);
  }

  @override
  Future<void> removeStoryViewer(String userId) async {
    // ignore: avoid_dynamic_calls
    final dynamic backend = BareChatBackend.screen();
    await backend.removeStoryViewer(userId);
  }
}

class BCStoryVisibilitySettings extends StatefulWidget {
  /// Test/DI seam — defaults to the real backend. See [StoryViewerBackend].
  final StoryViewerBackend? viewerBackend;
  const BCStoryVisibilitySettings({super.key, this.viewerBackend});

  @override
  State<BCStoryVisibilitySettings> createState() =>
      _BCStoryVisibilitySettingsState();
}

class _BCStoryVisibilitySettingsState extends State<BCStoryVisibilitySettings>
    with ErrorHandler<BCStoryVisibilitySettings> {
  final _backend = BareChatBackend.screen();
  late final StoryViewerBackend _viewerBackend =
      widget.viewerBackend ?? const _LiveStoryViewerBackend();
  List<BCStoryViewer> _viewers = [];
  bool _loading = true;

  // FC #268 ("Who can see my story? doesn't handle DMs with multiple
  // accounts too well"): AccountManager is this app's single source of
  // truth for which account is active (see chat_list.dart's account
  // switcher and user_settings.dart's "Switch account" button, both of
  // which call AccountManager().switchTo). Listening for its changes here
  // — instead of loading once in initState and trusting that forever — is
  // what stops this page from showing a *previous* account's viewer list
  // after the user switches accounts while it happens to be open in the
  // nav stack (GoRoute pages aren't rebuilt on pop-back-to, so initState
  // alone would never re-run). _loadGeneration additionally guards against
  // two overlapping loads (a switch that fires again before the first
  // fetch returns) applying out of order.
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    AccountManager().addListener(_onAccountChanged);
    _load();
  }

  @override
  void dispose() {
    AccountManager().removeListener(_onAccountChanged);
    super.dispose();
  }

  void _onAccountChanged() => _load();

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    // Only flip back to the loading spinner for a *re*-load (e.g. the
    // account-changed listener firing while a previous list is already on
    // screen) — the field's own initial value covers the very first call
    // from initState, so this avoids a setState() during the synchronous
    // part of initState() for no reason.
    if (mounted && !_loading) setState(() => _loading = true);
    try {
      final result = await _viewerBackend.listStoryViewers();
      final viewers = result
          .map((v) => BCStoryViewer.fromJson(Map<String, dynamic>.from(v)))
          .toList();
      if (!mounted || generation != _loadGeneration)
        return; // superseded by a newer load
      setState(() {
        _viewers = viewers;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _loading = false);
      showError(e, label: L10n.of(context).failedToLoadViewers);
    }
  }

  Future<void> _addViewer() async {
    // Reuses the same manual-user-id-entry dialog room_settings.dart's
    // "Invite Member" uses, rather than building a new user-search UI —
    // this app has no user-directory search widget to reuse instead.
    final l10n = L10n.of(context);
    final userId = await showDialog<String>(
      context: context,
      builder: (ctx) => BCInputDialog(
        title: l10n.addViewer,
        label: l10n.roomSettingsUserIdExample,
      ),
    );
    if (userId == null || userId.isEmpty || !mounted) return;

    // FC #272: FluffyChat's old story feature *auto-suggested* bots/bridged
    // users as viewer candidates — the actual complaint was the automatic
    // suggestion, not the mere ability to add one. This page never
    // suggests anyone (see the class doc comment), so that half is already
    // fixed structurally. For a manual add, the right middle ground is a
    // non-blocking warning: silently inviting a detected bridge ghost is
    // surprising, but flatly refusing would block a legitimate intentional
    // invite (e.g. a bridged bot the author actually wants watching their
    // story). Cancelling here is itself how a single candidate gets
    // excluded at add-time; for viewers already on the list (added before
    // this page existed, or added anyway through this same dialog), see
    // `_excludeBridgedViewers` below, which uses the same
    // `bridgeNameFromUserId` signal to offer a real, explicit bulk removal.
    final bridge = bridgeNameFromUserId(userId);
    if (bridge != null) {
      final proceed = await confirmDialog(
        context,
        title: l10n.bridgedAccountTitle,
        message: l10n.bridgedAccountAddAnywayMessage(userId, bridge),
        confirmLabel: l10n.addAnyway,
      );
      if (!proceed || !mounted) return;
    }

    try {
      await _viewerBackend.inviteStoryViewer(userId);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.addedUser(userId))));
        await _load();
      }
    } catch (e) {
      if (mounted) showError(e, label: l10n.failedToAddViewer);
    }
  }

  Future<void> _removeViewer(BCStoryViewer viewer) async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.removeViewer,
      message: l10n.stopViewerFromSeeingStory(
        viewer.displayName ?? viewer.userId,
      ),
      confirmLabel: l10n.remove,
      destructive: true,
    );
    if (!confirm || !mounted) return;
    try {
      await _viewerBackend.removeStoryViewer(viewer.userId);
      if (mounted) {
        setState(() => _viewers.removeWhere((v) => v.userId == viewer.userId));
      }
    } catch (e) {
      if (mounted) showError(e, label: l10n.failedToRemoveViewer);
    }
  }

  /// REQ-MISC-018 "excluding bots and bridged users": a real, explicit
  /// exclude action — not just a warning — for viewers already on the
  /// story's allowlist. Unlike `_addViewer`'s per-candidate warning (which
  /// only guards new adds), this finds every currently-listed viewer whose
  /// id matches `bridgeNameFromUserId`'s ghost-user pattern (surfaced via
  /// [BCStoryViewer.isBridged]) and, after one confirm, revokes all of them
  /// at once via the same `removeStoryViewer` FFI call `_removeViewer` uses
  /// per-viewer. Never runs on its own — see the "Bridged accounts can see
  /// your story" banner in build(), the only caller — so this stays an
  /// explicit user action, not an auto-exclude.
  Future<void> _excludeBridgedViewers() async {
    final bridged = _viewers.where((v) => v.isBridged).toList();
    if (bridged.isEmpty || !mounted) return;
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.excludeBridgedAccountsTitle,
      message: l10n.excludeBridgedAccountsMessage(bridged.length),
      confirmLabel: l10n.excludeAll,
      destructive: true,
    );
    if (!confirm || !mounted) return;

    final excludedIds = <String>{};
    for (final viewer in bridged) {
      try {
        await _viewerBackend.removeStoryViewer(viewer.userId);
        excludedIds.add(viewer.userId);
      } catch (e) {
        if (mounted) {
          showError(e, label: l10n.failedToExcludeViewer(viewer.userId));
        }
      }
    }
    if (mounted && excludedIds.isNotEmpty) {
      setState(
        () => _viewers.removeWhere((v) => excludedIds.contains(v.userId)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.whoCanViewMyStory)),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addViewer,
        icon: const BCIcon(BCIcons.userPlus),
        label: Text(l10n.addViewer),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
              children: [
                // FC #265 ("Stories feature has huge privacy implications"):
                // make the model legible, not just correct — the user
                // shouldn't have to trust that this works, they should be
                // able to read it.
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BCIcon(
                        BCIcons.shieldPrivacy,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          l10n.storyVisibilityExplanation,
                          style: TextStyle(
                            fontSize: 13,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                // REQ-MISC-018 "excluding bots and bridged users": surfaced
                // only when there's actually something to exclude — an
                // empty/all-human viewer list shows no banner at all, so
                // this never nags. Tapping "Exclude all" is the one thing
                // that removes bridge-pattern viewers already on the list;
                // see _excludeBridgedViewers's doc comment for why this is
                // still an explicit action, not an auto-exclude.
                if (_viewers.any((v) => v.isBridged))
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        BCIcon(
                          BCIcons.bot,
                          color: theme.colorScheme.onErrorContainer,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            l10n.bridgedAccountsCanSeeStory(
                              _viewers.where((v) => v.isBridged).length,
                            ),
                            style: TextStyle(
                              fontSize: 13,
                              color: theme.colorScheme.onErrorContainer,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _excludeBridgedViewers,
                          child: Text(l10n.excludeAll),
                        ),
                      ],
                    ),
                  ),
                if (_viewers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 32),
                    child: Center(
                      child: Text(
                        l10n.noOneCanSeeYourStoryYet,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                else
                  ..._viewers.map(
                    (v) => Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: BCAvatar(
                          avatarUrl: v.avatarUrl,
                          name: v.displayName ?? v.userId,
                          resolveMxc: _backend.resolveMxc,
                        ),
                        title: Text(v.displayName ?? v.userId),
                        subtitle: v.displayName != null ? Text(v.userId) : null,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // REQ-MISC-018: flags an already-listed bridged
                            // viewer inline, so the author doesn't have to
                            // recognize bridgeNameFromUserId's id pattern
                            // themselves to know who the banner/bulk action
                            // above would exclude.
                            if (v.isBridged)
                              Tooltip(
                                message: l10n.bridgeNameBridgedAccount(
                                  v.bridgeName ?? '',
                                ),
                                child: BCIcon(
                                  BCIcons.bot,
                                  color: theme.colorScheme.error,
                                  size: 20,
                                ),
                              ),
                            IconButton(
                              icon: const BCIcon(BCIcons.userMinus),
                              tooltip: v.isBridged
                                  ? l10n.excludeBridgedAccountTooltip
                                  : l10n.removeViewer,
                              onPressed: () => _removeViewer(v),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
