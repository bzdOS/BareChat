// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUG_REPORT_PAGE
/// purpose: REQ-MISC-007 (FC #772: "URL too long when reporting bug"): an in-app bug
/// report composer. BareChat has no real bug-tracker API integration, so the
/// honest "submission" path is generating a pre-filled GitHub issue draft the
/// user reviews and sends themselves — never silently dropping what they
/// typed. The description field has no length cap (Flutter's `TextField`
/// with `maxLines: null` never truncates), and a report long enough to
/// overflow a URL — the exact complaint in FC #772 — falls back to a
/// clipboard copy instead of cutting any text off.
// END_BUG_REPORT_PAGE
import 'dart:io';

import 'package:barechat/barechat/ui/open_media.dart';
import 'package:barechat/barechat/features/open_external.dart';
import 'package:barechat/config/app_config.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCBugReportPage extends StatefulWidget {
  const BCBugReportPage({super.key});
  @override
  State<BCBugReportPage> createState() => _BCBugReportPageState();
}

class _BCBugReportPageState extends State<BCBugReportPage> {
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  String _appVersion = '';
  String _packageName = '';

  /// Conservative safe length for a URL handed to a browser/webview. Modern
  /// desktop browsers tolerate much longer URLs, but some mobile webviews,
  /// link-preview bots and older browsers (historically Internet Explorer's
  /// ~2083-char cap) do not — this keeps the generated link portable rather
  /// than chasing the largest number that happens to work today. Past that,
  /// we copy the full, untruncated report to the clipboard instead.
  static const int _maxSafeUrlLength = 1900;

  @override
  void initState() {
    super.initState();
    _loadEnvironment();
  }

  Future<void> _loadEnvironment() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() {
        _appVersion = info.buildNumber.isEmpty
            ? info.version
            : '${info.version}+${info.buildNumber}';
        _packageName = info.packageName;
      });
    } catch (_) {
      // Best-effort: a failure just leaves _appVersion/_packageName empty,
      // and every place that reads them already falls back to "unknown"
      // (see _reportBody/_platformLabel usage below) rather than showing a
      // broken/blank value — there is nothing more specific to tell the
      // user here.
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  String get _platformLabel {
    if (kIsWeb) return 'Web';
    if (Platform.isAndroid) return 'Android';
    if (Platform.isIOS) return 'iOS';
    if (Platform.isLinux) return 'Linux';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isMacOS) return 'macOS';
    return 'Unknown';
  }

  String get _reportBody {
    final desc = _descCtrl.text.trim();
    final buffer = StringBuffer()
      ..writeln(desc.isEmpty ? '(no description provided)' : desc)
      ..writeln()
      ..writeln('---')
      ..writeln('App version: ${_appVersion.isEmpty ? 'unknown' : _appVersion}')
      ..writeln('Platform: $_platformLabel');
    if (_packageName.isNotEmpty) buffer.writeln('Package: $_packageName');
    return buffer.toString();
  }

  String get _reportTitle =>
      _titleCtrl.text.trim().isEmpty ? 'Bug report' : _titleCtrl.text.trim();

  Uri get _issueUri => AppConfig.newIssueUrl.replace(
    queryParameters: {'title': _reportTitle, 'body': _reportBody},
  );

  Future<void> _copyToClipboard() async {
    await Clipboard.setData(
      ClipboardData(text: '$_reportTitle\n\n$_reportBody'),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(L10n.of(context).bugReportCopiedToClipboard)),
    );
  }

  Future<void> _browseExisting() =>
      sayIfNotOpened(context, openOutside(Uri.parse(AppConfig.supportUrl)));

  Future<void> _submit() async {
    if (_descCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).bugReportDescribeIssueFirst)),
      );
      return;
    }
    final uri = _issueUri;
    // FC #772: a pre-filled GitHub issue URL carrying a long description,
    // stack trace or embedded URL can exceed what browsers/webviews reliably
    // handle. Rather than truncating the text — which would silently drop
    // part of what the user wrote — copy the full report to the clipboard
    // and open a blank issue for them to paste into instead.
    if (uri.toString().length > _maxSafeUrlLength) {
      await Clipboard.setData(
        ClipboardData(text: '$_reportTitle\n\n$_reportBody'),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(L10n.of(context).bugReportLongCopiedFull),
          duration: const Duration(seconds: 5),
        ),
      );
      final opened = await openOutside(AppConfig.newIssueUrl);
      if (!opened && mounted) {
        // in place of the message about the long report: it is copied already
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(L10n.of(context).bugReportCouldNotOpenBrowser),
            ),
          );
      }
      return;
    }
    if (!await openOutside(uri)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).bugReportCouldNotOpenBrowser)),
      );
      await _copyToClipboard();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.bugReportPageTitle)),
        actions: [
          IconButton(
            icon: const Icon(Icons.list_alt_outlined),
            tooltip: l10n.bugReportBrowseExisting,
            onPressed: _browseExisting,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            l10n.bugReportIntro,
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _titleCtrl,
            decoration: InputDecoration(
              labelText: l10n.bugReportTitleFieldLabel,
              hintText: l10n.bugReportTitleFieldHint,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _descCtrl,
            minLines: 8,
            maxLines: null,
            keyboardType: TextInputType.multiline,
            decoration: InputDecoration(
              labelText: l10n.bugReportDescriptionFieldLabel,
              alignLabelWithHint: true,
              hintText: l10n.bugReportDescriptionFieldHint,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.bugReportVersionAndPlatform(
              _appVersion.isEmpty ? '…' : _appVersion,
              _platformLabel,
            ),
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _copyToClipboard,
                  icon: const BCIcon(BCIcons.copy),
                  label: Text(l10n.bugReportCopyReportButton),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _submit,
                  icon: const BCIcon(BCIcons.external),
                  label: Text(l10n.bugReportOpenGithubIssueButton),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            l10n.bugReportFooterNote,
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
