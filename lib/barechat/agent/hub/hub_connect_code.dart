/// START_AI_HEADER
/// MODULE: lib/barechat/agent/hub/hub_connect_code.dart
/// purpose: the connection code of a hub repository, as a person pastes it:
///   the JSON the key was issued with, `{"url","host_key","node","key"}`.
/// intent: messengers and terminals wrap it, so whitespace that came from the
///   wrapping is taken out, and a code that is still broken is refused before
///   anything is connected. A local repository needs neither key.
/// inputs: the pasted text.
/// outputs: the code as the core reads it, or null.
/// deps: dart:convert.
/// END_AI_HEADER
library;

import 'dart:convert';

final RegExp _breaks = RegExp(r'[\x00-\x1F\u2028\u2029]+[ \t]*');
final RegExp _space = RegExp(r'[\s\u200B]+');
final RegExp _node = RegExp(r'^bc-[a-z0-9]{8}$');
final RegExp _hostKey = RegExp(
  r'^ssh-ed25519(AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43})',
);
final RegExp _deviceKey = RegExp(
  r'^-----BEGINOPENSSHPRIVATEKEY-----([A-Za-z0-9+/]+={0,2})'
  r'-----ENDOPENSSHPRIVATEKEY-----$',
);

// START_HUB_CONNECT_CODE
/// purpose: the pasted text as a connection code, or null when it is none.
/// intent: nothing of the text goes into an error or a log, it holds a key.
String? readConnectCode(String pasted) {
  // a raw line break is never part of JSON, nor is a space after a backslash
  final text = pasted
      .replaceAll(_breaks, '')
      .replaceAll(RegExp(r'\\\s+'), r'\')
      .trim();
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    return null;
  }
  if (json is! Map) return null;
  final fields = <String, String>{
    for (final MapEntry(:key, :value) in json.entries)
      if (value is String) '$key'.replaceAll(_space, ''): value,
  };
  String compact(String name) => (fields[name] ?? '').replaceAll(_space, '');
  final url = compact('url');
  final node = compact('node');
  if (!_node.hasMatch(node)) return null;
  if (url.startsWith('/') || url.startsWith('file://')) {
    return jsonEncode({'url': url, 'node': node});
  }
  if (!url.startsWith('ssh://') || url.length == 'ssh://'.length) return null;
  final host = _hostKey.firstMatch(compact('host_key'))?.group(1);
  final body = _deviceKey.firstMatch(compact('key'))?.group(1);
  if (host == null || body == null || !_isOpenSshKey(body)) return null;
  final lines = [
    for (var i = 0; i < body.length; i += 70)
      body.substring(i, i + 70 < body.length ? i + 70 : body.length),
  ];
  return jsonEncode({
    'url': url,
    'host_key': 'ssh-ed25519 $host',
    'node': node,
    'key':
        '-----BEGIN OPENSSH PRIVATE KEY-----\n${lines.join('\n')}\n'
        '-----END OPENSSH PRIVATE KEY-----\n',
  });
}
// END_HUB_CONNECT_CODE

/// purpose: whether the base64 body is whole and starts as an OpenSSH key does.
bool _isOpenSshKey(String body) {
  try {
    final bytes = base64.decode(body);
    return latin1.decode(bytes.take(15).toList()) == 'openssh-key-v1\x00';
  } on FormatException {
    return false;
  }
}
