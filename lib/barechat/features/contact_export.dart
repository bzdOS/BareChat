// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CONTACT_EXPORT
/// purpose: Export a Matrix user's basic profile as a vCard (.vcf) file and
/// hand it to the OS's own address-book app (REQ-PLAT-014 / FC #715 "allow
/// save Contacts into Addressbook").
/// intent: BareChat has no native Contacts integration on any platform (no
/// contacts_service/flutter_contacts dependency), and Matrix itself has no
/// server-side "contacts" concept beyond rooms/DMs — a Matrix contact only
/// exists as a display name + user ID. A .vcf file is the one contact
/// interchange format every desktop OS already understands out of the box:
/// double-clicking one (or opening it via [launchUrl] here) offers to
/// import it into GNOME Contacts on Linux or Contacts.app on macOS/Windows,
/// with no native contacts API of our own required.
/// END_CONTACT_EXPORT
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// Builds a vCard 3.0 (RFC 2426) document for a Matrix user — pure/no I/O,
/// so it's directly unit-testable independent of the file-write + OS
/// hand-off [exportUserToContacts] does with it. FN is the only required
/// display field; NOTE guarantees the Matrix ID is visible in any contacts
/// app regardless of whether it understands IMPP; IMPP additionally lets
/// apps that DO recognize the `matrix:` scheme treat it as a real
/// instant-messaging identity rather than plain text.
String buildVCard({required String userId, String? displayName}) {
  final name = (displayName != null && displayName.trim().isNotEmpty)
      ? displayName.trim()
      : userId;
  return 'BEGIN:VCARD\r\n'
      'VERSION:3.0\r\n'
      'FN:${_escape(name)}\r\n'
      'NOTE:Matrix ID: ${_escape(userId)}\r\n'
      'IMPP:matrix:${_escape(userId)}\r\n'
      'END:VCARD\r\n';
}

/// A filesystem-safe file name (no extension) for [displayName]/[userId] —
/// pure/no I/O, exposed for the same testability reason as [buildVCard].
String contactFileBaseName({required String userId, String? displayName}) {
  final name = (displayName != null && displayName.trim().isNotEmpty)
      ? displayName.trim()
      : userId;
  final safeName = name.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_').trim();
  return safeName.isEmpty ? 'contact' : safeName;
}

/// Writes a vCard for [userId]/[displayName] to a temp file and opens it
/// with the OS's default .vcf handler. Returns true if the file was
/// written and the OS accepted opening it (not a guarantee the user
/// actually completed an import — that's inherently outside this app's
/// control once it hands off to the OS).
Future<bool> exportUserToContacts({
  required String userId,
  String? displayName,
}) async {
  try {
    final vcard = buildVCard(userId: userId, displayName: displayName);
    final dir = await getTemporaryDirectory();
    final fileName =
        '${contactFileBaseName(userId: userId, displayName: displayName)}.vcf';
    final file = File('${dir.path}/$fileName');
    await file.writeAsString(vcard, flush: true);
    return await launchUrl(Uri.file(file.path));
  } catch (_) {
    return false;
  }
}

/// vCard's own escaping rules (RFC 2426 §5.8.4): backslash, comma,
/// semicolon and newlines are structurally significant and must be escaped
/// in a text value — a display name or Matrix ID containing any of these
/// would otherwise corrupt the vCard's field structure.
String _escape(String s) => s
    .replaceAll('\\', '\\\\')
    .replaceAll(',', '\\,')
    .replaceAll(';', '\\;')
    .replaceAll('\n', '\\n');
