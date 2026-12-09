# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""Refuse to publish a tree that names a private deployment.

Adapted for BareChat from the same gate in a sibling repository. This one is
published, so the sweep runs before a push rather than after a leak.

Not a secret scanner: no key, token or password value has ever been committed
here. This guards a different and easier-to-miss class -- a *current map of a
running deployment*. Host addresses, the port layout, the paths and modes of
the files that hold secrets, and the internal layout of the operator's hub are
worth more to an attacker than to a reader, and they leak by being written down
next to the code they describe.

Two things this exists because of, both real:
  * "which files are withheld" was mistaken for "where the private content is",
    so a scrub driven by a file-list diff missed the most sensitive file in the
    repository and left the same content alive in a staying file's history;
  * deleting a file does not remove its content from history.
So this checks CONTENT, and `--history` checks every commit, not just the tree.

Modes and their limits, stated because a gate trusted beyond its reach is worse
than none:
  * default -- scans TRACKED files in the working tree. An untracked file is
    invisible to it, which is correct for a pre-push gate (untracked files are
    not pushed) and wrong if you expect a general scanner. Verified in both
    directions: it reports a staged offender and passes a clean tree.
  * --history -- scans every commit reachable from HEAD via git ls-tree.

Exit 0 clean, 1 on a finding, 2 on a usage error.
"""
import re, subprocess, sys

# Structural rules, deliberately not a list of literals we have already leaked.
# A gate whose patterns name the specific host, file and account it is guarding
# publishes a map of them the moment the gate itself is published -- and it can
# only ever catch the mistakes already made. These describe SHAPES instead, so a
# new host or a new credential trips them without anyone updating this file.
# Paths whose content is not ours to judge. Third-party server configuration ships
# with reserved-range blocklists (RFC 1918, RFC 6598, RFC 5737, 192.88.99.0/24 …)
# and with the vendor's own placeholder secrets; flagging those is the checker
# reporting its input format as a defect, which is how a checker gets deleted.
# Test fixtures use deliberately fake home directories for the same reason.
SKIP_PREFIXES = (
    'target/', 'build/', '.dart_tool/', 'ios/Pods/', 'android/.gradle/',
    'integration_test/synapse/', 'scripts/authtest/', 'scripts/emojitiming/',
    'scripts/verify-req-plat-007-keyring-corruption/',
    # Agent definitions under .claude/agents/ are guidance for automated agents
    # working on THIS host, and their value is largely the absolute paths they
    # name -- where the Flutter SDK, the cargo registry and the pub cache
    # actually live here. That is a real tension with this checker rather than a
    # false positive: the paths genuinely do not generalise to another machine.
    # It is resolved in the checker rather than in the file because the
    # alternative is worse and is itself a documented failure in this project: a
    # tilde does not expand inside quotes, so a `~/.cargo/...` path in an agent
    # prompt silently returns nothing, and the agent responds by widening its
    # search — which is the exact behaviour the absolute-path rule exists to
    # prevent. Scoped to agents/ only, so a leak in any other .claude/ file
    # (settings, hooks) is still caught.
    '.claude/agents/',
    'HANDOFF.md',
    # Vendored upstream crates, unmodified. Their own test suites carry literals
    # that are placeholders in their upstream context -- `secret: "Foobar"` in
    # secret_storage.rs, `token: "middle"` in a gap-token test, and an RFC 6749
    # section number in oauth/error.rs that reads as 4.1.2.1. None of it is ours
    # to judge and none of it can name a machine here.
    #
    # The exclusion is the DIRECTORY, not the eight findings, and that is the
    # wider of the two on purpose: fixing the gate by naming the paths it
    # currently complains about is exactly the pattern this file's own comments
    # reject (a gate whose rules name what it already caught catches nothing new).
    # Scoped to this path so a real credential in OUR code under native/ is still
    # caught -- barechat_core/ and examples/ are not covered by it.
    #
    # Known and accepted: no other check in scripts/ reads native/vendor/ either
    # (verified by grep), so this gate is the only thing scanning that tree. It
    # stays unexamined, because the alternative is a gate that cannot run.
    'native/vendor/',
)
# Fake-by-design values: a throwaway local Synapse's password is not a
# credential, and /home/me is not anyone's home directory.
FIXTURE_VALUES = (
    'provided-by-your-issuer', '/home/me/', 'e2ee-race-diag', 'EmojiTiming123',
    'REPLACE_ME', 'changeme', 'your-', 'example.com',
    '8.8.8.8',   # Google's public resolver: a well-known service, not a machine
    'e2ee-rootcause-diag',
    '/org/freedesktop/',   # a D-Bus object path, not a filesystem location
    # REQ-CHAT-064/065 regression tests' throwaway accounts against the same
    # disposable mrgd homeserver the e2ee diagnostics above already use.
    'repro-pw',
    # REQ-E2EE-017/018/019's two-process acceptance harnesses
    # (`bc_console racefix ...`, native/barechat_core/src/console_racefix.rs). Same disposable homeserver,
    # same `bc_`-prefixed throwaway accounts created and abandoned by the test
    # itself. Listed individually rather than allowlisting the whole
    # file, because a directory-wide exemption would also hide a REAL
    # credential someone pastes there later — which is the only thing this
    # check exists to catch.
    'e2ee-backup-race-pw-1!',
    'e2ee-sas-race-pw-1!',
    # ticket-160's cross-signing/recovery-reset acceptance example
    # (`bc_console racefix ticket-160`, native/barechat_core/src/console_racefix.rs) and the Phase A two-process
    # harness (tool/harness/phase1_e2ee.dart). Same disposable homeserver and
    # same throwaway accounts as the entries above; both files were committed in
    # 8b4203c33 precisely so those results stop being reproducible on one
    # machine only, and both were flagged the moment they entered git.
    'e2ee-p160-pw-1!',
    'pw-123456',
    # REQ-E2EE-021/024's zero-recipient-device live test, same disposable
    # homeserver and same `bc_`-prefixed throwaway accounts again. Matched as a
    # family prefix because that test uses a numbered password per scenario
    # (-pw-1!, -pw-2!, ...) and adding a line here per scenario would mean this
    # gate goes red every time someone adds a case to a test that is already
    # exempt. Matching is substring, so the prefix is enough. It is still far
    # narrower than exempting a path: a real credential in the same file is
    # caught unless someone deliberately names it after this test.
    'e2ee-zero-recipient-pw-',
    # REQ-FIND-016's live search-FFI acceptance test, same disposable
    # homeserver and same throwaway-account pattern as the entries above.
    'search-ffi-pw-',
    # REQ-E2EE-025's no-olm-session live acceptance test, same disposable
    # homeserver and same throwaway-account pattern as the entries above.
    'e2ee-no-olm-pw-',
    # REQ-ROOM-035's FC #267 story-room-ownership live acceptance test, same
    # disposable homeserver and same throwaway-account pattern as the entries
    # above.
    'story-owner-fc267-pw-',
    # REQ-ROOM-044's room-type-classification live acceptance test, same
    # disposable homeserver and same throwaway-account pattern as the entries
    # above.
    'story-roomtype-defect-pw-',
    # REQ-ROOM-044's presence-based marker fix live acceptance tests (story
    # room and space room sides), same disposable homeserver and same
    # throwaway-account pattern as the entries above.
    'story-marker-req044-pw-',
    'space-marker-req044-pw-',
)

SAFE_IPV4 = re.compile(
    r'^(?:127\.|0\.0\.0\.0|255\.|224\.|239\.|169\.254\.'
    r'|192\.0\.2\.|198\.51\.100\.|203\.0\.113\.'      # RFC 5737 examples
    r'|10\.0\.0\.|192\.168\.1\.|172\.16\.0\.)'          # generic doc LANs
)
PATTERNS = [
    # any absolute path under a user's home on a specific machine
    (r'/root/(?!\.\.\.)[A-Za-z0-9_.-]+', 'host-local path under /root'),
    (r'/home/[A-Za-z0-9_.-]+/', 'host-local path under /home'),
    # an agent session scratchpad -- always machine- and session-specific
    (r'/tmp/(?:claude|opencode)-?\d*/[A-Za-z0-9_./-]+', 'agent session path'),
    # A credential assigned a QUOTED literal. The value must be quoted and must
    # not start with $ or a call: `let token = headers.get(..)` is a variable
    # binding, not a secret, and an earlier version of this rule flagged
    # eighteen of those. A checker that cries wolf gets switched off, so the
    # rule is narrow on purpose and OBVIOUS_DUMMY below carves out fixtures.
    (r'(?i)\b(?:pass(?:word)?|secret|token|api[_-]?key)\s*[:=]\s*'
     r'["\'][^"\'$<>{}\n]{6,}["\']', 'literal credential'),
    # An ABSOLUTE path into a directory that exists to hold credentials. Relative
    # or bare filenames are excluded: `node_ed25519.key` in the data directory is
    # a name in code, not a location on someone's disk.
    (r'/(?:[A-Za-z0-9_.-]+/)*(?:secrets?|artefacts?)/[A-Za-z0-9_.-]+',
     'absolute path into a secret store'),
    # A path under notes/ names a record kept outside this repository. Harmless
    # on its own and still worth refusing: it is how the naming of the private
    # records ends up published, one incidental mention at a time.
    (r'\bnotes/[A-Za-z0-9_.-]+\.md\b', 'reference to a record kept outside this repository'),
]

# Fixture values: present on purpose and not a disclosure.
OBVIOUS_DUMMY = re.compile(r'(?i)test|example|dummy|changeme|placeholder|xxxx|redacted')
# A substitution sentinel: the whole value is __NAME__. tool/sw_audit.ps1
# carries its stand address and credentials in that form because the probe
# that drives it (sw_render_probe.py) substitutes them from a config file
# outside the repository BEFORE the script is written to the guest -- what is
# committed there has always been the name of the slot, not a password.
# Recognised by shape, not by the name of the file that tripped the rule: an
# allowlist entry naming that path is the one fix this file's own comments
# reject ("a gate whose rules name what it already caught catches nothing
# new"), and it would stay silent about the next sentinel in the next script.
SENTINEL = re.compile(r'__[A-Za-z][A-Za-z0-9_]*__')
# A literal credential inside a test is a fixture. This narrows the credential
# rule only -- every other rule still applies to test files, because a real host
# address in a test is exactly as published as one in main.rs.
TEST_FILE = re.compile(r'(?:^|/)tests?/|_test\.[a-z]+$|(?:^|/)test_')
# A generated widget-key id file (lib/barechat/ui/generated/keys.g.dart) holds
# lines like `static const password = 'login.password';`: the NAME of a widget
# key, not a credential. Exempt only when BOTH hold: the file declares itself
# generated on its first line, and the whole quoted value has the key-id shape
# `<group>.<name>` (lowercase words joined by - with at least one dot). A real
# password literal in a generated file does not look like that by accident, and
# a non-generated file is never exempt. No path glob is involved.
GENERATED_FIRST_LINE = re.compile(r'^// GENERATED\b')
KEY_ID_VALUE = re.compile(r'[a-z][a-z0-9-]*(?:\.[a-z0-9][a-z0-9-]*)+')


def is_key_id_hit(text, hit):
    if not GENERATED_FIRST_LINE.match(text.split('\n', 1)[0]):
        return False
    value = hit.split('=', 1)[-1].split(':', 1)[-1].strip(' "\'')
    return bool(KEY_ID_VALUE.fullmatch(value))


COMPILED = [(re.compile(p), why) for p, why in PATTERNS]
IPV4 = re.compile(r'\b\d{1,3}(?:\.\d{1,3}){3}\b')
# Ranges that cannot be a specific machine anywhere: private, CGNAT, link-local,
# multicast, benchmarking, 6to4 relay, documentation. Kept separate from
# SAFE_IPV4's short allow-list so the reason for each exemption stays readable.
RESERVED_IPV4 = re.compile(
    r'^(?:10\.|127\.|0\.|169\.254\.|172\.(?:1[6-9]|2\d|3[01])\.'
    r'|192\.168\.|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.'
    r'|198\.1[89]\.|192\.88\.99\.|192\.0\.[02]\.|198\.51\.100\.'
    r'|203\.0\.113\.|22[4-9]\.|23\d\.|24\d\.|25[0-5]\.)')
# A four-part version is shaped exactly like an address. `version: 1.0.1.0` in a
# pubspec is not a host, and treating it as one is the checker mistaking its own
# input format for a defect again.
VERSION_CTX = re.compile(r'(?i)version|build|sdk|ndk|agp|gradle|\+\d')

# A path inside a container image or a CI runner definition is not a path on
# anyone's machine: `/root/.cargo` in a Dockerfile is the IMAGE's cargo home, and
# rewriting it broke PATH in the image the first time this gate was run here.
IMAGE_FILE = re.compile(r'(?:^|/)(?:Dockerfile[^/]*|.*\.dockerfile)$|^\.github/')


def scan_text_hits(f, t, ext=()):
    bad = []
    is_test = bool(TEST_FILE.search(f))
    is_image = bool(IMAGE_FILE.search(f))
    for rx, why in COMPILED:
        if why == 'literal credential' and is_test:
            continue
        if why.startswith('host-local path') and is_image:
            continue
        for m in rx.finditer(t):
            hit = m.group(0)
            if OBVIOUS_DUMMY.search(hit):
                continue
            # Narrow, like OBVIOUS_DUMMY: only the credential rule and
            # only a value that IS a sentinel end to end. A real password
            # that merely mentions one -- "hunter2__BARECHAT__" -- keeps
            # tripping the rule, because the sentinel has to be the whole
            # value to be a slot waiting to be filled.
            if why == 'literal credential' and SENTINEL.fullmatch(
                m.group(0).split('=', 1)[-1].split(':', 1)[-1].strip(' "\'')
            ):
                continue
            # A fixture value is fake by design. Checked against the hit AND
            # its surrounding text, because the pattern often matches only
            # part of what makes it obviously fake: the rule for a
            # /home/<user>/ path matches "/home/me/" without seeing the test
            # that owns it, and the credential rule matches the assignment
            # without seeing the throwaway server it is for.
            if why == 'literal credential' and is_key_id_hit(t, hit):
                continue
            ctx = t[max(0, m.start() - 80):m.end() + 80]
            if any(v in hit or v in ctx for v in FIXTURE_VALUES):
                continue
            line = t[:m.start()].count('\n') + 1
            bad.append((line, hit, why))
            break
    # Any IPv4 that is not loopback, a documentation range or a generic
    # private example is an address of a real machine.
    for m in IPV4.finditer(t):
        if SAFE_IPV4.match(m.group(0)):
            continue
        # A reserved/documentation range in any file: not a machine.
        if RESERVED_IPV4.match(m.group(0)):
            continue
        ctx = t[max(0, m.start() - 60):m.end() + 30]
        if VERSION_CTX.search(ctx):
            continue
        if any(v in m.group(0) or v in ctx for v in FIXTURE_VALUES):
            continue
        line = t[:m.start()].count('\n') + 1
        bad.append((line, m.group(0), 'address of a specific machine'))
    for n, rx in ext:
        m = rx.search(t)
        if m:
            bad.append((t[:m.start()].count('\n') + 1, '', f'pattern #{n}'))
    return bad


def scan_text(f, t):
    return [(f, l, h, w) for l, h, w in scan_text_hits(f, t)]


def scan_tree(rev=None, ext=()):
    if rev:
        files = subprocess.run(['git','ls-tree','-r','--name-only',rev],
                               capture_output=True, text=True).stdout.split('\n')
    else:
        files = subprocess.run(['git','ls-files'], capture_output=True, text=True).stdout.split('\n')
    bad = []
    for f in files:
        # This file lists the patterns, so it matches every one of them. An
        # earlier tool in this project reported itself as a finding for exactly
        # this reason; a checker that cries wolf about itself gets switched off.
        if (not f or f.endswith('check_no_private.py')
                or f.startswith(SKIP_PREFIXES)):
            continue
        if rev:
            r = subprocess.run(['git','show',f'{rev}:{f}'], capture_output=True)
            if r.returncode: continue
            try: t = r.stdout.decode()
            except UnicodeDecodeError: continue
        else:
            try: t = open(f, encoding='utf-8').read()
            except (OSError, UnicodeDecodeError): continue
        bad.extend((f, l, h, w) for l, h, w in scan_text_hits(f, t, ext))
    return bad

def load_patterns(path):
    """External private patterns: one regex per line, '#' and blank ignored.
    Returns [(line_number, compiled)]. Raises ValueError on an unusable file;
    the message never contains pattern text (the file is private)."""
    try:
        with open(path, encoding='utf-8') as fh:
            lines = fh.read().split('\n')
    except (OSError, UnicodeDecodeError) as e:
        raise ValueError(f'cannot read patterns file: {type(e).__name__}')
    out = []
    for n, raw in enumerate(lines, 1):
        raw = raw.rstrip('\r')
        if not raw.strip() or raw.lstrip().startswith('#'):
            continue
        try:
            out.append((n, re.compile(raw, re.IGNORECASE)))
        except re.error:
            raise ValueError(f'invalid regex at patterns file line {n}')
    return out


def ext_hits(text, ext):
    return [f'pattern #{n}' for n, rx in ext if rx.search(text)]


def builtin_line_hits(path, line):
    """Built-in rules on one added line. Same rules as scan_tree, judged on the
    line alone (so a fixture marker must sit on the same line)."""
    return [why for _f, _l, _h, why in scan_text(path, line)]


COAUTHOR = re.compile(r'(?im)^\s*co-authored-by\s*:')
ZERO_OLD = re.compile(r'^0{40}$')


def git_out(args):
    r = subprocess.run(['git', '-c', 'core.quotepath=off'] + args,
                       capture_output=True)
    if r.returncode:
        raise ValueError('git ' + args[0] + ' failed: '
                         + r.stderr.decode(errors='replace').strip())
    return r.stdout.decode(errors='replace')


def added_lines(sha):
    """Yield (path, line_no, text) for every added line of one commit."""
    path = None
    n = 0
    for ln in git_out(['show', '--format=', '--no-color', '--unified=0',
                       sha]).split('\n'):
        if ln.startswith('+++ '):
            path = ln[4:]
            path = None if path == '/dev/null' else path[2:] if path[:2] == 'b/' else path
        elif ln.startswith('--- ') or ln.startswith('diff --git'):
            continue
        elif ln.startswith('@@'):
            m = re.match(r'@@ -\S+ \+(\d+)', ln)
            n = int(m.group(1)) if m else 0
        elif ln.startswith('+') and path is not None:
            yield path, n, ln[1:]
            n += 1


def scan_commits(rng, ext):
    a, sep, b = rng.partition('..')
    if not sep or not b or '...' in rng:
        raise ValueError('--commits needs A..B')
    if ZERO_OLD.match(a) or not a:
        revs = git_out(['rev-list', b]).split()
    else:
        revs = git_out(['rev-list', f'{a}..{b}']).split()
    total = 0
    for sha in revs:
        s12 = sha[:12]
        ident = git_out(['log', '-1', '--format=%an%n%ae%n%cn%n%ce', sha]).split('\n')
        for who in ('author', 'committer'):
            k = 0 if who == 'author' else 2
            text = ' '.join(ident[k:k + 2])
            for why in ext_hits(text, ext):
                print(f'{s12} author: {why}'); total += 1
        msg = git_out(['log', '-1', '--format=%B', sha])
        if COAUTHOR.search(msg):
            print(f'{s12} message: Co-Authored-By trailer'); total += 1
        for why in ext_hits(msg, ext):
            print(f'{s12} message: {why}'); total += 1
        for path, n, text in added_lines(sha):
            if path.endswith('check_no_private.py') or path.startswith(SKIP_PREFIXES):
                continue
            for why in builtin_line_hits(path, text) + ext_hits(text, ext):
                print(f'{s12} {path}:{n}: {why}'); total += 1
    print(f'\ncheck_no_private: {len(revs)} commit(s) scanned, {total} finding(s)')
    return 1 if total else 0


def main(argv):
    args = argv[1:]
    patfile = commits = None
    history = False
    try:
        while args:
            a = args.pop(0)
            if a == '--history':
                history = True
            elif a == '--patterns' and args:
                patfile = args.pop(0)
            elif a == '--commits' and args:
                commits = args.pop(0)
            else:
                print(__doc__); return 2
        ext = load_patterns(patfile) if patfile is not None else []
        if commits is not None:
            return scan_commits(commits, ext)
    except ValueError as e:
        print(f'check_no_private: {e}', file=sys.stderr); return 2
    if history:
        revs = subprocess.run(['git','rev-list','HEAD'], capture_output=True, text=True).stdout.split()
        total = 0
        for rev in revs:
            for f, line, hit, why in scan_tree(rev, ext):
                print(f'{rev[:9]} {f}:{line}: {why}' + ('' if why.startswith('pattern #') else f': {hit}')); total += 1
            # Commit messages are published with the tree. Three of them here
            # named a private path while every file in every tree was clean, so
            # a file-only scan reported a clean history that was not one.
            msg = subprocess.run(['git','log','-1','--format=%B',rev],
                                 capture_output=True, text=True).stdout
            for rx, why in COMPILED:
                m = rx.search(msg)
                if m and not OBVIOUS_DUMMY.search(m.group(0)):
                    print(f'{rev[:9]} (commit message): {why}: {m.group(0)}'); total += 1
            for why in ext_hits(msg, ext):
                print(f'{rev[:9]} (commit message): {why}'); total += 1
            for m in IPV4.finditer(msg):
                if SAFE_IPV4.match(m.group(0)):
                    continue
                print(f'{rev[:9]} (commit message): address of a specific machine: '
                      f'{m.group(0)}'); total += 1
        print(f'\ncheck_no_private: {len(revs)} commit(s) scanned, {total} finding(s)')
        return 1 if total else 0
    bad = scan_tree(None, ext)
    for f, line, hit, why in bad:
        print(f'{f}:{line}: {why}' + ('' if why.startswith('pattern #') else f': {hit}'))
    print(f'\ncheck_no_private: {len(bad)} finding(s) in the working tree')
    return 1 if bad else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv))
