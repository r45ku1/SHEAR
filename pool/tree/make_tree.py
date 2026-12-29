#!/usr/bin/env python3
"""Make the pool's own tree from one commit of this repository.

    python3 pool/tree/make_tree.py <commit> <out-folder>

The repository holds the whole of the node's release with the pool inside it. What is tested as
the pool, rehearsed, deployed and published as the pool is the tree this script makes: the pool's
folder whole, the files of the release the pool runs or reads (pool/tree/TREE.json, "paths"), and
the pool's own root files (pool/tree/root/, put at the root). Every byte comes from the commit
named, never from the working folder, so the same commit gives the same tree.

Beside the tree it writes <out-folder>.sums: the commit, then one line a file (sha256, mode, path),
sorted by path. Two runs on one commit give the same .sums.

It stops, and leaves no tree, when:
  - a file of the live pool (pool/tree/live-files.txt) is neither in the tree nor named in
    "dropped" with its reason;
  - a file named in "paths" or "dropped" is not as said (missing from the commit, or both taken
    and dropped);
  - a script of the tree imports a file by a relative path that the tree does not hold.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

ROOT_DIR = 'pool/tree/root/'


def git(*args):
    return subprocess.run(['git', *args], check=True, stdout=subprocess.PIPE).stdout


def stop(why):
    sys.stderr.write(f'pool_tree: {why}\n')
    sys.exit(1)


def main():
    if len(sys.argv) != 3:
        stop('usage: make_tree.py <commit> <out-folder>')
    commit = git('rev-parse', '--verify', f'{sys.argv[1]}^{{commit}}').decode().strip()
    out = os.path.abspath(sys.argv[2])
    if os.path.exists(out):
        stop('the out folder is there already')
    # mode, blob and path of every file of the commit
    held = {}
    for rec in git('ls-tree', '-r', '-z', commit).split(b'\0'):
        if not rec:
            continue
        meta, path = rec.split(b'\t', 1)
        mode, kind, blob = meta.decode().split(' ')
        if kind != 'blob':
            stop(f'not a file: {path.decode()}')
        held[path.decode()] = (mode, blob)

    def read(path):
        return git('cat-file', 'blob', held[path][1])

    plan = json.loads(read('pool/tree/TREE.json'))
    live = [l for l in read('pool/tree/live-files.txt').decode().split('\n') if l]
    dropped = plan['dropped']
    tree = {}  # path in the tree -> path in the commit
    for path in held:
        if path.startswith('pool/') and not path.startswith(ROOT_DIR):
            tree[path] = path
    for path in plan['paths']:
        if path not in held:
            stop(f'named in paths, not in the commit: {path}')
        if path.startswith('pool/'):
            stop(f'the pool folder is taken whole, name no file of it: {path}')
        tree[path] = path
    for path in held:
        if path.startswith(ROOT_DIR):
            tree[path[len(ROOT_DIR):]] = path
    # A private test (a name that ends in .private.test.js or _private_test.dart) is never
    # published, so it is never in the tree, by the pool folder or by a named path.
    for path in sorted(tree):
        if path.lower().endswith(('.private.test.js', '_private_test.dart')):
            stop(f'a private test is never in the tree: {tree[path]}')
    for path, why in dropped.items():
        if not isinstance(why, str) or len(why) < 12:
            stop(f'dropped with no reason: {path}')
        if path in tree:
            stop(f'both taken and dropped: {path}')
    for path in live:
        if path not in tree and path not in dropped:
            stop(f'a file of the live pool is neither taken nor named as dropped: {path}')
    for path in dropped:
        if path not in live:
            stop(f'named as dropped, and no file of the live pool: {path}')

    # every relative import of a script resolves inside the tree
    # (A statement of the script itself: an import or export at the start of a line, with the
    # lines it runs over, or an import(...) of a path written out. Text inside a string of a
    # test, which starts no line, is not one.)
    asked = re.compile(r'''(?:^(?:import|export)\b[^;'"]*?|\bimport\s*\(\s*)(['"])(\.{1,2}/[^'"\n]+)\1''', re.M)
    for path, src in sorted(tree.items()):
        if not path.endswith(('.js', '.mjs')):
            continue
        text = read(src).decode('utf-8', 'replace')
        for m in asked.finditer(text):
            # (Written inside a string of its line, as a test's text has it, it is no statement.)
            before = text[text.rfind('\n', 0, m.start()) + 1:m.start()]
            if any(before.count(q) % 2 for q in '\'"`'):
                continue
            want = os.path.normpath(os.path.join(os.path.dirname(path), m.group(2))).replace('\\', '/')
            if want not in tree:
                stop(f'{path} imports {m.group(2)}, which the tree does not hold ({want})')

    sums = [f'commit {commit}']
    os.makedirs(out)
    try:
        for path in sorted(tree):
            mode, _ = held[tree[path]]
            data = read(tree[path])
            full = os.path.join(out, *path.split('/'))
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, 'wb') as f:
                f.write(data)
            os.chmod(full, 0o755 if mode == '100755' else 0o644)
            sums.append(f'{hashlib.sha256(data).hexdigest()}  {mode}  {path}')
        with open(out + '.sums', 'w', encoding='utf-8', newline='\n') as f:
            f.write('\n'.join(sums) + '\n')
    except BaseException:
        shutil.rmtree(out, ignore_errors=True)
        raise
    print(f'pool_tree: {len(tree)} files from {commit}')


main()
