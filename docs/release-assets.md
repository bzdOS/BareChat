# Release downloads

What a release carries and how to check it. Installation steps are in the
[README](../README.md#installation).

| File | For |
| --- | --- |
| `app-arm64-v8a-release-<version>.apk`, `app-armeabi-v7a-release-<version>.apk`, `app-x86_64-release-<version>.apk` | Android, signed with the project's release key |
| `barechat_<version>-<build>_amd64.deb` | Debian and Ubuntu |
| `barechat-<version>-<build>.el9.x86_64.rpm` | AlmaLinux 9, Rocky Linux 9 and other dnf systems with glibc 2.34+ |
| `barechat-<version>-<build>.suse.x86_64.rpm` | openSUSE |
| `barechat-<version>-<build>-x86_64.pkg.tar.zst` | Arch Linux |
| `BareChat-Setup-<version>.exe` | Windows installer, no Authenticode signature |
| `barechat-windows-x64-<version>.zip` | Windows, portable; no Authenticode signature |
| `SHA256SUMS` | SHA-256 of every file above |

A macOS app or an unsigned iOS IPA ([how to install](install-apple-unsigned.md))
is part of a release only when its page lists it.

```bash
sha256sum -c SHA256SUMS --ignore-missing
```
