#!/usr/bin/env python3
"""build.py <wallet folder> <out folder> <flutter sdk>: compile measure.dart ahead of time, with no screen in it."""
import json, os, re, shutil, subprocess, sys

wallet, out, sdk = (os.path.abspath(p) for p in sys.argv[1:4])
here = os.path.join(wallet, 'tool', 'measure1133')
pkg = os.path.join(out, 'pkg')
if os.path.exists(pkg):
    shutil.rmtree(pkg)
shutil.copytree(os.path.join(wallet, 'lib'), os.path.join(pkg, 'lib'))
os.makedirs(os.path.join(pkg, 'bin'))
shutil.copy(os.path.join(here, 'measure.dart'), os.path.join(pkg, 'bin'))
for f in ('support/qr_test_chain.dart', 'qr_pickup_fakes.dart'):
    to = os.path.join(pkg, 'test', f)
    os.makedirs(os.path.dirname(to), exist_ok=True)
    shutil.copy(os.path.join(wallet, 'test', f), to)


def cut(name, spans):
    path = os.path.join(pkg, 'lib', name)
    s = open(path, encoding='utf8').read()
    for start, end in spans:
        a = s.index(start)
        b = len(s) if end is None else s.index(end, a)
        print(f'CUT {name}: {s.count(chr(10), 0, a) + 1} to {s.count(chr(10), 0, b)}')
        s = s[:a] + s[b:]
    open(path, 'w', encoding='utf8').write(s)


cut('qr/qr_incoming_waiting.dart', [
    ('/// The line directly under the Pending figure on Continuum, in', '/// A Shearview History row for a payment in'),
    ('/// The key of the line on the Continuum screen.', '/// One note for this wallet in a transaction'),
    ("import 'package:flutter/material.dart';", "import '../shear_units.dart';"),
])
cut('qr/qr_miner_stats.dart', [
    ('class QrMinerStats extends StatefulWidget', None),
    ("import 'package:flutter/material.dart';", "import 'qr_worker_tag_rule.dart';"),
])

base = os.path.join(wallet, '.dart_tool')
cfg = json.load(open(os.path.join(base, 'package_config.json')))
own = {'flutter': os.path.join(here, 'shim', 'flutter'), 'flutter_test': os.path.join(here, 'shim', 'flutter_test'), 'shear_wallet': pkg}
for p in cfg['packages']:
    if p['name'] in own:
        p['rootUri'] = 'file://' + own[p['name']]
        p['packageUri'] = 'lib/'
    elif not p['rootUri'].startswith('file:'):
        p['rootUri'] = 'file://' + os.path.normpath(os.path.join(base, p['rootUri']))
conf = os.path.join(out, 'packages.json')
json.dump(cfg, open(conf, 'w'))

dart = os.path.join(sdk, 'bin', 'cache', 'dart-sdk')
dill, exe = os.path.join(out, 'measure.dill'), os.path.join(out, 'measure')
# The product form, as a release build of the app has it.
subprocess.run([f'{dart}/bin/dartaotruntime', f'{dart}/bin/snapshots/gen_kernel_aot.dart.snapshot', '--platform',
                f'{dart}/lib/_internal/vm_platform_product.dill', '--aot', '--tfa', '-Ddart.vm.product=true', '--packages', conf,
                '-o', dill, os.path.join(pkg, 'bin', 'measure.dart')], check=True)
subprocess.run([f'{dart}/bin/utils/gen_snapshot', '--deterministic', '--snapshot-kind=app-aot-elf', f'--elf={exe}.aot', dill], check=True)
# Its own copy of the runtime: the wallet's native library is looked for beside the program.
shutil.copy(f'{dart}/bin/dartaotruntime', os.path.join(out, 'run'))
print('built', os.path.getsize(exe + '.aot'))
