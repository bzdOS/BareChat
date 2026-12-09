#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Generate the native Linux package recipes from one schema.

Usage:
  python3 scripts/gen_linux_packaging.py            write the generated files
  python3 scripts/gen_linux_packaging.py --check    exit 1 when the committed
                                                    files differ from a fresh
                                                    generation
  python3 scripts/gen_linux_packaging.py --env [--flavor el|suse]
                                                    print shell assignments
                                                    (version, names, paths,
                                                    rpm flavor image/dist)
                                                    for the build scripts

Inputs: linux/packaging/packages.yaml (everything but the version) and
pubspec.yaml `version: 0.6.0+2` (version 0.6.0, release 2).
Outputs: linux/packaging/generated/barechat.spec, PKGBUILD and deb.env
(the last is sourced by scripts/build-deb.sh).
--schema, --pubspec, --out-dir override the paths (used by the tests so the
real generated files are never edited).
"""
import argparse
import os
import re
import shlex
import struct
import sys

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUNDLE_TAR = 'barechat-bundle.tar.gz'


def read_version(pubspec):
    with open(pubspec, encoding='utf-8') as f:
        for line in f:
            m = re.match(r'^version:\s*(\S+)\s*$', line)
            if m:
                break
        else:
            sys.exit('no version: line in %s' % pubspec)
    m = re.fullmatch(r'(\d+\.\d+\.\d+)\+(\d+)', m.group(1))
    if not m:
        sys.exit('pubspec version must look like 0.6.0+2, got %r' % m)
    return m.group(1), m.group(2)


def png_size(path):
    with open(path, 'rb') as f:
        head = f.read(24)
    if head[:8] != b'\x89PNG\r\n\x1a\n' or head[12:16] != b'IHDR':
        sys.exit('%s is not a PNG' % path)
    w, h = struct.unpack('>II', head[16:24])
    if w != h:
        sys.exit('icon %s is not square (%dx%d)' % (path, w, h))
    return w


def hicolor_dir(px):
    """hicolor index.theme has 16..512 and the @2 variants of them, no
    directory above 512x512: a 1024 px image is 512x512@2."""
    if px in (16, 22, 24, 32, 36, 48, 64, 72, 96, 128, 192, 256, 512):
        return '%dx%d' % (px, px)
    if px % 2 == 0 and px // 2 in (16, 22, 24, 32, 36, 48, 64, 72, 96, 128, 192, 256, 512):
        return '%dx%d@2' % (px // 2, px // 2)
    sys.exit('no hicolor directory for a %d px icon' % px)


NEEDS = ('required', 'optional', 'ignore')


def _names(row, fam):
    """Package names of one schema row for a family. el falls back to rpm;
    the deb column may hold several names separated by spaces."""
    v = row.get(fam, row['rpm'] if fam == 'el' else None)
    return v.split() if v else []


def families(schema, rows=None, need=None):
    """{family: unique package names} (rpm, el, suse, arch, deb), in schema
    order. Default: the `requires` rows. With rows=schema['dlopen'] and a
    need ('required' or 'optional'): the dlopen rows of that need."""
    if rows is None:
        rows = schema['requires']
    out = {'rpm': [], 'el': [], 'suse': [], 'arch': [], 'deb': []}
    for row in rows:
        if need is not None and row['need'] != need:
            continue
        for fam in out:
            for name in _names(row, fam):
                if name not in out[fam]:
                    out[fam].append(name)
    return out


def validate(schema):
    for row in schema['requires']:
        if not row.get('deb'):
            sys.exit('requires row %r has no deb name' % row['lib'])
    for row in schema['dlopen']:
        if row.get('need') not in NEEDS:
            sys.exit('dlopen row %r: need must be one of %s' % (row.get('soname'), '/'.join(NEEDS)))
        if not row.get('why'):
            sys.exit('dlopen row %r has no why' % row['soname'])
        if row['need'] != 'ignore':
            for fam in ('deb', 'rpm', 'suse', 'arch'):
                if not row.get(fam):
                    sys.exit('dlopen row %r (%s) has no %s name' % (row['soname'], row['need'], fam))


def merged(schema, need):
    """requires + dlopen rows of `need`, unique per family."""
    base = families(schema)
    extra = families(schema, schema['dlopen'], need)
    return {f: base[f] + [n for n in extra[f] if n not in base[f]] for f in base}


def model(schema_path, pubspec):
    with open(schema_path, encoding='utf-8') as f:
        schema = yaml.safe_load(f)
    validate(schema)
    version, release = read_version(pubspec)
    pkg = schema['package']
    lay = schema['layout']
    icon_src = os.path.join(ROOT, lay['icon']['src'])
    icon_dir = hicolor_dir(png_size(icon_src))
    return {
        'name': pkg['name'], 'summary': pkg['summary'],
        'description': pkg['description'].strip(),
        'license': pkg['license'], 'homepage': pkg['homepage'],
        'maintainer': pkg['maintainer'],
        'version': version, 'release': release,
        'install_dir': lay['install_dir'], 'bin_symlink': lay['bin_symlink'],
        'desktop_src': lay['desktop']['src'], 'desktop_dest': lay['desktop']['dest'],
        'icon_src': lay['icon']['src'], 'icon_name': lay['icon']['name'],
        'icon_dest': '/usr/share/icons/hicolor/%s/apps/%s' % (icon_dir, lay['icon']['name']),
        'bundled_dir': schema['filter']['bundled_dir'],
        'filter_sonames': schema['filter']['sonames'],
        'deps': merged(schema, 'required'),
        'recs': families(schema, schema['dlopen'], 'optional'),
        'dlopen': schema['dlopen'],
        'rpm_flavors': schema['rpm_flavors'],
    }


def reqs(L, m, fam):
    """Requires (NEEDed libraries + required dlopen) then Recommends (optional
    dlopen). Recommends works on rpm 4.13+ (el9, Leap 15.6 rpm 4.14)."""
    for n in m['deps'][fam]:
        L.append('Requires:       %s' % n)
    for n in m['recs'][fam]:
        L.append('Recommends:     %s' % n)


def gen_spec(m):
    inst = m['install_dir']
    desktop_name = os.path.basename(m['desktop_dest'])
    sonames = '|'.join(re.escape(s) for s in m['filter_sonames'])
    L = []
    a = L.append
    a('# GENERATED by scripts/gen_linux_packaging.py from linux/packaging/packages.yaml')
    a('# and the pubspec.yaml version. Do not edit; edit the schema and regenerate.')
    a('')
    a('%global debug_package %{nil}')
    a('%global _build_id_links none')
    a('# A prebuilt bundle is packaged as it is: no stripping, no rpath rewriting.')
    a('%global __os_install_post %{nil}')
    a('%global __brp_check_rpaths %{nil}')
    a('# Everything under %s is bundled: no requirement and no provide is' % inst)
    a('# computed from it (its sonames ship in %s/%s), and the system libraries' % (inst, m['bundled_dir']))
    a('# it needs are listed explicitly below. libjvm.so is also named: it is NEEDED')
    a('# by libdartjni.so, which no desktop code loads, and would pull in a JVM.')
    a('%%global __requires_exclude_from ^%s/.*$' % inst)
    a('%%global __provides_exclude_from ^%s/.*$' % inst)
    a('%%global __requires_exclude ^(%s)' % sonames)
    a('')
    a('Name:           %s' % m['name'])
    a('Version:        %s' % m['version'])
    a('Release:        %s%%{?pkg_dist}' % m['release'])
    a('Summary:        %s' % m['summary'])
    a('License:        %s' % m['license'])
    a('URL:            %s' % m['homepage'])
    a('Packager:       %s' % m['maintainer'])
    a('Source0:        %s' % BUNDLE_TAR)
    a('Source1:        %s' % desktop_name)
    a('Source2:        %s' % m['icon_name'])
    a('')
    a('%if 0%{?suse_version}')
    reqs(L, m, 'suse')
    # Nested %if, not %elif: rpm 4.14 (openSUSE Leap) has no %elif.
    a('%else')
    a('%if 0%{?rhel}')
    reqs(L, m, 'el')
    a('%else')
    reqs(L, m, 'rpm')
    a('%endif')
    a('%endif')
    a('')
    a('%description')
    a(m['description'])
    a('')
    a('%prep')
    a('')
    a('%build')
    a('')
    a('%install')
    a('install -d %%{buildroot}%s %%{buildroot}%s' % (inst, os.path.dirname(m['bin_symlink'])))
    a('tar -xzf %%{SOURCE0} -C %%{buildroot}%s' % inst)
    a('ln -s %s %%{buildroot}%s' % (os.path.relpath(inst + '/barechat', os.path.dirname(m['bin_symlink'])), m['bin_symlink']))
    a('install -Dm644 %%{SOURCE1} %%{buildroot}%s' % m['desktop_dest'])
    a('install -Dm644 %%{SOURCE2} %%{buildroot}%s' % m['icon_dest'])
    a('')
    a('%files')
    a(inst)
    a(m['bin_symlink'])
    a(m['desktop_dest'])
    a(m['icon_dest'])
    a('')
    return '\n'.join(L)


def gen_pkgbuild(m):
    inst = m['install_dir']
    desktop_name = os.path.basename(m['desktop_dest'])
    deps = ' '.join("'%s'" % n for n in m['deps']['arch'])
    desc = m['summary'].replace("'", "'\\''")
    opt = ' '.join("'%s: %s'" % (r[('arch')], r['why'].replace("'", ''))
                   for r in m['dlopen'] if r['need'] == 'optional')
    return f"""# GENERATED by scripts/gen_linux_packaging.py from linux/packaging/packages.yaml
# and the pubspec.yaml version. Do not edit; edit the schema and regenerate.
# Maintainer: {m['maintainer']}
pkgname={m['name']}
pkgver={m['version']}
pkgrel={m['release']}
pkgdesc='{desc}'
arch=(x86_64 aarch64)
url='{m['homepage']}'
license=('{m['license']}')
depends=({deps})
optdepends=({opt})
# A prebuilt bundle is packaged as it is.
options=(!strip !debug)
source=('{BUNDLE_TAR}' '{desktop_name}' '{m['icon_name']}')
noextract=('{BUNDLE_TAR}')
sha256sums=('SKIP' 'SKIP' 'SKIP')

package() {{
  install -d "$pkgdir{inst}" "$pkgdir{os.path.dirname(m['bin_symlink'])}"
  tar -xzf "$srcdir/{BUNDLE_TAR}" -C "$pkgdir{inst}"
  ln -s {os.path.relpath(inst + '/barechat', os.path.dirname(m['bin_symlink']))} "$pkgdir{m['bin_symlink']}"
  install -Dm644 "$srcdir/{desktop_name}" "$pkgdir{m['desktop_dest']}"
  install -Dm644 "$srcdir/{m['icon_name']}" "$pkgdir{m['icon_dest']}"
}}
"""


def gen_deb_env(m):
    """Shell assignments scripts/build-deb.sh sources: the .deb takes its
    metadata and install layout from the same schema as the spec and PKGBUILD."""
    bin_dir = os.path.dirname(m['bin_symlink'])
    pairs = [
        ('DEB_NAME', m['name']),
        ('DEB_SUMMARY', m['summary']),
        ('DEB_DESCRIPTION', m['description']),
        ('DEB_HOMEPAGE', m['homepage']),
        ('DEB_MAINTAINER', m['maintainer']),
        ('DEB_INSTALL_DIR', m['install_dir']),
        ('DEB_BIN_SYMLINK', m['bin_symlink']),
        ('DEB_BIN_TARGET', os.path.relpath(m['install_dir'] + '/barechat', bin_dir)),
        ('DEB_DESKTOP_SRC', m['desktop_src']),
        ('DEB_DESKTOP_DEST', m['desktop_dest']),
        ('DEB_ICON_SRC', m['icon_src']),
        ('DEB_ICON_DEST', m['icon_dest']),
        ('DEB_DEPENDS', ', '.join(m['deps']['deb'])),
        ('DEB_RECOMMENDS', ', '.join(m['recs']['deb'])),
    ]
    head = ('# GENERATED by scripts/gen_linux_packaging.py from linux/packaging/packages.yaml.\n'
            '# Do not edit; edit the schema and regenerate. Sourced by scripts/build-deb.sh.\n')
    return head + ''.join('%s=%s\n' % (k, shlex.quote(v)) for k, v in pairs)


def render(m):
    return {'barechat.spec': gen_spec(m), 'PKGBUILD': gen_pkgbuild(m),
            'deb.env': gen_deb_env(m)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--check', action='store_true')
    ap.add_argument('--env', action='store_true')
    ap.add_argument('--flavor', default='el',
                    help='rpm flavor for --env (a key of packages.yaml rpm_flavors)')
    ap.add_argument('--schema', default=os.path.join(ROOT, 'linux/packaging/packages.yaml'))
    ap.add_argument('--pubspec', default=os.path.join(ROOT, 'pubspec.yaml'))
    ap.add_argument('--out-dir', default=os.path.join(ROOT, 'linux/packaging/generated'))
    args = ap.parse_args()
    m = model(args.schema, args.pubspec)
    if args.env:
        for k in ('name', 'version', 'release', 'desktop_src', 'icon_src'):
            print('PKG_%s=%s' % (k.upper(), shlex.quote(m[k])))
        print('PKG_DESKTOP_NAME=%s' % shlex.quote(os.path.basename(m['desktop_dest'])))
        print('PKG_ICON_NAME=%s' % shlex.quote(m['icon_name']))
        print('PKG_BUNDLE_TAR=%s' % shlex.quote(BUNDLE_TAR))
        fl = m['rpm_flavors'].get(args.flavor)
        if fl is None:
            sys.exit('unknown rpm flavor %r (known: %s)' % (args.flavor, ', '.join(m['rpm_flavors'])))
        print('PKG_RPM_IMAGE=%s' % shlex.quote(fl['image']))
        print('PKG_RPM_DIST=%s' % shlex.quote(fl['dist']))
        print('PKG_RPM_BUILDDEPS=%s' % shlex.quote(fl['builddeps']))
        return 0
    files = render(m)
    if args.check:
        bad = 0
        for name, text in files.items():
            p = os.path.join(args.out_dir, name)
            try:
                cur = open(p, encoding='utf-8').read()
            except OSError:
                cur = None
            if cur != text:
                print('DRIFT: %s differs from a fresh generation; run '
                      'python3 scripts/gen_linux_packaging.py' % p)
                bad = 1
        if not bad:
            print('linux packaging: generated = schema')
        return bad
    os.makedirs(args.out_dir, exist_ok=True)
    for name, text in files.items():
        with open(os.path.join(args.out_dir, name), 'w', encoding='utf-8') as f:
            f.write(text)
        print('wrote', os.path.join(args.out_dir, name))
    return 0


if __name__ == '__main__':
    sys.exit(main())
