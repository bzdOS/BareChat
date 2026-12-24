# Installing BareChat on Apple devices

Whether a release carries a macOS app or an iOS package is said by its page on
GitHub. The iOS package is not signed with a paid Apple Developer account, so it
must be signed with your own Apple ID when it is installed.

## macOS

1. Download the macOS zip of the release and unzip it.
2. Move `BareChat.app` to Applications and open it. macOS may say the app was
   downloaded from the Internet; press "Open".

An app signed and notarized by Apple needs no override. A copy you build yourself with `scripts/build-macos.sh`
is only ad-hoc signed and not notarized, so macOS refuses to start it the first
time: open System Settings -> Privacy & Security, scroll to the message about
BareChat, press "Open Anyway" and confirm. This is needed only for the first
launch of such a copy.

## iOS

The IPA cannot be installed directly.
Sideload it with SideStore, AltStore or Sideloadly, which sign it with your own
Apple ID.

Limits of this method:

- The signature expires and the app must be re-signed (refreshed) every 7 days.
- A free Apple ID allows at most 3 sideloaded apps at a time.
- There is no push notification while the app is closed.
