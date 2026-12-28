# Local fork: flutter_secure_storage_windows 4.1.0 + a file that loses nothing

## Why this fork exists

On Windows the plugin keeps every secret of the application in one encrypted
file, `flutter_secure_storage.dat`. A write reads the file, changes one value and
writes everything back, and nothing kept two calls apart: of two writes at once
the later one put back a file without the value of the other. BareChat makes two
store keys within moments of the first sign-in, so the key of the account store
could be gone at the next start: "The store at ... is encrypted but its key is
missing from secure storage". The sign-in and the encryption keys of that device
were lost with it.

Two more ways to lose everything were in the same file:

- it was written in place, so a stop in the middle left a broken file;
- a file that could not be decrypted was deleted, and one that could not be read
  for a moment (a virus scanner holds it) was taken for an empty one and
  overwritten by the next write.

## The patch

`lib/src/flutter_secure_storage_windows_ffi.dart` only:

- the calls of the plugin run one after another (`_inTurn`);
- the file is written beside the old one and renamed over it;
- a file held by another program is tried for a second, then the call fails; only
  a file that is not there is empty;
- a file that cannot be decrypted is renamed to `*.unreadable`, not deleted. Its
  values come back as soon as it can be decrypted again; what was written since
  then stays;
- the place of the file and DPAPI are arguments of `DpapiJsonFileMapStorage`, so
  the file handling is tested on every platform
  (`test/barechat/windows_secret_file_test.dart`).

The name and the format of the file are unchanged: an earlier version reads what
this one wrote. `example/` and `test/` of the package are left out.

## When to remove it

When a release of the package takes turns on the file and replaces it whole. Run
the test above against that release first.
