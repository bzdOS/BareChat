# Installing BareChat on Apple devices

BareChat 0.6 for macOS is signed with an Apple Developer ID and notarized by
Apple. The iOS build is not signed with a paid Apple Developer account, so it
must be signed with your own Apple ID when it is installed.

## macOS

1. Download `BareChat-<version>-macos.zip` and unzip it.
2. Move `BareChat.app` to Applications and open it. macOS may say the app was
   downloaded from the Internet; press "Open".

No override is needed. A copy you build yourself with `scripts/build-macos.sh`
is only ad-hoc signed and not notarized, so macOS refuses to start it the first
time: open System Settings -> Privacy & Security, scroll to the message about
BareChat, press "Open Anyway" and confirm. This is needed only for the first
launch of such a copy.

## iOS

The IPA `BareChat-<version>-ios-unsigned.ipa` cannot be installed directly.
Sideload it with SideStore, AltStore or Sideloadly, which sign it with your own
Apple ID.

Limits of this method:

- The signature expires and the app must be re-signed (refreshed) every 7 days.
- A free Apple ID allows at most 3 sideloaded apps at a time.
- There is no push notification while the app is closed.
