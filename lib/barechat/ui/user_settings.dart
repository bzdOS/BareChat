// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_USER_SETTINGS
/// purpose: The user settings screen: profile, account, security, privacy
///   and story visibility entries for the signed-in account.
// END_USER_SETTINGS
import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/ui/store_choice.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart'
    show BCPalette;
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/ui/add_account.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AccountSwitchIds, AccountSwitchKeys, UserSettingsIds, UserSettingsKeys;
import 'package:barechat/barechat/ui/sign_out_progress.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/app_lock_usecase.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/features/locale_names.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/locale_review_badge.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

/// Tile width below which the language picker moves under its title.
const double _kLanguageNarrowWidth = 360;

class BCUserSettings extends StatefulWidget {
  const BCUserSettings({super.key});

  @override
  BCUserSettingsState createState() => BCUserSettingsState();
}

class BCUserSettingsState extends State<BCUserSettings> {
  final BareChatBackend _backend = BareChatBackend();
  final AppLockUseCase _appLock = AppLockUseCase();
  final BiometricUseCase _biometricUseCase = BiometricUseCase();
  final _nameCtrl = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  bool _uploading = false;
  bool _biometricAvailable = false;

  /// REQ-ROOM-025: true while an export-session file write is in flight.
  bool _exportSessionBusy = false;
  String? _displayName;
  String? _avatarUrl;
  String? _error;

  /// REQ-MISC-030: true when [_load]'s `getOwnDisplayName()` call failed.
  /// Distinct from `_displayName == null`, which also holds when the fetch
  /// genuinely succeeded and the user simply has no display name set --
  /// without this flag the two are indistinguishable to the user, and the
  /// field is editable and saves whatever is typed, so a blank field read
  /// as "no name" risks the user overwriting a real server-side name.
  bool _displayNameFetchFailed = false;

  /// True when that failure was a TIMEOUT rather than a refusal or a missing
  /// endpoint. It changes only which sentence the field carries: "the server did
  /// not answer" is something the user can act on (try again, check the
  /// connection), and silently folding it into "could not load" is how a dead
  /// homeserver ends up looking like an empty profile.
  ///
  /// Deliberately NOT a page-level banner: REQ-MISC-028 exists because a
  /// failing profile fetch once replaced the WHOLE Settings body with one error
  /// line, taking password change and device management with it. A server that
  /// merely answers slowly must not do that either.
  bool _displayNameFetchTimedOut = false;

  /// REQ-MISC-016 (MSC4133): custom profile fields (pronouns, website, ...).
  List<Map<String, String>> _customFields = [];
  bool _fieldsLoading = true;
  bool _fieldsUnsupported = false;

  /// The custom-fields request got no answer in time: the server is
  /// unreachable, which is not the same as "the server has no such feature".
  bool _fieldsTimedOut = false;
  // A sync that finished before this page opened must count too, or the page
  // says "connecting" while the room list says "Synced".
  late bool _syncSucceeded = _backend.hasSynced;
  StreamSubscription? _syncSub;

  @override
  void initState() {
    super.initState();
    _nameCtrl.addListener(_onNameChanged);
    // The preference rows show what AppState holds, also after it puts a
    // refused choice back.
    AppState().addListener(_onAppState);
    _syncSub = _backend.onSync.listen((r) {
      // Local re-emissions carry an empty nextBatch; only a server sync counts.
      if (mounted && r.nextBatch.isNotEmpty) {
        setState(() => _syncSucceeded = true);
      }
    });
    _load();
    _loadCustomFields();
    _checkBiometricAvailability();
  }

  Future<void> _checkBiometricAvailability() async {
    if (!PlatformInfos.supportsAppLock) return;
    final available = await _biometricUseCase.isAvailable();
    if (mounted) setState(() => _biometricAvailable = available);
  }

  void _onAppState() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AppState().removeListener(_onAppState);
    _syncSub?.cancel();
    _nameCtrl.removeListener(_onNameChanged);
    _nameCtrl.dispose();
    super.dispose();
  }

  /// Gives a settings row the page's one grid: full width, so the row starts at
  /// the left edge like every other row's label above it. Without it the
  /// cross-axis alignment comes from the scroll view's default and short rows
  /// (a caption, a paragraph) sit centred under a left-aligned heading.
  static Widget _fullWidth(Widget row) =>
      SizedBox(width: double.infinity, child: row);

  /// One heading style for every section of the page: a titled block with the
  /// same gap above it, instead of 12pt captions that looked like body text
  /// and sat 8, 16 or 24 px below the previous block.
  Widget _sectionHeader(
    ThemeData theme,
    String text, {
    String? tooltip,
    Key? key,
    double top = 28,
  }) {
    final label = Text(
      text,
      key: key,
      style: theme.textTheme.titleSmall?.copyWith(
        color: theme.colorScheme.primary,
      ),
    );
    return _SectionStart(
      child: Padding(
        padding: EdgeInsets.only(top: top, bottom: 8),
        child: Semantics(
          header: true,
          child: tooltip == null
              ? label
              : BCHoverTip(
                  message: tooltip,
                  semanticsTooltip: true,
                  child: label,
                ),
        ),
      ),
    );
  }

  /// In a wide window every section sits on a card of its own.
  static List<Widget> _carded(BuildContext context, List<Widget> rows) {
    final full = rows.map(_fullWidth).toList();
    if (MediaQuery.sizeOf(context).width < settingsNavFrom) return full;
    final groups = <List<Widget>>[[]];
    for (final (i, row) in rows.indexed) {
      if (row is _SectionStart && groups.last.isNotEmpty) groups.add([]);
      groups.last.add(full[i]);
    }
    return [for (final group in groups) BCSettingsCard(children: group)];
  }

  /// What the avatar's letter fallback shows: the display name when the server
  /// gave us one, otherwise the localpart of the MXID — which always exists.
  /// The question mark BCAvatar draws for a null name was the visible symptom
  /// of a fetch that had not answered yet; the localpart is the same string
  /// the account is known by, so the initial is real rather than a placeholder.
  String? get _avatarInitialSource {
    final name = _displayName;
    if (name != null && name.trim().isNotEmpty) return name.trim();
    final userId = _backend.userId;
    if (userId == null || userId.isEmpty) return null;
    final local = userId.startsWith('@') ? userId.substring(1) : userId;
    final cut = local.indexOf(':');
    return cut > 0 ? local.substring(0, cut) : local;
  }

  void _onNameChanged() {
    if (mounted) setState(() {});
  }

  /// How long one profile field may take before the page says so.
  ///
  /// Both profile getters are BLOCKING FFI calls: the Dart side is `async`
  /// but the native call runs on this thread, and `barechat_get_own_display_
  /// name` waits for the request with no bound of its own. A server that
  /// accepts the connection and then goes quiet therefore left the Settings
  /// screen spinning with no way out. The native side now bounds the wait too;
  /// this is the Dart-side belt to those braces, and the number sits ABOVE the
  /// native bound on purpose, so a user gets the specific native wording
  /// rather than this generic one.
  static const Duration _changePasswordTimeout = Duration(seconds: 30);
  static const Duration _profileFieldTimeout = Duration(seconds: 25);

  /// One profile field's outcome. A field never takes the page down with it:
  /// REQ-MISC-028 wanted a homeserver without the display-name endpoint to
  /// still render everything else, and REQ-MISC-030 wanted the field itself to
  /// distinguish "could not load" from "no name set".
  ///
  /// Takes the call as a thunk, not a future: a getter that throws BEFORE it
  /// returns its future — synchronously, on this line — would otherwise land in
  /// `_load()`'s catch and replace the whole page with one error line, which is
  /// the exact shape REQ-MISC-028 removed. `rust_sdk_backend`'s getters are
  /// `async` and cannot do that today; a guard that only handles the async shape
  /// is a guard waiting for the day one of them stops being.
  Future<({String? value, bool failed, bool timedOut})> _guard(
    String what,
    Future<String> Function() call,
  ) async {
    try {
      return (
        value: await call().timeout(
          _profileFieldTimeout,
          onTimeout: () => throw TimeoutException(what),
        ),
        failed: false,
        timedOut: false,
      );
    } on TimeoutException catch (e) {
      debugPrint('BCUserSettingsPage: $what timed out: $e');
      return (value: null, failed: true, timedOut: true);
    } catch (e) {
      debugPrint('BCUserSettingsPage: $what failed: $e');
      return (value: null, failed: true, timedOut: false);
    }
  }

  Future<void> _load() async {
    try {
      // Concurrent, and each one bounded. They used to be awaited one after
      // the other, so a slow display-name call put the avatar behind it and
      // the page's worst case was the SUM of two stalls; concurrently it is
      // the slower of the two.
      final results = await Future.wait([
        _guard('getOwnDisplayName', _backend.getOwnDisplayName),
        _guard('getOwnAvatarUrl', _backend.getOwnAvatarUrl),
      ], eagerError: false);
      final name = results[0];
      final avatar = results[1];
      if (!mounted) return;
      setState(() {
        _displayName = name.value;
        _displayNameFetchFailed = name.failed;
        _displayNameFetchTimedOut = name.timedOut;
        _avatarUrl = avatar.value;
        if (name.value != null) _nameCtrl.text = name.value!;
        _loading = false;
      });
    } catch (e) {
      // Reached only by something outside the two guarded fields. Not
      // `e.toString()`: this renders through errorWithMessage, so the raw text
      // would sit inside a localized sentence and put the backend's wording —
      // "Exception: ..." — on screen. The raw text stays in the log above.
      debugPrint('BCUserSettingsPage: profile load failed: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = L10n.of(context).userSettingsProfileLoadFailed;
      });
    }
  }

  /// Runs the two profile loads again after a failed or silent server.
  void _retryProfile() {
    setState(() {
      _loading = true;
      _displayNameFetchFailed = false;
      _displayNameFetchTimedOut = false;
      _fieldsLoading = true;
      _fieldsTimedOut = false;
      _fieldsUnsupported = false;
    });
    _load();
    _loadCustomFields();
  }

  Future<void> _saveDisplayName() async {
    final l10n = L10n.of(context);
    final name = _nameCtrl.text.trim();
    if (name.isEmpty || name == _displayName) return;
    setState(() => _saving = true);
    try {
      await _backend.setDisplayName(name);
      if (mounted) {
        setState(() {
          _displayName = name;
          _saving = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.userSettingsDisplayNameUpdated)),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsFailed('$e'))));
      }
    }
  }

  Future<void> _pickAvatar() async {
    final l10n = L10n.of(context);
    final picker = ImagePicker();
    final xFile = await picker.pickImage(source: ImageSource.gallery);
    if (xFile == null) return;
    setState(() => _uploading = true);
    try {
      final bytes = await xFile.readAsBytes();
      final mxcUrl = await _backend.uploadMedia(
        bytes,
        'image/jpeg',
        filename: xFile.name,
      );
      if (mxcUrl == null) throw Exception('Upload returned no URL');
      await _backend.setOwnAvatar(mxcUrl);
      if (mounted) {
        setState(() => _avatarUrl = mxcUrl);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsAvatarUpdated)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsFailed('$e'))));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _removeAvatar() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.userSettingsRemoveAvatar,
      message: l10n.userSettingsRemoveAvatarConfirm,
      confirmLabel: l10n.remove,
      cancelLabel: l10n.cancel,
      destructive: true,
    );
    if (!confirm) return;
    try {
      await _backend.setOwnAvatar('');
      if (mounted) {
        setState(() => _avatarUrl = null);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsAvatarRemoved)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsFailed('$e'))));
      }
    }
  }

  /// REQ-MISC-016: loaded separately from [_load] — a homeserver that
  /// doesn't support MSC4133 will fail this call, and that shouldn't block
  /// the display name/avatar section (which always works) from showing.
  Future<void> _loadCustomFields() async {
    try {
      final fields = await _backend.listCustomProfileFields().timeout(
        _profileFieldTimeout,
      );
      if (!mounted) return;
      setState(() {
        _customFields = fields;
        _fieldsLoading = false;
        _fieldsUnsupported = false;
        _fieldsTimedOut = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fieldsLoading = false;
        _fieldsTimedOut = e is TimeoutException;
        _fieldsUnsupported = e is! TimeoutException;
      });
    }
  }

  /// REQ-MISC-016: the dialog's text controllers live on [_CustomFieldDialog]
  /// itself (a real StatefulWidget), not created here and disposed the
  /// moment [showDialog] returns — a dialog's pop *transition* keeps
  /// rebuilding its content for a few more frames after Navigator.pop is
  /// called, and a controller disposed immediately after await would get
  /// used-after-dispose during that animation. Tying the controllers to the
  /// dialog widget's own lifecycle (created in initState, disposed in
  /// dispose) sidesteps the race entirely — the same pattern BCInputDialog
  /// in widgets/dialogs.dart already uses.
  Future<void> _editCustomField({
    String? existingKey,
    String? existingValue,
  }) async {
    final l10n = L10n.of(context);
    final result = await showDialog<({String key, String value})>(
      context: context,
      builder: (ctx) => _CustomFieldDialog(
        existingKey: existingKey,
        existingValue: existingValue,
      ),
    );
    if (result == null) return;
    final key = result.key;
    final value = result.value;
    if (key.isEmpty || value.isEmpty) return;
    if (key == 'avatar_url' || key == 'displayname') {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.userSettingsFieldNameReserved)),
        );
      }
      return;
    }
    try {
      await _backend.setProfileField(key, value);
      await _loadCustomFields();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.userSettingsProfileFieldSaved)),
        );
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsFailed('$e'))));
    }
  }

  Future<void> _deleteCustomField(String key) async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.userSettingsRemoveField,
      message: l10n.userSettingsRemoveFieldConfirm(key),
      confirmLabel: l10n.remove,
      cancelLabel: l10n.cancel,
      destructive: true,
    );
    if (!confirm) return;
    try {
      await _backend.deleteProfileField(key);
      await _loadCustomFields();
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.userSettingsFailed('$e'))));
    }
  }

  Future<void> _switchAccount() async {
    final l10n = L10n.of(context);
    final am = AccountManager();
    if (am.accounts.length < 2) return;
    final index = await showAdaptiveSheet<int>(
      context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Dynamic rows (userId): each row carries the same id and a
            // scenario picks one by index, never by its text.
            Column(
              key: AccountSwitchKeys.accountSwitchRows,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < am.accounts.length; i++)
                  withSemanticsId(
                    AccountSwitchIds.accountSwitchRows,
                    ListTile(
                      leading: BCAvatar(
                        radius: 16,
                        name: am.accounts[i].userId.isEmpty
                            ? null
                            : am.accounts[i].userId[0],
                      ),
                      title: Text(am.accounts[i].userId),
                      trailing: Icon(
                        am.activeIndex == i
                            ? Icons.check_circle
                            : Icons.circle_outlined,
                      ),
                      onTap: () => Navigator.pop(ctx, i),
                    ),
                  ),
              ],
            ),
            const Divider(),
            withSemanticsId(
              AccountSwitchIds.accountSwitchLogout,
              ListTile(
                key: AccountSwitchKeys.accountSwitchLogout,
                leading: const Icon(Icons.logout),
                title: Text(l10n.logout),
                onTap: () {
                  Navigator.pop(ctx);
                  _logout();
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (index == null || index == am.activeIndex) return;
    // REQ-MISC-008 (FC #1647, "Switch account cause null value problem"):
    // this used to `await` switchTo with no try/catch — a failure partway
    // (BareChatBackend.init disposes the OLD backend before the NEW
    // account's own init even runs, so a genuine failure there — a
    // corrupted/missing db file, a native FFI error — can leave the app
    // looking logged-out/null mid-transition) surfaced as a raw unhandled
    // exception instead of a readable message, and left this method
    // without ever reaching its own success snackbar or any error one.
    try {
      await am.switchTo(index, backend: _backend);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.userSettingsCouldNotSwitchAccount(friendlyError(e, l10n)),
            ),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    // If the switched-to account has no valid session, navigate to login.
    if (!_backend.isLoggedIn) {
      if (mounted) context.go('/bc/login');
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.userSettingsSwitchedAccount)));
  }

  /// REQ-ROOM-025: export this account's session (homeserver + user
  /// id/device id/access+refresh tokens — see MatrixBackend.exportSession's
  /// doc comment for exactly what "session" means here, and why it's
  /// deliberately NOT a full account-data/message-history export) as a
  /// passphrase-encrypted file. Same "write straight to Downloads, fall
  /// back to app documents" pattern theme_settings.dart's `_exportTheme`
  /// already uses, rather than a file_picker "Save As" dialog (this
  /// codebase doesn't use one anywhere for saving, only for picking
  /// existing files).
  Future<void> _exportSession() async {
    final l10n = L10n.of(context);
    final passphrase = await _promptExportPassphrase();
    if (passphrase == null || !mounted) return;
    setState(() => _exportSessionBusy = true);
    try {
      final exportJson = await _backend.exportSession(passphrase);
      final dir = await AppDirs.downloads() ?? await AppDirs.documents();
      final file = File(
        '${dir.path}/barechat_session_${DateTime.now().millisecondsSinceEpoch}.bcsession',
      );
      await file.writeAsString(exportJson);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.userSettingsSessionExported(file.path))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.exportFailedMessage('$e'))));
      }
    } finally {
      if (mounted) setState(() => _exportSessionBusy = false);
    }
  }

  /// Prompts for the export passphrase twice (typo protection — unlike a
  /// login password, there is no way to recover or reset a wrong one
  /// later: this file plus the passphrase together ARE the credential).
  /// Returns null if cancelled.
  Future<String?> _promptExportPassphrase() async {
    final l10n = L10n.of(context);
    final passCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? error;
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(l10n.userSettingsExportSessionTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.userSettingsExportSessionExplanation),
                const SizedBox(height: 12),
                if (error != null) ...[
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(dialogContext).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                hideValueFromSemantics(
                  label: l10n.loginPassphraseLabel,
                  child: TextField(
                    controller: passCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: l10n.loginPassphraseLabel,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                hideValueFromSemantics(
                  label: l10n.userSettingsConfirmPassphrase,
                  child: TextField(
                    controller: confirmCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: l10n.userSettingsConfirmPassphrase,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () {
                if (passCtrl.text.isEmpty) {
                  setDialogState(
                    () => error = l10n.userSettingsEnterAPassphrase,
                  );
                  return;
                }
                if (passCtrl.text != confirmCtrl.text) {
                  setDialogState(
                    () => error = l10n.userSettingsPassphrasesDoNotMatch,
                  );
                  return;
                }
                Navigator.of(dialogContext).pop(passCtrl.text);
              },
              child: Text(l10n.userSettingsExport),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _logout() async {
    final l10n = L10n.of(context);
    final account =
        _displayName ?? _backend.userId ?? l10n.userSettingsThisAccount;
    final confirm = await confirmDialog(
      context,
      title: l10n.logout,
      message: l10n.userSettingsLogoutConfirm(account),
      confirmLabel: l10n.logout,
      cancelLabel: l10n.cancel,
      destructive: true,
    );
    if (!confirm || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final ended = await signOutWithProgress(context, 'user');
    if (!ended) {
      messenger?.showSnackBar(
        SnackBar(content: Text(l10n.logoutServerNotReached)),
      );
    }
    if (!mounted) return;
    context.go('/bc/login');
  }

  /// REQ-AUTH-006: permanently deactivate the account server-side — unlike
  /// [_logout], this cannot be undone by signing back in. First learns
  /// which UIA stage the homeserver actually wants
  /// ([MatrixBackend.deactivateAccountUiaInfo]) before prompting for
  /// anything: a password account is prompted for its password exactly as
  /// before ([_deleteAccountWithPassword]); a genuinely SSO-only account
  /// (no password ever set — its 401 names `m.login.sso`, not
  /// `m.login.password`) is never shown a password field it could never
  /// fill in with anything the server would accept, and instead goes
  /// through the browser-based fallback flow ([_deleteAccountWithSsoFallback]
  /// — see [DeactivateUiaInfo]'s doc comment for why that's the only way to
  /// complete `m.login.sso` at all).
  Future<void> _showDeleteAccountDialog() async {
    final l10n = L10n.of(context);
    final account =
        _displayName ?? _backend.userId ?? l10n.userSettingsThisAccount;
    final confirm = await confirmDialog(
      context,
      title: l10n.deleteAccount,
      message: l10n.userSettingsDeleteAccountConfirm(account),
      confirmLabel: l10n.continueText,
      cancelLabel: l10n.cancel,
      destructive: true,
    );
    if (!confirm) return;
    if (!mounted) return;

    // Captured before deactivation succeeds — that clears the backend's
    // session state (mirrors barechat_logout), so _backend.userId would
    // already read null afterward, same reason _logout() above captures it
    // before calling logout().
    final userId = _backend.userId;

    DeactivateUiaInfo info;
    try {
      info = await _backend.deactivateAccountUiaInfo();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.userSettingsFailed(friendlyError(e, l10n))),
          ),
        );
      }
      return;
    }

    bool deleted;
    if (info.ok) {
      // The homeserver required no UIA at all for this endpoint — the
      // probe call itself already deleted the account (see
      // DeactivateUiaInfo's doc comment).
      deleted = true;
    } else if (info.needs('m.login.password')) {
      deleted = await _deleteAccountWithPassword();
    } else if (info.needs('m.login.sso')) {
      deleted = await _deleteAccountWithSsoFallback(info.session);
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.userSettingsAuthMethodNotSupported)),
        );
      }
      return;
    }
    if (!deleted) return;

    // The account no longer exists server-side — remove it from this
    // device's account list too, the same cleanup _logout does.
    if (userId != null) await AccountManager().removeAccountByUserId(userId);
    if (!mounted) return;
    context.go('/bc/login');
  }

  /// Password-account path for [_showDeleteAccountDialog] — unchanged from
  /// before this session's SSO work, just extracted so it can be one of two
  /// branches instead of the only one. Requires the current password as
  /// UIA proof (see native/barechat_core/src/lib.rs:barechat_deactivate_account).
  Future<bool> _deleteAccountWithPassword() async {
    final l10n = L10n.of(context);
    var obscure = true;
    String? error;
    var deleting = false;

    final deleted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _DialogControllers(
        count: 1,
        builder: (ctrls) {
          final passwordCtrl = ctrls[0];
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) => AlertDialog(
              title: Text(l10n.devicesConfirmPasswordTitle),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (error != null) ...[
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  hideValueFromSemantics(
                    label: l10n.userSettingsCurrentPassword,
                    child: TextField(
                      controller: passwordCtrl,
                      obscureText: obscure,
                      enabled: !deleting,
                      autofillHints: const [AutofillHints.password],
                      decoration: InputDecoration(
                        labelText: l10n.userSettingsCurrentPassword,
                      ),
                    ),
                  ),
                  CheckboxListTile(
                    value: !obscure,
                    onChanged: (v) =>
                        setDialogState(() => obscure = !(v ?? false)),
                    title: Text(l10n.userSettingsShowPassword),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: deleting
                      ? null
                      : () => Navigator.of(dialogContext).pop(false),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(dialogContext).colorScheme.error,
                  ),
                  onPressed: deleting
                      ? null
                      : () async {
                          if (passwordCtrl.text.isEmpty) {
                            setDialogState(
                              () => error = l10n.userSettingsEnterYourPassword,
                            );
                            return;
                          }
                          setDialogState(() {
                            deleting = true;
                            error = null;
                          });
                          try {
                            await _backend.deactivateAccount(passwordCtrl.text);
                            if (!dialogContext.mounted) return;
                            Navigator.of(dialogContext).pop(true);
                          } catch (e) {
                            setDialogState(() {
                              deleting = false;
                              error = l10n.userSettingsFailed('$e');
                            });
                          }
                        },
                  child: deleting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(l10n.deleteAccount),
                ),
              ],
            ),
          );
        },
      ),
    );
    return deleted == true;
  }

  /// SSO-only-account path for [_showDeleteAccountDialog] — REQ-AUTH-006's
  /// "for SSO accounts, delete the account without being prompted for a
  /// password" clause. There is no password to ask for at all here; instead
  /// this drives the spec's generic UIA "Fallback" mechanism for
  /// `m.login.sso` (see [DeactivateUiaInfo]'s doc comment for why that's
  /// the only way to complete this stage), the exact same shape
  /// login.dart's `_completeGenericUiaFallback` already uses for
  /// registration (REQ-AUTH-009): send the user to the homeserver's own
  /// fallback web page for [session], let them complete SSO there, then
  /// acknowledge with just the session id.
  Future<bool> _deleteAccountWithSsoFallback(String session) async {
    final l10n = L10n.of(context);
    final accounts = AccountManager().accounts;
    final idx = AccountManager().activeIndex;
    final homeserver = (idx >= 0 && idx < accounts.length)
        ? accounts[idx].homeserver
        : '';
    if (homeserver.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.userSettingsCouldNotDetermineHomeserver)),
        );
      }
      return false;
    }
    final fallbackUrl = Uri.parse(
      await BareChatBackend().uiaFallbackUrl(
        homeserver,
        'm.login.sso',
        session,
      ),
    );

    if (!mounted) return false;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.deleteAccount),
        content: Text(l10n.userSettingsSsoDeleteExplanation),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () async {
              if (await canLaunchUrl(fallbackUrl)) {
                await launchUrl(
                  fallbackUrl,
                  mode: LaunchMode.externalApplication,
                );
              }
            },
            child: Text(l10n.loginOpenInBrowser),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.continueText),
          ),
        ],
      ),
    );
    if (proceed != true) return false;
    try {
      await _backend.deactivateAccountWithAuth({'session': session});
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.userSettingsFailed(friendlyError(e, l10n))),
          ),
        );
      }
      return false;
    }
  }

  /// Enable/disable app lock (REQ-MISC-002, REQ-PLAT-017, REQ-PLAT-018).
  /// Enabling requires setting a PIN first; disabling removes it so no
  /// stale secret survives a future re-enable.
  Future<void> _toggleAppLock(bool enable) async {
    final l10n = L10n.of(context);
    if (enable) {
      final saved = await context.push<bool>('/bc/settings/applock/setup');
      if (saved == true) {
        if (!mounted) return;
        await storeChoice(context, () => AppState().setAppLockEnabled(true));
      }
    } else {
      final confirm = await confirmDialog(
        context,
        title: l10n.disableAppLock,
        message: l10n.userSettingsDisableAppLockConfirm,
        confirmLabel: l10n.userSettingsDisable,
        cancelLabel: l10n.cancel,
        destructive: true,
      );
      if (!confirm) return;
      if (!mounted) return;
      // The PIN stays while the lock could not be turned off.
      if (!await storeChoice(
        context,
        () => AppState().setAppLockEnabled(false),
      )) {
        return;
      }
      await AppState().setAppLockBiometricEnabled(false);
      try {
        await _appLock.clearPin();
      } catch (e) {
        // A locked/corrupted keyring (see REQ-PLAT-007's fault-injection
        // test) can make this throw. The toggle above already turned app
        // lock off, so silently leaving this uncaught would just hide a
        // real error and skip the setState below with no explanation.
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                l10n.userSettingsAppLockDisabledButPinError(
                  friendlyError(e, l10n),
                ),
              ),
            ),
          );
        }
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _changePin() async {
    final l10n = L10n.of(context);
    final saved = await context.push<bool>('/bc/settings/applock/setup');
    if (saved == true && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.userSettingsPinUpdated)));
    }
  }

  /// Change the Matrix account password (REQ-PLAT-017 / REQ-AUTH-012). The
  /// homeserver requires the current password as proof (UIA) — see
  /// native/barechat_core/src/lib.rs:barechat_change_password.
  Future<void> _showChangePasswordDialog() async {
    final l10n = L10n.of(context);
    var obscure = true;
    String? error;
    var saving = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _DialogControllers(
        count: 3,
        builder: (ctrls) {
          final oldCtrl = ctrls[0];
          final newCtrl = ctrls[1];
          final confirmCtrl = ctrls[2];
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) => AlertDialog(
              title: Text(l10n.changePassword),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (error != null) ...[
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(dialogContext).colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    hideValueFromSemantics(
                      label: l10n.userSettingsCurrentPassword,
                      child: TextField(
                        controller: oldCtrl,
                        obscureText: obscure,
                        enabled: !saving,
                        autofillHints: const [AutofillHints.password],
                        decoration: InputDecoration(
                          labelText: l10n.userSettingsCurrentPassword,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    hideValueFromSemantics(
                      label: l10n.newPassword,
                      child: TextField(
                        controller: newCtrl,
                        obscureText: obscure,
                        enabled: !saving,
                        autofillHints: const [AutofillHints.newPassword],
                        decoration: InputDecoration(
                          labelText: l10n.newPassword,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    hideValueFromSemantics(
                      label: l10n.loginConfirmNewPasswordLabel,
                      child: TextField(
                        controller: confirmCtrl,
                        obscureText: obscure,
                        enabled: !saving,
                        decoration: InputDecoration(
                          labelText: l10n.loginConfirmNewPasswordLabel,
                        ),
                      ),
                    ),
                    CheckboxListTile(
                      value: !obscure,
                      onChanged: (v) =>
                          setDialogState(() => obscure = !(v ?? false)),
                      title: Text(l10n.userSettingsShowPasswords),
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving
                      ? null
                      : () => Navigator.of(dialogContext).pop(),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  onPressed: saving
                      ? null
                      : () async {
                          if (oldCtrl.text.isEmpty || newCtrl.text.isEmpty) {
                            setDialogState(
                              () => error = l10n.userSettingsFillInAllFields,
                            );
                            return;
                          }
                          if (newCtrl.text != confirmCtrl.text) {
                            setDialogState(
                              () => error =
                                  l10n.userSettingsNewPasswordsDontMatch,
                            );
                            return;
                          }
                          setDialogState(() {
                            saving = true;
                            error = null;
                          });
                          try {
                            // Bounded: an unreachable server must end in an error
                            // line in the dialog, not an endless spinner.
                            await _backend
                                .changePassword(oldCtrl.text, newCtrl.text)
                                .timeout(_changePasswordTimeout);
                            if (!dialogContext.mounted) return;
                            Navigator.of(dialogContext).pop();
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    l10n.userSettingsPasswordChanged,
                                  ),
                                ),
                              );
                            }
                          } catch (e) {
                            setDialogState(() {
                              saving = false;
                              error = l10n.userSettingsFailed('$e');
                            });
                          }
                        },
                  child: saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(l10n.change),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    // Three states, not two. `isAvailable` false means the native core did not
    // load, which is a broken installation rather than a network condition — and
    // it used to render as "offline", the same word a genuine outage produces.
    // The two need different actions from the user, so they get different words.
    final syncStatus = _backend.isInitialized && _syncSucceeded
        ? 'ready'
        : !_backend.isAvailable
        ? 'noBackend'
        : 'connecting';
    final syncStatusLabel = syncStatus == 'ready'
        ? l10n.userSettingsSyncStatusReady
        : syncStatus == 'connecting'
        ? l10n.userSettingsSyncStatusConnecting
        : l10n.userSettingsSyncStatusNoBackend;
    final accountCount = AccountManager().accounts.length;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: withHoverTooltip(
          l10n.close,
          Semantics(
            button: true,
            label: l10n.close,
            tooltip: l10n.close,
            onTap: () => Navigator.of(context).maybePop(),
            child: ExcludeSemantics(
              child: IconButton(
                tooltip: l10n.close,
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ),
        ),
        title: Semantics(
          header: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.account_box),
              const SizedBox(width: 8),
              Text(l10n.settings),
            ],
          ),
        ),
      ),
      // Never gated on _loading: the profile fetch is a network call and a
      // server that is offline must not hold local settings (account,
      // device, theme, ...) behind a spinner. The fetch shows its own small
      // spinner in the profile section instead.
      body: _error != null
          ? Center(child: Text(l10n.errorWithMessage(_error!)))
          : Center(
              // A wide window must not stretch the buttons across it.
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560 + 80),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  // Один стиль на всю страницу: подпись над содержимым,
                  // обе слева, абзацы слева. Ширину каждому ребёнку задаёт
                  // _fullWidth ниже — иначе выравнивание приходит из дефолта
                  // ScrollView (по центру), и одни и те же секции выглядят
                  // прижатыми влево, а другие — по центру.
                  children: _carded(context, [
                    if (_loading)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 12),
                            Flexible(
                              child: withSemanticsId(
                                UserSettingsIds.loadingProfile,
                                Text(
                                  l10n.userSettingsLoadingProfile,
                                  key: UserSettingsKeys.loadingProfile,
                                  style: TextStyle(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (!_loading && _displayNameFetchFailed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.errorContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.cloud_off,
                                size: 18,
                                color: theme.colorScheme.onErrorContainer,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: withSemanticsId(
                                  UserSettingsIds.serverUnavailable,
                                  Text(
                                    l10n.userSettingsServerUnavailableBanner,
                                    key: UserSettingsKeys.serverUnavailable,
                                    style: TextStyle(
                                      color: theme.colorScheme.onErrorContainer,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    _sectionHeader(
                      theme,
                      l10n.userSettingsYourPublicProfile,
                      top: 8,
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Tooltip(
                        message: l10n.userSettingsYourProfilePicture,
                        child: Text(
                          l10n.userSettingsAvatarLabel,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    // REQ-THEME-019: was a bare GestureDetector — reachable
                    // by mouse/touch only, invisible to keyboard focus
                    // traversal despite being the only way to change the
                    // avatar. Same fix as theme_settings.dart's swatches:
                    // Material + InkWell is focusable and Enter/Space-
                    // activatable by default, keeping the exact same
                    // visuals (Semantics > Tooltip > Material > InkWell,
                    // same nesting order).
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Semantics(
                        button: true,
                        label: l10n.changeYourAvatar,
                        child: Tooltip(
                          message: l10n.changeYourAvatar,
                          child: Material(
                            type: MaterialType.circle,
                            color: BCPalette.of(context).transparent,
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: _pickAvatar,
                              child: Stack(
                                children: [
                                  Container(
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: theme.colorScheme.primary,
                                        width: 2,
                                      ),
                                    ),
                                    padding: const EdgeInsets.all(2),
                                    child: BCAvatar(
                                      radius: 48,
                                      avatarUrl: _avatarUrl,
                                      // Заглушка «?» появлялась, когда имя
                                      // с сервера ещё не пришло (или не
                                      // пришло вовсе): BCAvatar рисует
                                      // первую букву `name`, а при null это
                                      // «?». Берём локальную часть MXID — он
                                      // есть всегда, и инициал получается
                                      // настоящий, а не вопросительный знак.
                                      name: _avatarInitialSource,
                                    ),
                                  ),
                                  Positioned(
                                    bottom: 0,
                                    right: 0,
                                    child: Container(
                                      padding: const EdgeInsets.all(4),
                                      decoration: BoxDecoration(
                                        color: theme.colorScheme.primary,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        Icons.camera_alt,
                                        size: 18,
                                        color: theme.colorScheme.onPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        l10n.userSettingsTapAvatarToChange,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    if (_uploading) ...[
                      const SizedBox(height: 8),
                      const Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    ],
                    const SizedBox(height: 2),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        l10n.userSettingsProfileInfoVisible,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    if (_avatarUrl != null && _avatarUrl!.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: TextButton.icon(
                            onPressed: _removeAvatar,
                            icon: const Icon(Icons.remove_circle_outline),
                            label: Text(l10n.userSettingsRemoveAvatar),
                            style: TextButton.styleFrom(
                              foregroundColor: theme.colorScheme.error,
                              minimumSize: const Size(0, 48),
                              // Zero side padding: the icon starts on the
                              // page's left edge like the text above it.
                              padding: EdgeInsets.zero,
                            ),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    // REQ-THEME-019: same bare-GestureDetector bug as the
                    // avatar above. The visible user-ID Text/copy Icon are
                    // wrapped in ExcludeSemantics: without it, Text's own
                    // default semantics label would merge into this outer
                    // Semantics node (Flutter merges unless a descendant is
                    // its own boundary), turning the clean "Copy user ID:
                    // $userId" a screen reader announces into a duplicated
                    // "Copy user ID: $userId\n$userId" (same fix applied to
                    // image_filter_editor.dart's filter-preset chips).
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Semantics(
                        button: true,
                        label: l10n.userSettingsCopyUserIdSemantics(
                          _backend.userId ?? '',
                        ),
                        child: Tooltip(
                          message: l10n.memberListCopyUserId,
                          child: Material(
                            color: BCPalette.of(context).transparent,
                            child: InkWell(
                              onTap: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await Clipboard.setData(
                                  ClipboardData(text: _backend.userId ?? ''),
                                );
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(l10n.memberListUserIdCopied),
                                  ),
                                );
                              },
                              child: ExcludeSemantics(
                                // Tap-target gate: this row rendered 1232.0x28.5
                                // where Material requires 48x48 — the same shape
                                // as chat_view.dart's room-name/topic header
                                // targets, fixed there with an identical
                                // ConstrainedBox minimum.
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minWidth: 48,
                                    minHeight: 48,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _backend.userId ?? '',
                                        style: TextStyle(
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                          fontSize: 13,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(
                                        Icons.copy,
                                        size: 14,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    // The session facts (caption, server, sync status, sync
                    // policy) are one status panel; as separate siblings they
                    // were four stops and read as four lines of restating copy.
                    // One merged node reads them in order and stops once.
                    mergedControlSemantics(
                      'user-settings-session',
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _sectionHeader(
                            theme,
                            l10n.userSettingsSessionLabel,
                            tooltip: l10n.userSettingsSessionTooltip,
                            top: 12,
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: BCHoverTip(
                              semanticsTooltip: true,
                              message: l10n.userSettingsHomeserverTooltip,
                              child: Text(
                                l10n.userSettingsServerLabel(
                                  _backend.homeserver ??
                                      l10n.userSettingsUnknown,
                                ),
                                style: TextStyle(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: BCHoverTip(
                              semanticsTooltip: true,
                              message: l10n.userSettingsBackendConnectedTooltip,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  BCHoverTip(
                                    semanticsTooltip: true,
                                    message: l10n.userSettingsSyncStatusTooltip,
                                    child: Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: syncStatus == 'ready'
                                            ? theme.colorScheme.primary
                                            : theme.colorScheme.error,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  // Flexible: the "unavailable — the app is missing its
                                  // native core" wording is ~760px wide at 12pt, so on a
                                  // phone-width window the unbounded Text overflowed the
                                  // Row and the end of the sentence was cut off.
                                  Flexible(
                                    child: Text(
                                      l10n.userSettingsSyncStatusLabel(
                                        syncStatusLabel,
                                      ),
                                      style: TextStyle(
                                        color: syncStatus == 'ready'
                                            ? theme.colorScheme.onSurfaceVariant
                                            : theme.colorScheme.error,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          // MXID больше не дублируется: строки «Вы вошли как …»
                          // под копируемым идентификатором убраны — одно и то же
                          // дважды подряд, и копируемая строка выше уже несёт
                          // подпись-тултип этого поля.
                          const SizedBox(height: 4),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l10n.userSettingsSyncAutomaticExplanation,
                              style: TextStyle(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    _sectionHeader(
                      theme,
                      l10n.userSettingsDisplayNameWhatOthersSee,
                    ),
                    // Tooltip с тем же смыслом, что заголовок секции выше,
                    // убран: два объяснения одного и того же на расстоянии
                    // одного поля — на экране это читалось как пять строк
                    // об одном. Имя поля несёт hintText (оно нужно полю и
                    // для скринридера), заголовок остаётся подписью секции.
                    TextField(
                      controller: _nameCtrl,
                      decoration: InputDecoration(
                        labelText: l10n.userSettingsDisplayNameLabel,
                        hintText: l10n.userSettingsYourDisplayNameHint,
                        border: const OutlineInputBorder(),
                        // REQ-MISC-030: when the fetch failed the field is
                        // switched off and neutral. The red notice at the
                        // top of the page already says the server is
                        // unavailable; repeating it as an error box on the
                        // field read as a second, broken control. The helper
                        // below still says the name was not loaded, so a
                        // blank field is not mistaken for "no name set", and
                        // a disabled field cannot overwrite the unseen name.
                        // `helper:` (a widget) wraps; a string would be cut
                        // to one line.
                        helper: _displayNameFetchFailed
                            ? Text(
                                _displayNameFetchTimedOut
                                    ? l10n.userSettingsDisplayNameFetchTimedOut
                                    : l10n.userSettingsDisplayNameFetchFailed,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              )
                            : null,
                        prefixIcon: _displayNameFetchFailed
                            ? Icon(
                                Icons.error_outline,
                                color: theme.colorScheme.onSurfaceVariant,
                              )
                            : null,
                      ),
                      enabled: !_displayNameFetchFailed,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _saveDisplayName(),
                    ),
                    if (_displayNameFetchFailed)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: _retryProfile,
                          child: Text(l10n.retry),
                        ),
                      ),
                    if (_nameCtrl.text.length > 30)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.userSettingsDisplayNameTooLong,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    // REQ-MISC-030: this hint asserts the user genuinely has
                    // no display name set, which is not known when the fetch
                    // itself failed -- the errorText above already covers
                    // that case, so this must not also fire and contradict it.
                    if (!_loading &&
                        _displayName == null &&
                        !_displayNameFetchFailed)
                      Padding(
                        padding: EdgeInsets.zero,
                        child: Text(
                          l10n.userSettingsSetADisplayName,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    // Где именно имя видно — вторая из двух оставленных
                    // строк. Это не дубль заголовка: заголовок говорит, ЧТО
                    // такое имя, эта — ГДЕ оно появляется (рядом с
                    // сообщениями). Строка запинена тестом
                    // user_settings_name_explanations_test, и снимать её было
                    // бы ровно тем «косметическим» движением, которого этот
                    // тест и сторожит.
                    const SizedBox(height: 2),
                    Text(
                      l10n.userSettingsDisplayNameShownToMembers,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        '${_nameCtrl.text.length}/100',
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: FilledButton.tonal(
                          onPressed: _saving || _displayNameFetchFailed
                              ? null
                              : _saveDisplayName,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 0,
                            ),
                          ),
                          child: _saving
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(l10n.save),
                        ),
                      ),
                    ),
                    _sectionHeader(
                      theme,
                      l10n.userSettingsCustomProfileFields,
                      tooltip: l10n.userSettingsExtraFieldsTooltip,
                      top: 28,
                    ),
                    if (_fieldsLoading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: LinearProgressIndicator(),
                      )
                    else if (_fieldsTimedOut)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: withSemanticsId(
                          UserSettingsIds.customFieldsTimedOut,
                          Text(
                            l10n.userSettingsCustomFieldsTimedOut,
                            key: UserSettingsKeys.customFieldsTimedOut,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ),
                      )
                    else if (_fieldsUnsupported)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          l10n.userSettingsHomeserverNoExtendedFields,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else ...[
                      for (final field in _customFields)
                        Card(
                          child: ListTile(
                            dense: true,
                            title: Text(field['key'] ?? ''),
                            subtitle: Text(field['value'] ?? ''),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.edit, size: 18),
                                  tooltip: l10n.edit,
                                  onPressed: () => _editCustomField(
                                    existingKey: field['key'],
                                    existingValue: field['value'],
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    size: 18,
                                  ),
                                  tooltip: l10n.remove,
                                  onPressed: () =>
                                      _deleteCustomField(field['key']!),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                    if (!_fieldsUnsupported)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SizedBox(
                          height: 48,
                          child: TextButton.icon(
                            onPressed: _editCustomField,
                            icon: const Icon(Icons.add),
                            label: Text(l10n.userSettingsAddCustomField),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 48),
                              padding: EdgeInsets.zero,
                            ),
                          ),
                        ),
                      ),
                    _sectionHeader(theme, l10n.userSettingsMoreSettings),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () => context.push('/bc/settings/devices'),
                        icon: const Icon(Icons.devices),
                        label: Text(l10n.devices),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            context.push('/bc/settings/notifications'),
                        icon: const Icon(Icons.notifications_outlined),
                        label: Text(l10n.notifications),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () => context.push('/bc/settings/backup'),
                        icon: const Icon(Icons.cloud_outlined),
                        label: Text(l10n.chatBackup),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () => context.push('/bc/settings/platform'),
                        icon: const Icon(Icons.desktop_windows),
                        label: Text(l10n.desktopSettings),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () => context.push('/bc/settings/downloads'),
                        icon: const Icon(Icons.download_outlined),
                        label: Text(l10n.downloads),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // REQ-MEDIA-034: BCMediaSettings's "Auto-load images"
                    // toggle (and link previews, captions, sticker size,
                    // media cache) existed but had no way to reach it from
                    // the running app.
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () => context.push('/bc/settings/media'),
                        icon: const Icon(Icons.perm_media_outlined),
                        label: Text(l10n.mediaAndDisplay),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // REQ-MISC-018/FC #265/#268/#272: explicit, manual
                    // invite-only story-viewer management — see
                    // story_visibility_settings.dart.
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            context.push('/bc/settings/story-visibility'),
                        // The longest word of the ru label
                        // ("просматривать") plus its neighbour must fit one
                        // line at 400 px, or the label takes three lines; the
                        // default 24 px side padding leaves too little.
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        icon: const Icon(Icons.auto_stories_outlined),
                        label: Text(l10n.whoCanViewMyStory),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // REQ-THEME-017/REQ-PLAT-033: BCAppSettings (every
                    // generated `page="settings"` row — "Hide app content in
                    // recents", "Room list sidebar on wide screens", and
                    // ~30 others with no dedicated screen of their own) was
                    // fully implemented but unreachable from anywhere in the
                    // running app — the same class of gap REQ-MEDIA-034
                    // already fixed once for the "Media & Display" button
                    // above, just missed for this second settings screen.
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: withSemanticsId(
                        UserSettingsIds.appSettings,
                        OutlinedButton.icon(
                          key: UserSettingsKeys.appSettings,
                          onPressed: () => context.push('/bc/settings/app'),
                          icon: const Icon(Icons.tune),
                          label: Text(l10n.appSettingsTitle),
                        ),
                      ),
                    ),
                    WhatsNewButton(
                      onPressed: () => context.push('/bc/whatsnew'),
                    ),
                    _sectionHeader(
                      theme,
                      l10n.appearanceLabel,
                      tooltip: l10n.userSettingsHowTheAppLooks,
                      top: 28,
                    ),
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        l10n.userSettingsThemeFollowsSettings,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        l10n.userSettingsAppearanceShared,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // The app theme's entry point lives in the Appearance
                    // section itself, where a user looking for it will look.
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: () => context.push('/bc/settings/theme'),
                        icon: const Icon(Icons.palette),
                        label: Text(l10n.themeTitle),
                      ),
                    ),
                    _sectionHeader(
                      theme,
                      l10n.userSettingsPreferences,
                      tooltip: l10n.userSettingsPreferencesTooltip,
                      top: 28,
                    ),
                    LayoutBuilder(
                      builder: (context, box) {
                        final languagePicker = DropdownButton<String>(
                          isExpanded: true,
                          value: AppState().locale.isEmpty
                              ? 'system'
                              : AppState().locale,
                          // REQ-L10N-001: offer every locale BareChat ships a
                          // translation for, not just System/English/Russian —
                          // labeled with each language's own native name so a
                          // user can find it without already reading English.
                          // REQ-L10N-005: every locale translates 100% of the
                          // template's keys, but that was produced by
                          // translation agents, not reviewed by a speaker —
                          // LocaleReviewBadge marks the ones nobody has read
                          // yet so the picker doesn't show them identically
                          // to a genuinely reviewed one.
                          items: [
                            DropdownMenuItem(
                              value: 'system',
                              child: Text(l10n.systemTheme),
                            ),
                            for (final l in L10n.supportedLocales)
                              DropdownMenuItem(
                                value: l.toString(),
                                // Scaled down rather than overflowing: the
                                // name and its badge do not fit 140 dp for
                                // every language and font.
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(localeNativeName(l)),
                                      LocaleReviewBadge(locale: l),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null)
                              storeChoice(
                                context,
                                () => AppState().setLocale(
                                  v == 'system' ? '' : v,
                                ),
                              );
                          },
                        );
                        // Beside the title the picker may only take what the
                        // tile can spare: at 266 dp the title was squeezed to a
                        // single letter per line. On a narrow tile the picker
                        // moves under the title and uses the full width instead.
                        final narrow = box.maxWidth < _kLanguageNarrowWidth;
                        return ListTile(
                          // Same left edge as the section headers and
                          // buttons; the default 16 px inset put this row
                          // 16 px right of everything around it.
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.language),
                          title: Text(l10n.userSettingsLanguage),
                          subtitle: narrow ? languagePicker : null,
                          // ListTile throws in layout (blanking the whole screen
                          // in release) when the trailing widget takes the full
                          // tile width, and the unbounded dropdown does on
                          // narrow or large-text screens. Bound it and let it
                          // ellipsize.
                          trailing: narrow
                              ? null
                              : ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 140,
                                  ),
                                  child: languagePicker,
                                ),
                        );
                      },
                    ),
                    _sectionHeader(
                      theme,
                      l10n.security,
                      tooltip: l10n.userSettingsPasswordAndAppLockTooltip,
                      top: 28,
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.password),
                      title: Text(l10n.changePassword),
                      subtitle: Text(l10n.userSettingsChangeYourMatrixPassword),
                      onTap: _showChangePasswordDialog,
                    ),
                    if (PlatformInfos.supportsAppLock) ...[
                      SwitchListTile(
                        secondary: const Icon(Icons.lock_outline),
                        title: Text(l10n.appLock),
                        subtitle: Text(l10n.userSettingsRequirePinSubtitle),
                        value: AppState().appLockEnabled,
                        onChanged: _toggleAppLock,
                      ),
                      if (AppState().appLockEnabled) ...[
                        if (_biometricAvailable)
                          SwitchListTile(
                            secondary: const Icon(Icons.fingerprint),
                            title: Text(l10n.appLockUnlockWithBiometrics),
                            subtitle: Text(
                              l10n.userSettingsUseFingerprintSubtitle,
                            ),
                            value: AppState().appLockBiometricEnabled,
                            onChanged: (v) => storeChoice(
                              context,
                              () => AppState().setAppLockBiometricEnabled(v),
                            ),
                          ),
                        ListTile(
                          leading: const Icon(Icons.pin_outlined),
                          title: Text(l10n.userSettingsChangePin),
                          onTap: _changePin,
                        ),
                      ],
                    ],
                    _sectionHeader(
                      theme,
                      l10n.account,
                      tooltip: l10n.userSettingsYourAccountsTooltip,
                      top: 28,
                    ),
                    // REQ-THEME-019-adjacent: no Tooltip here on purpose — a
                    // 'Add another account' tooltip on an already-visible
                    // "Add Account" label restated the label in different
                    // words rather than adding information, producing two
                    // near-identical accessible names for the same control
                    // (device accessibility-tree pass on the Android test device).
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        // FC #169: second account. Pushed, so Back returns here.
                        onPressed: () => context.push(addAccountRoute),
                        icon: const Icon(Icons.person_add),
                        label: Text(l10n.addAccount),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: Text(
                        l10n.userSettingsManageAccountsSessions,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    if (AccountManager().accounts.length > 1) ...[
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Tooltip(
                          message: l10n.userSettingsAddOrSwitchAccounts,
                          child: Semantics(
                            identifier: UserSettingsIds.switchAccount,
                            child: OutlinedButton.icon(
                              onPressed: _switchAccount,
                              icon: const Icon(Icons.swap_horiz),
                              label: Text(l10n.userSettingsSwitchAccount),
                            ),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        l10n.userSettingsSwitchBetweenAccounts(accountCount),
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        l10n.userSettingsSwitchingKeepsSignedIn,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // REQ-ROOM-025: export this account's session (homeserver +
                    // tokens, encrypted with a passphrase — NOT message
                    // history or E2EE keys) so it can be moved to another
                    // device/reinstall without re-entering credentials. See
                    // login.dart's "Import session file" for the other half.
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Tooltip(
                        message: l10n.userSettingsSaveEncryptedCopyTooltip,
                        child: OutlinedButton.icon(
                          onPressed: _exportSessionBusy ? null : _exportSession,
                          icon: _exportSessionBusy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.file_upload_outlined),
                          label: Text(l10n.userSettingsExportSessionTitle),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Divider(height: 1),
                    withSemanticsId(
                      UserSettingsIds.dangerZone,
                      _sectionHeader(
                        theme,
                        l10n.userSettingsDangerZone,
                        key: UserSettingsKeys.dangerZone,
                        top: 16,
                      ),
                    ),
                    // No Tooltip here on purpose — 'Sign out' just restated
                    // the visible 'Logout' label, producing a second,
                    // synonymous accessible name (see the Add Account fix
                    // above for the same pattern).
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: OutlinedButton.icon(
                        onPressed: _logout,
                        icon: const Icon(Icons.logout),
                        label: Text(l10n.logout),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        l10n.userSettingsPasswordStaysWithHomeserver,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        l10n.userSettingsSigningOutExplanation,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    // REQ-AUTH-006: server-side account deletion, distinct
                    // from the client-only Logout above.
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Tooltip(
                        message: l10n.userSettingsPermanentlyDeleteTooltip,
                        child: OutlinedButton.icon(
                          onPressed: _showDeleteAccountDialog,
                          icon: const Icon(Icons.delete_forever),
                          label: Text(l10n.deleteAccount),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: theme.colorScheme.error,
                            side: BorderSide(color: theme.colorScheme.error),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: EdgeInsets.zero,
                      child: Text(
                        l10n.userSettingsDeletingAccountPermanent,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
    );
  }
}

/// REQ-MISC-016 (MSC4133): add/edit dialog for a single custom profile
/// field. A real StatefulWidget rather than an inline `AlertDialog` builder
/// so its `TextEditingController`s are tied to *its own* widget lifecycle
/// (created in [initState], disposed in [dispose]) instead of the caller
/// manually disposing them right after `showDialog` returns — the dialog's
/// pop transition keeps rebuilding this content for a few more frames after
/// Navigator.pop, and a controller disposed that early would be used after
/// dispose during that animation.
/// The heading that opens a section: where one card ends and the next begins.
class _SectionStart extends StatelessWidget {
  const _SectionStart({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

class _CustomFieldDialog extends StatefulWidget {
  final String? existingKey;
  final String? existingValue;
  const _CustomFieldDialog({this.existingKey, this.existingValue});

  @override
  State<_CustomFieldDialog> createState() => _CustomFieldDialogState();
}

class _CustomFieldDialogState extends State<_CustomFieldDialog> {
  late final _keyCtrl = TextEditingController(text: widget.existingKey ?? '');
  late final _valueCtrl = TextEditingController(
    text: widget.existingValue ?? '',
  );

  @override
  void dispose() {
    _keyCtrl.dispose();
    _valueCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final isNew = widget.existingKey == null;
    return AlertDialog(
      title: Text(
        isNew
            ? l10n.userSettingsAddCustomField
            : l10n.userSettingsEditCustomField,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _keyCtrl,
            enabled: isNew,
            autofocus: isNew,
            decoration: InputDecoration(
              labelText: l10n.userSettingsFieldName,
              hintText: l10n.userSettingsFieldNameHint,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _valueCtrl,
            autofocus: !isNew,
            decoration: InputDecoration(labelText: l10n.userSettingsValue),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, (
            key: _keyCtrl.text.trim(),
            value: _valueCtrl.text.trim(),
          )),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

/// Owns the TextEditingControllers of a dialog and disposes them with the
/// dialog's own element, after its exit animation, not when showDialog returns.
class _DialogControllers extends StatefulWidget {
  const _DialogControllers({required this.count, required this.builder});

  final int count;
  final Widget Function(List<TextEditingController> ctrls) builder;

  @override
  State<_DialogControllers> createState() => _DialogControllersState();
}

class _DialogControllersState extends State<_DialogControllers> {
  late final List<TextEditingController> _ctrls = List.generate(
    widget.count,
    (_) => TextEditingController(),
  );

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_ctrls);
}
