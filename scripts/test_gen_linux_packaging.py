#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The generated rpm spec, PKGBUILD and deb.env agree with packages.yaml and pubspec.

The recipes are generated into a temp directory with the command the build
scripts run (--print) and parsed as data (spec tags and %global lines, the
PKGBUILD by sourcing it in bash and declaring its variables); the expected
values are computed here straight from packages.yaml and pubspec.yaml.

Run: python3 -m pytest scripts/test_gen_linux_packaging.py
"""
import os
import re
import shutil
import subprocess
import sys

import pytest
import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GEN = os.path.join(ROOT, 'scripts/gen_linux_packaging.py')
SCHEMA = os.path.join(ROOT, 'linux/packaging/packages.yaml')


def pubspec_version():
    for line in open(os.path.join(ROOT, 'pubspec.yaml'), encoding='utf-8'):
        m = re.match(r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$', line)
        if m:
            return m.group(1), m.group(2)
    raise AssertionError('no version in pubspec.yaml')


def schema():
    return yaml.safe_load(open(SCHEMA, encoding='utf-8'))


def schema_deps(family, need='required'):
    """requires rows plus the dlopen rows of `need` (required -> Requires,
    optional -> Recommends); a deb entry may hold several space-separated names."""
    names = []
    s = schema()
    rows = list(s['requires']) if need == 'required' else []
    rows += [r for r in s['dlopen'] if r['need'] == need]
    for row in rows:
        v = row.get(family, row['rpm'] if family == 'el' else None)
        for n in (v or '').split():
            if n not in names:
                names.append(n)
    return names


def parse_spec(path):
    """{'tags': {Name: value}, 'globals': {name: value}, 'requires':
    {'suse'|'el'|'default': [..]}} from the spec text."""
    tags, globs = {}, {}
    requires = {'suse': [], 'el': [], 'default': []}
    recommends = {'suse': [], 'el': [], 'default': []}
    branch = None
    for line in open(path, encoding='utf-8').read().splitlines():
        if line.startswith('%if 0%{?suse_version}'):
            branch = 'suse'
        elif line.startswith('%if 0%{?rhel}'):
            branch = 'el'
        elif line.startswith('%else'):
            # %if suse / %else / %if rhel / %else / %endif / %endif (no %elif:
            # rpm 4.14 on openSUSE Leap does not know it)
            branch = 'default' if branch == 'el' else None
        elif line.startswith('%elif'):
            raise AssertionError('%elif is unknown to rpm 4.14 (openSUSE Leap)')
        elif line.startswith('%endif'):
            branch = None
        m = re.match(r'^%global\s+(\S+)\s+(.*)$', line)
        if m:
            globs[m.group(1)] = m.group(2)
            continue
        m = re.match(r'^([A-Za-z0-9]+):\s+(.*)$', line)
        if m:
            if m.group(1) == 'Requires' and branch:
                requires[branch].append(m.group(2).strip())
            elif m.group(1) == 'Recommends' and branch:
                recommends[branch].append(m.group(2).strip())
            else:
                tags[m.group(1)] = m.group(2).strip()
    return {'tags': tags, 'globals': globs, 'requires': requires, 'recommends': recommends}


def pkgbuild_vars(path):
    out = subprocess.run(
        ['bash', '-c', 'source "$1"; declare -p pkgname pkgver pkgrel depends optdepends arch options', '_', path],
        capture_output=True, text=True, check=True).stdout
    vals = {}
    for line in out.splitlines():
        m = re.match(r'^declare -[-a]+ (\w+)=(.*)$', line)
        assert m, line
        raw = m.group(2)
        if raw.startswith('('):
            vals[m.group(1)] = re.findall(r'\[\d+\]="([^"]*)"', raw)
        else:
            vals[m.group(1)] = raw.strip('"')
    return vals


def gen(*args):
    return subprocess.run([sys.executable, GEN, *args], capture_output=True, text=True)


@pytest.fixture(scope='module')
def generated(tmp_path_factory):
    """The three recipes, written the way the build scripts write them."""
    d = tmp_path_factory.mktemp('generated')
    for name in ('barechat.spec', 'PKGBUILD', 'deb.env'):
        r = gen('--print', name)
        assert r.returncode == 0, r.stderr
        (d / name).write_text(r.stdout)
    return str(d)


@pytest.fixture(scope='module')
def spec(generated):
    return parse_spec(os.path.join(generated, 'barechat.spec'))


@pytest.fixture(scope='module')
def pkgbuild(generated):
    return pkgbuild_vars(os.path.join(generated, 'PKGBUILD'))


def test_spec_version_release_from_pubspec(spec):
    version, release = pubspec_version()
    assert spec['tags']['Version'] == version
    # the flavor's dist suffix (packages.yaml rpm_flavors) is passed by build-rpm.sh
    assert spec['tags']['Release'] == release + '%{?pkg_dist}'
    assert spec['tags']['Name'] == schema()['package']['name']
    assert spec['tags']['License'] == schema()['package']['license']


def test_pkgbuild_version_release_from_pubspec(pkgbuild):
    version, release = pubspec_version()
    assert pkgbuild['pkgver'] == version
    assert pkgbuild['pkgrel'] == release
    assert pkgbuild['pkgname'] == schema()['package']['name']
    assert pkgbuild['arch'] == ['x86_64', 'aarch64']
    assert pkgbuild['options'] == ['!strip', '!debug']


def test_spec_requires_equal_schema(spec):
    assert spec['requires']['suse'] == schema_deps('suse')
    assert spec['requires']['el'] == schema_deps('el')
    assert spec['requires']['default'] == schema_deps('rpm')
    # the families really differ where the schema says so
    assert 'libgtk-3-0' in spec['requires']['suse'] and 'gtk3' in spec['requires']['default']
    # EGL and OpenGL ES are opened at run time: a requirement of each family, by a name it has.
    # openSUSE has no package called libEGL1: libglvnd carries both libraries there.
    assert 'libglvnd' in spec['requires']['suse'] and 'libEGL1' not in spec['requires']['suse']
    assert not {'libglvnd-egl', 'libglvnd-gles'} & set(spec['requires']['suse'])
    for branch in ('el', 'default'):
        assert {'libglvnd-egl', 'libglvnd-gles'} <= set(spec['requires'][branch])


def test_every_family_requires_the_tls_roots(spec, pkgbuild):
    # the app aborts at start without them, and a minimal system has none
    for branch in ('el', 'default'):
        assert 'ca-certificates' in spec['requires'][branch]
    assert 'ca-certificates-mozilla' in spec['requires']['suse']
    assert 'ca-certificates' in pkgbuild['depends']
    # Arch's appindicator no longer pulls these in, and the binary links them
    assert {'libayatana-indicator', 'ayatana-ido'} <= set(pkgbuild['depends'])


def test_spec_recommends_optional_dlopen(spec, generated):
    for branch, fam in (('suse', 'suse'), ('el', 'el'), ('default', 'rpm')):
        assert spec['recommends'][branch] == schema_deps(fam, 'optional')
        assert not set(spec['recommends'][branch]) & set(spec['requires'][branch])
    assert 'alsa-lib' in spec['recommends']['el'] and 'libasound2' in spec['recommends']['suse']
    # ignored rows (onnxruntime GPU providers) appear nowhere
    text = open(os.path.join(generated, 'barechat.spec'), encoding='utf-8').read()
    assert 'onnx' not in text and 'cuda' not in text


def test_pkgbuild_depends_equal_schema(pkgbuild):
    assert pkgbuild['depends'] == schema_deps('arch')
    assert 'libglvnd' in pkgbuild['depends']
    assert 'alsa-lib' not in pkgbuild['depends']


def test_pkgbuild_optdepends_are_the_optional_dlopen_rows(pkgbuild):
    assert [o.split(':')[0] for o in pkgbuild['optdepends']] == schema_deps('arch', 'optional')
    assert all(': ' in o for o in pkgbuild['optdepends'])  # each has its why
    assert 'alsa-lib' in [o.split(':')[0] for o in pkgbuild['optdepends']]


def deb_env(generated):
    out = subprocess.run(
        ['bash', '-c', 'source "$1"; printf "%s\\n%s\\n" "$DEB_DEPENDS" "$DEB_RECOMMENDS"', '_',
         os.path.join(generated, 'deb.env')], capture_output=True, text=True, check=True).stdout
    dep, rec = out.split('\n')[:2]
    return dep.split(', '), [r for r in rec.split(', ') if r]


def test_deb_depends_are_old_names_from_the_deb_column(generated):
    dep, rec = deb_env(generated)
    assert dep == schema_deps('deb')
    assert 'libgtk-3-0' in dep and 'libegl1' in dep and 'libgles2' in dep and 'libglib2.0-0' in dep
    assert not [d for d in dep + rec if 't64' in d]  # Debian 12 / Ubuntu 22.04 have no t64 names
    assert 'libasound2' not in dep
    assert rec == schema_deps('deb', 'optional') and 'libasound2' in rec


def test_spec_filters_bundled_and_jvm(spec):
    g = spec['globals']
    assert g['debug_package'] == '%{nil}'
    assert g['_build_id_links'] == 'none'
    inst = schema()['layout']['install_dir']
    ex_from = re.compile(g['__requires_exclude_from'])
    assert ex_from.match(inst + '/lib/libfake.so')
    assert ex_from.match(inst + '/barechat')
    assert not ex_from.match('/usr/bin/other')
    assert re.compile(g['__provides_exclude_from']).match(inst + '/lib/libfake.so')
    ex = re.compile(g['__requires_exclude'])
    for so in schema()['filter']['sonames']:
        assert ex.match(so + '()(64bit)')
    assert not ex.match('libgtk-3.so.0()(64bit)')


def test_icon_dir_matches_real_png_size(spec, generated):
    with open(os.path.join(ROOT, schema()['layout']['icon']['src']), 'rb') as f:
        head = f.read(24)
    w = int.from_bytes(head[16:20], 'big')
    assert w == 1024  # hicolor has no 1024x1024 directory: 512x512@2
    with open(os.path.join(generated, 'barechat.spec'), encoding='utf-8') as f:
        files = f.read().split('%files', 1)[1].split()
    assert '/usr/share/icons/hicolor/512x512@2/apps/barechat.png' in files


def test_recipe_follows_a_version_bump(tmp_path):
    p = tmp_path / 'pubspec.yaml'
    p.write_text('name: x\nversion: 9.9.9+7\n')
    r = gen('--print', 'PKGBUILD', '--pubspec', str(p))
    assert r.returncode == 0, r.stderr
    assert 'pkgver=9.9.9\npkgrel=7\n' in r.stdout


@pytest.mark.parametrize('script,staged', [('build-rpm.sh', 'barechat.spec'), ('build-arch.sh', 'PKGBUILD')])
def test_build_script_stages_the_current_recipe(tmp_path, script, staged):
    """The real script with a stub docker: the recipe it hands to the container
    is the one generated from today's pubspec."""
    bundle, out, bin_dir = tmp_path / 'bundle', tmp_path / 'out', tmp_path / 'bin'
    bundle.mkdir()
    bin_dir.mkdir()
    shutil.copy('/bin/true', bundle / 'barechat')
    stub = bin_dir / 'docker'
    stub.write_text('#!/bin/sh\n'
                    'for a; do case "$a" in *:/stage:ro) cp "${a%:/stage:ro}"/* "$SEEN" ;; esac; done\n')
    stub.chmod(0o755)
    seen = tmp_path / 'seen'
    seen.mkdir()
    env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ['PATH'],
               SEEN=str(seen), LOAD_MAX='100000')
    r = subprocess.run(['bash', os.path.join(ROOT, 'scripts', script), str(bundle), 'x86_64', str(out)],
                       capture_output=True, text=True, env=env)
    assert r.returncode == 0, r.stdout + r.stderr
    assert (seen / staged).read_text() == gen('--print', staged).stdout


def run_env(flavor=None):
    cmd = [sys.executable, GEN, '--env'] + (['--flavor', flavor] if flavor else [])
    return subprocess.run(cmd, capture_output=True, text=True)


def test_env_gives_each_rpm_flavor_its_image_and_dist():
    flavors = schema()['rpm_flavors']
    assert set(flavors) == {'el', 'suse'}
    dists = set()
    for name, fl in flavors.items():
        r = run_env(name)
        assert r.returncode == 0, r.stderr
        env = dict(l.split('=', 1) for l in r.stdout.splitlines())
        assert env['PKG_RPM_DIST'] == fl['dist']
        assert fl['image'] in env['PKG_RPM_IMAGE']
        dists.add(fl['dist'])
    assert len(dists) == 2  # file names differ per flavor
    assert 'opensuse' in flavors['suse']['image'] and 'suse' in flavors['suse']['dist']
    default = dict(l.split('=', 1) for l in run_env().stdout.splitlines())
    assert default['PKG_RPM_DIST'] == flavors['el']['dist']


def test_env_rejects_unknown_flavor():
    r = run_env('nope')
    assert r.returncode != 0 and 'unknown rpm flavor' in r.stderr
