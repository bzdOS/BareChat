# Installing BareChat on Apple devices (unsigned builds)

BareChat 0.6 for macOS and iOS is not signed with a paid Apple Developer
account, so the system asks for extra confirmation.

## macOS

1. Download `BareChat-<version>-macos.zip` and unzip it.
2. Move `BareChat.app` to Applications and open it. macOS will refuse to start it.
3. Open System Settings -> Privacy & Security, scroll to the message about
   BareChat and press "Open Anyway", then confirm.

This is needed only for the first launch.

## iOS

The IPA `BareChat-<version>-ios-unsigned.ipa` cannot be installed directly.
Sideload it with SideStore, AltStore or Sideloadly, which sign it with your own
Apple ID.

Limits of this method:

- The signature expires and the app must be re-signed (refreshed) every 7 days.
- A free Apple ID allows at most 3 sideloaded apps at a time.
- There is no push notification while the app is closed.
