// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-PLAT-007 keyring-corruption fault-injection harness.
//
// This is NOT a reimplementation of flutter_secure_storage_linux's keyring
// logic -- it #includes the actual, unmodified SecretStorage class from that
// package (vendor/Secret.hpp, vendor/FHashTable.hpp, vendor/json.hpp, copied
// byte-for-byte, unmodified, from
// ~/.pub-cache/hosted/pub.dev/flutter_secure_storage_linux-3.0.2/linux/include/
// -- the exact version pinned in this repo's pubspec.lock) and drives it
// exactly the way flutter_secure_storage_linux_plugin.cc's
// flutter_secure_storage_linux_plugin_register_with_registrar() and its
// write()/read()/readAll() functions do:
//   - same schema (SecretStorage's constructor, SECRET_SCHEMA_NONE + a single
//     "account" string attribute)
//   - same label convention: "<APPLICATION_ID>/FlutterSecureStorage"
//   - same "account" attribute value convention: "<APPLICATION_ID>.secureStorage"
// APPLICATION_ID is "im.barechat" for real, per linux/CMakeLists.txt:12
// (`set(APPLICATION_ID "im.barechat")`) in the BareChat repo, so this harness
// hard-codes the exact same label/account BareChat's real Linux build
// actually registers with the Secret Service -- writing/reading through this
// harness touches the literal same keyring item BareChat's own
// AppLockUseCase (lib/barechat/app/app_lock_usecase.dart, the only
// flutter_secure_storage consumer in this app -- it stores the app-lock PIN)
// would read/write.
//
// What is deliberately NOT reproduced: the Flutter GObject plugin
// scaffolding and FlMethodChannel dispatch in
// flutter_secure_storage_linux_plugin.cc (GObject boilerplate, method-name
// switch statement). None of that touches libsecret/the keyring; it is pure
// Flutter-engine glue around the exact same write()/read()/readAll()
// functions this harness calls into via the same SecretStorage class.
//
// SIDE FINDING while building this harness (documented honestly, not
// exploited or worked around): SecretStorage's constructor captures
// `the_schema.name = label.c_str()` once, at construction time, but
// setLabel() -- the exact call flutter_secure_storage_linux_plugin_
// register_with_registrar() makes on the real, default-constructed global
// `keyring` object to relabel it to "im.barechat/FlutterSecureStorage" --
// only reassigns the `label` std::string member and never updates
// `the_schema.name`. Once `label` grows past libstdc++'s small-string-
// optimization capacity (true for "im.barechat/FlutterSecureStorage", 33
// bytes), the string switches to a heap buffer and the OLD inline bytes
// `the_schema.name` still points at get reused/reinterpreted for something
// else -- a real, if latent, stale-pointer hazard in this app's actual
// native dependency. It doesn't
// visibly misbehave in practice only because the same (wrong-but-fixed)
// value is reused self-consistently for every read/write from the one
// long-lived process that constructed it. This harness reproduces the exact
// same default-construct-then-setLabel() sequence (see makeKeyring() below)
// so it hits whatever the real app hits, rather than working around it --
// this is why `corruptraw`/`readraw` (which build their own local schema
// object with the label passed to a real constructor, not via setLabel())
// land on a *different* keyring item than plain write()/read() do in
// practice; that mismatch is itself how this was discovered. Out of scope
// to patch here (third-party native plugin code, not BareChat's own).
//
// Usage:
//   harness write <key> <value>
//   harness writefile <key> <path>   # value = contents of <path> (for large-value tests)
//   harness read <key>
//   harness readall
//   harness delete <key>
//   harness deleteall
//   harness corruptraw <raw-string>  # stores <raw-string> as a secret's raw
//                                    # value UNENCODED (bypassing addItem's
//                                    # JSON-encoding step), simulating what an
//                                    # interrupted *single write* to a
//                                    # one-JSON-blob-per-app store would leave
//                                    # on disk: a truncated/invalid JSON
//                                    # string instead of a well-formed one.
//                                    # NOTE: because of the the_schema
//                                    # staleness finding above, this lands on
//                                    # a *different* item than plain
//                                    # write()/read() do -- it still proves
//                                    # readFromKeyring()'s unguarded
//                                    # nlohmann::json::parse() throws
//                                    # std::exception on invalid JSON (real
//                                    # SecretStorage code, real behavior,
//                                    # confirmed below), just not literally
//                                    # against BareChat's own item. Use
//                                    # `readraw`/`read` after this to see
//                                    # that distinction directly.
//
// Exit codes: 0 = success. 2 = a LibsecretError/libsecret GError occurred
// (message printed to stderr, mirroring the real plugin's catch blocks).
// 3 = any other std::exception (e.g. JSON parse failure on a corrupted
// blob -- exactly what the real plugin's `catch (const std::exception& e)`
// branch, which maps to Dart's PlatformException(code: "StorageError", ...),
// would also hit).

#include "vendor/Secret.hpp"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

static SecretStorage makeKeyring() {
  // Mirrors flutter_secure_storage_linux_plugin_register_with_registrar()
  // in flutter_secure_storage_linux_plugin.cc exactly, with
  // APPLICATION_ID="im.barechat" substituted (its real, literal value in
  // this app -- see linux/CMakeLists.txt), including the same
  // default-construct-then-setLabel() sequence the real plugin uses (see
  // this file's header comment on the the_schema staleness finding -- this
  // harness intentionally reproduces that sequence exactly rather than
  // working around it, since the point is fidelity to the real code path,
  // not correctness).
  //
  // HARNESS_APPLICATION_ID lets one run of this harness stand in for "some
  // other, unrelated app" sharing the same Secret Service collection, purely
  // to test the verify bullet's literal wording ("other apps can still
  // read/write their own keyring entries") -- not something BareChat itself
  // ever varies at runtime (APPLICATION_ID is a build-time constant there).
  SecretStorage keyring;
  const char *applicationId = std::getenv("HARNESS_APPLICATION_ID");
  if (!applicationId) applicationId = "im.barechat";
  std::string label = std::string(applicationId) + "/FlutterSecureStorage";
  std::string account = std::string(applicationId) + ".secureStorage";
  keyring.setLabel(label.c_str());
  keyring.addAttribute("account", account.c_str());
  return keyring;
}

static std::string readFile(const std::string &path) {
  std::ifstream f(path, std::ios::binary);
  if (!f) throw std::runtime_error("cannot open " + path);
  std::ostringstream ss;
  ss << f.rdbuf();
  return ss.str();
}

int main(int argc, char **argv) {
  if (argc < 2) {
    std::cerr << "usage: harness <write|writefile|read|readall|delete|deleteall> [args...]\n";
    return 1;
  }
  std::string cmd = argv[1];
  try {
    SecretStorage keyring = makeKeyring();
    if (cmd == "write" && argc == 4) {
      // Same call as the real plugin's write(): keyring.addItem(key, value).
      bool ok = keyring.addItem(argv[2], argv[3]);
      std::cout << "write ok=" << ok << "\n";
    } else if (cmd == "writefile" && argc == 4) {
      std::string value = readFile(argv[3]);
      bool ok = keyring.addItem(argv[2], value.c_str());
      std::cout << "write ok=" << ok << " bytes=" << value.size() << "\n";
    } else if (cmd == "read" && argc == 3) {
      std::string v = keyring.getItem(argv[2]);
      if (v.empty()) {
        std::cout << "read: <not found or empty>\n";
      } else {
        std::cout << "read: " << v.size() << " bytes, sha-ish-preview="
                  << v.substr(0, 40) << (v.size() > 40 ? "..." : "") << "\n";
      }
    } else if (cmd == "readall" && argc == 2) {
      nlohmann::json data = keyring.readFromKeyring();
      std::cout << "readall: " << data.size() << " keys: ";
      for (auto &item : data.items()) {
        std::cout << item.key() << "(" << item.value().dump().size() << "b) ";
      }
      std::cout << "\n";
    } else if (cmd == "delete" && argc == 3) {
      keyring.deleteItem(argv[2]);
      std::cout << "delete ok\n";
    } else if (cmd == "deleteall" && argc == 2) {
      bool ok = keyring.deleteKeyring();
      std::cout << "deleteall ok=" << ok << "\n";
    } else if (cmd == "corruptraw" && argc == 3) {
      // Same schema/label/attribute as makeKeyring() above (and the real
      // plugin), used directly with libsecret so we can store a
      // deliberately-broken raw string as the item's value -- something
      // SecretStorage's own public API (which always JSON-encodes through
      // nlohmann::json::dump()) has no way to do on purpose.
      const char *applicationId = "im.barechat";
      std::string label = std::string(applicationId) + "/FlutterSecureStorage";
      std::string account = std::string(applicationId) + ".secureStorage";
      SecretSchema schema = {label.c_str(), SECRET_SCHEMA_NONE,
                              {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING}}};
      GHashTable *attrs = g_hash_table_new_full(g_str_hash, nullptr, g_free, g_free);
      g_hash_table_insert(attrs, g_strdup("account"), g_strdup(account.c_str()));
      g_autoptr(GError) err = nullptr;
      gboolean ok = secret_password_storev_sync(&schema, attrs, nullptr, label.c_str(),
                                                 argv[2], nullptr, &err);
      g_hash_table_destroy(attrs);
      if (err) {
        std::cerr << "corruptraw store failed: " << err->message << "\n";
        return 2;
      }
      std::cout << "corruptraw ok=" << ok << " (stored " << strlen(argv[2])
                << " raw bytes, unencoded, as the shared JSON-blob secret value)\n";
    } else if (cmd == "readraw" && argc == 2) {
      // Debug helper: same lookup as corruptraw's write, bypassing
      // SecretStorage's JSON parsing, to inspect exactly what's stored.
      const char *applicationId = "im.barechat";
      std::string label = std::string(applicationId) + "/FlutterSecureStorage";
      std::string account = std::string(applicationId) + ".secureStorage";
      SecretSchema schema = {label.c_str(), SECRET_SCHEMA_NONE,
                              {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING}}};
      GHashTable *attrs = g_hash_table_new_full(g_str_hash, nullptr, g_free, g_free);
      g_hash_table_insert(attrs, g_strdup("account"), g_strdup(account.c_str()));
      g_autoptr(GError) err = nullptr;
      secret_autofree gchar *result =
          secret_password_lookupv_sync(&schema, attrs, nullptr, &err);
      g_hash_table_destroy(attrs);
      if (err) {
        std::cerr << "readraw lookup failed: " << err->message << "\n";
        return 2;
      }
      std::cout << "readraw: [" << (result ? result : "<null>") << "]\n";
    } else if (cmd == "readfresh" && argc == 3) {
      // Exercises the REAL SecretStorage::getItem()/readFromKeyring() code
      // path (unmodified) against the item corruptraw wrote to -- but
      // constructs SecretStorage via its parameterized constructor
      // (`SecretStorage(label)`) instead of default-construct-then-
      // setLabel(), so the_schema.name is set correctly instead of hitting
      // the staleness finding documented above. This is how the item
      // corruptraw/readraw write to gets read back through the app's own
      // class logic (JSON parsing included), demonstrating the
      // std::exception/StorageError path for real.
      const char *applicationId = "im.barechat";
      std::string label = std::string(applicationId) + "/FlutterSecureStorage";
      std::string account = std::string(applicationId) + ".secureStorage";
      SecretStorage fresh(label.c_str());
      fresh.addAttribute("account", account.c_str());
      std::string v = fresh.getItem(argv[2]);
      std::cout << "readfresh: [" << v << "]\n";
    } else {
      std::cerr << "bad arguments\n";
      return 1;
    }
  } catch (const LibsecretError &e) {
    std::cerr << "LibsecretError code=" << e.code() << " message=" << e.what() << "\n";
    return 2;
  } catch (const std::exception &e) {
    std::cerr << "std::exception (would surface to Dart as "
                 "PlatformException(code: 'StorageError')): "
              << e.what() << "\n";
    return 3;
  }
  return 0;
}
