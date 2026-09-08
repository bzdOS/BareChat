#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""BareChat auth-test-infra: drive real OIDC round trips end to end.

This simulates exactly what happens when a user taps "Sign in with SSO" in
BareChat (lib/barechat/ui/login.dart's _ssoLogin): the app calls
BareChatBackend().getSsoUrl(hs, 'im.barechat://login-callback') to get the
`/_matrix/client/v3/login/sso/redirect?redirectUrl=...` URL and opens it in
the system browser. From there, everything until the browser redirects back
to `im.barechat://login-callback?loginToken=...` is normal browser/IdP UI
that this app's own code never touches. The same underlying dance also
happens a second way: when the app needs to re-prove control of an
SSO-only account for a UIA-gated action (REQ-AUTH-006's account deletion,
via login.dart's _deleteAccountWithSsoFallback), it opens
`/_matrix/client/v3/auth/m.login.sso/fallback/web?session=...` instead,
which — as this script discovered empirically — makes Synapse run this
exact same Dex login flow again, tied to the UIA session instead of a
fresh Matrix login.

There is no headless browser available in this environment to drive that
UI interactively, so this script plays the browser's part with plain HTTP
requests against the real, live Dex IdP and real, live Synapse instance
this task stood up (see docker-compose.yml) — following real redirects,
submitting the real login form Dex serves, and reading the real Set-Cookie/
Location headers Synapse and Dex actually send. Nothing here is mocked or
faked; every request in this script hits a real running server over the
network. The only thing "scripted" is the part a human would otherwise do
by looking at a screen and clicking/typing.

Two modes:

  python3 drive_oidc_login.py [--hs http://localhost:8010]
      [--username testuser --password password]
      [--redirect im.barechat://login-callback]
    Drives a fresh login. Prints "LOGIN_TOKEN=<token>" on success — feed
    that into tool/e2e_authtest_check.dart's E2E_OIDC_LOGIN_TOKEN
    immediately afterward (login tokens are single-use/short-lived).

  python3 drive_oidc_login.py --uia-session <session-id>
      [--hs http://localhost:8010] [--username testuser --password password]
    Drives the UIA re-authentication fallback for an already-started
    barechat_deactivate_account_uia_info() session whose next stage is
    m.login.sso. Exits 0 once Synapse confirms the stage is complete (so a
    follow-up barechat_deactivate_account_with_auth({"session": ...}) call
    will now succeed), non-zero otherwise.
"""

import argparse
import html
import re
import sys
import urllib.parse

import requests


def fail(msg: str) -> None:
    print(f"FAILED: {msg}", file=sys.stderr)
    sys.exit(1)


def to_local(url: str) -> str:
    # Dex's issuer/endpoints are all under the "dex" hostname (matching
    # Synapse's oidc_providers.issuer so the id_token's `iss` claim and the
    # discovery document line up). Rewriting to "localhost" here is simpler
    # and more portable than monkeypatching DNS resolution, and gives the
    # same effect as a browser with an /etc/hosts entry pointing "dex" at
    # this docker-compose stack's published port.
    return url.replace("http://dex:5556", "http://localhost:5556", 1)


def host_header_for(url: str) -> dict:
    parsed = urllib.parse.urlsplit(url)
    return {"Host": parsed.netloc} if parsed.hostname == "dex" else {}


def drive_dex_login(session: requests.Session, auth_url: str, username: str, password: str) -> str:
    """Runs the Dex-side half of an OIDC round trip starting from a real
    `.../dex/auth?...` authorization URL (as sent by Synapse, either for a
    fresh login or a UIA re-auth), and returns the URL Dex/Synapse finally
    redirects back to (Synapse's own `_synapse/client/oidc/callback?...`).
    Every request here is real; nothing is mocked."""
    print(f"[a] GET {auth_url}", file=sys.stderr)
    resp = session.get(to_local(auth_url), allow_redirects=True, headers=host_header_for(auth_url))
    if resp.status_code != 200:
        fail(f"expected 200 from Dex auth page, got {resp.status_code}: {resp.text[:1000]}")
    login_page_url = resp.url
    print(f"    -> landed on {login_page_url}", file=sys.stderr)

    # Dex's static "local" connector login form: a plain HTML form with
    # "login"/"password" fields, posting back to the same path.
    action_match = re.search(r'<form[^>]+action="([^"]+)"', resp.text)
    if not action_match:
        fail(f"could not find login form action in Dex page:\n{resp.text[:2000]}")
    form_action = html.unescape(action_match.group(1))
    post_url = urllib.parse.urljoin(login_page_url, form_action)
    print(f"[b] Dex login form action: {post_url}", file=sys.stderr)

    print(f"[c] POST {post_url} (login={username})", file=sys.stderr)
    resp = session.post(
        to_local(post_url),
        data={"login": username, "password": password},
        allow_redirects=False,
        headers=host_header_for(post_url),
    )
    if resp.status_code not in (302, 303):
        fail(f"expected redirect after Dex login POST, got {resp.status_code}: {resp.text[:1500]}")
    location = resp.headers["Location"]
    print(f"    -> {resp.status_code} Location: {location}", file=sys.stderr)

    # Follow any further Dex-side redirects (approval screen is skipped
    # per dex-config.yaml's skipApprovalScreen, but Dex may still have one
    # more internal hop) until we reach Synapse's own callback.
    hops = 0
    while "_synapse/client/oidc/callback" not in location and hops < 5:
        hops += 1
        next_url = urllib.parse.urljoin(post_url, location)
        print(f"[d.{hops}] GET {next_url}", file=sys.stderr)
        resp = session.get(to_local(next_url), allow_redirects=False, headers=host_header_for(next_url))
        if resp.status_code not in (302, 303):
            fail(f"expected another redirect from Dex, got {resp.status_code}: {resp.text[:1500]}")
        location = resp.headers["Location"]
        print(f"    -> {resp.status_code} Location: {location}", file=sys.stderr)

    if "_synapse/client/oidc/callback" not in location:
        fail(f"never reached Synapse's OIDC callback after {hops} hops; last Location: {location}")
    return urllib.parse.urljoin(post_url, location)


def run_fresh_login(hs: str, redirect_url: str, username: str, password: str) -> None:
    session = requests.Session()

    # Step 1: the app's own getSsoUrl() output — GET it, exactly as
    # url_launcher would hand off to the system browser.
    start_url = (
        f"{hs}/_matrix/client/v3/login/sso/redirect"
        f"?redirectUrl={urllib.parse.quote(redirect_url, safe='')}"
    )
    print(f"[1] GET {start_url}", file=sys.stderr)
    resp = session.get(start_url, allow_redirects=False)
    if resp.status_code != 302:
        fail(f"expected 302 from Synapse SSO redirect, got {resp.status_code}: {resp.text[:500]}")
    auth_url = resp.headers["Location"]
    print(f"    -> 302 Location: {auth_url}", file=sys.stderr)

    # Synapse sets its own session-tracking cookie (`oidc_session`) here,
    # marked `Secure`, which is exactly correct behaviour for a real
    # deployment (always fronted by TLS) but means Python's standard
    # cookiejar — which honours the Secure flag — refuses to send it back
    # over this test stack's plain-http listener. Rather than weaken
    # Synapse's own config to work around that, carry the cookie manually
    # (this is exactly what a browser talking to a *real*, TLS-fronted
    # Synapse would do automatically; the manual step here is purely an
    # artifact of this disposable test stack using http, not https).
    synapse_cookie_header = _extract_synapse_cookie(resp)

    callback_url = drive_dex_login(session, auth_url, username, password)

    # GET Synapse's callback for real. This is the point where Synapse's
    # backend does its own server-to-server token exchange with Dex's
    # token_endpoint (over the docker network, not through this script),
    # validates the id_token, maps the user via user_mapping_provider, and
    # — since this is a brand new sub claim — auto-provisions the Matrix
    # account, then redirects to our original `im.barechat://` redirect
    # with a one-time loginToken.
    print(f"[6] GET {callback_url}", file=sys.stderr)
    resp = session.get(callback_url, allow_redirects=False, headers={"Cookie": synapse_cookie_header})
    if resp.status_code in (302, 303):
        final_location = resp.headers["Location"]
        print(f"    -> {resp.status_code} Location: {final_location}", file=sys.stderr)
    elif resp.status_code == 200 and "Continue to your account" in resp.text:
        # Our target scheme (im.barechat://login-callback) isn't in this
        # test server's sso.client_whitelist, so Synapse inserts one extra
        # "Continue" confirmation page (exactly what a real user would see
        # and tap in their browser) instead of redirecting immediately. The
        # page's own "Continue" link already contains the real loginToken.
        link_match = re.search(r'<a href="([^"]+)" class="primary-button">Continue</a>', resp.text)
        if not link_match:
            fail(f"found 'Continue to your account' page but no Continue link:\n{resp.text[:3000]}")
        final_location = html.unescape(link_match.group(1))
        print(f"    -> 200 confirmation page; Continue link: {final_location}", file=sys.stderr)
    else:
        fail(f"expected Synapse callback to redirect to the app (or show a confirm page), got {resp.status_code}: {resp.text[:2000]}")

    if not final_location.startswith(redirect_url.split("://")[0] + "://"):
        fail(f"final redirect did not target the app's own scheme: {final_location}")

    parsed = urllib.parse.urlsplit(final_location)
    qs = urllib.parse.parse_qs(parsed.query)
    token = qs.get("loginToken", [None])[0]
    if not token:
        fail(f"no loginToken in final redirect: {final_location}")

    print(f"LOGIN_TOKEN={token}")


def _extract_synapse_cookie(resp: requests.Response) -> str:
    raw_cookies = resp.raw.headers.getlist("Set-Cookie")
    cookie_header = "; ".join(c.split(";", 1)[0] for c in raw_cookies if c.startswith("oidc_session"))
    if not cookie_header:
        fail(f"Synapse did not set an oidc_session cookie; raw Set-Cookie headers: {raw_cookies}")
    print(f"    -> carrying cookie manually: {cookie_header[:60]}...", file=sys.stderr)
    return cookie_header


def run_uia_fallback(hs: str, uia_session: str, username: str, password: str) -> None:
    """REQ-AUTH-006: re-proves control of an SSO-only account for a
    UIA-gated action (here, account deactivation) via the generic Fallback
    mechanism's m.login.sso stage — login.dart's own
    _deleteAccountWithSsoFallback opens exactly this URL."""
    session = requests.Session()
    start_url = f"{hs}/_matrix/client/v3/auth/m.login.sso/fallback/web?session={uia_session}"
    print(f"[1] GET {start_url}", file=sys.stderr)
    resp = session.get(start_url, allow_redirects=False)
    if resp.status_code != 200 or "Confirm it's you" not in resp.text:
        fail(f"expected the 'Confirm it's you' fallback page, got {resp.status_code}: {resp.text[:1000]}")
    synapse_cookie_header = _extract_synapse_cookie(resp)

    link_match = re.search(r'<a href="([^"]+)" class="primary-button">', resp.text)
    if not link_match:
        fail(f"no Dex continue link found on fallback page:\n{resp.text[:2000]}")
    auth_url = html.unescape(link_match.group(1))

    callback_url = drive_dex_login(session, auth_url, username, password)

    print(f"[6] GET {callback_url}", file=sys.stderr)
    resp = session.get(callback_url, allow_redirects=False, headers={"Cookie": synapse_cookie_header})
    # Unlike a fresh login, this callback isn't handing back a loginToken
    # to any client redirect — it's just confirming the UI-auth session's
    # m.login.sso stage server-side. Synapse renders a plain confirmation
    # page (200) rather than redirecting anywhere.
    if resp.status_code != 200:
        fail(f"expected a 200 confirmation from the UIA callback, got {resp.status_code}: {resp.text[:2000]}")
    print(f"    -> 200: {resp.text[:200]!r}", file=sys.stderr)
    print("UIA_SSO_STAGE_CONFIRMED=1")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--hs", default="http://localhost:8010")
    parser.add_argument("--redirect", default="im.barechat://login-callback")
    parser.add_argument("--username", default="testuser")
    parser.add_argument("--password", default="password")
    parser.add_argument("--uia-session", default=None, help="Drive the m.login.sso UIA fallback for this session id instead of a fresh login")
    args = parser.parse_args()

    if args.uia_session:
        run_uia_fallback(args.hs, args.uia_session, args.username, args.password)
    else:
        run_fresh_login(args.hs, args.redirect, args.username, args.password)


if __name__ == "__main__":
    main()
