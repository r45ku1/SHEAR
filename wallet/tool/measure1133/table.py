#!/usr/bin/env python3
"""table.py <log>...: every figure of the runs, by wallet and cause: all runs, in ms (or MB where said)."""
import json, sys
rows, wallets, now = {}, [], None
for path in sys.argv[1:]:
    for line in open(path, encoding='utf8'):
        if not line.startswith('M {'):
            continue
        j = json.loads(line[2:])
        if 'hash_us' in j:
            now = j['dir'].split('/')[-1]
            wallets.append(now) if now not in wallets else None
            seen = {}
            rows.setdefault('hash us', {}).setdefault(now, []).append(j['hash_us'])
            continue
        name = j.get('phase') or j.get('piece')
        if name is None or now is None:
            continue
        seen[name] = seen.get(name, 0) + 1
        if name == 'J7 one block':
            name += f' {seen[name]}'
        put = lambda k, v: rows.setdefault(k, {}).setdefault(now, []).append(v)
        if 'piece' in j:
            put(name, j['ms'])
        else:
            put(name + ' | longest', round(j['longest_ms']) if j['longest_ms'] >= 10 else round(j['longest_ms'], 1))
            put(name + ' | wall', round(j['wall_ms']))
            put(name + ' | over 100: n, sum', f"{j['blocks_over_100ms']}, {round(j['over_100ms_sum'])}")
            put(name + ' | peak MB', j['rss_peak_mb'])
            for k in ('file_mb', 'saves', 'claims_wanted', 'claims_made', 'save_landed_ms', 'dispose_back_ms'):
                if k in j:
                    put(f'{name} | {k}', j[k])
for k, v in rows.items():
    print(k)
    for w in wallets:
        if w in v:
            print('   ', w.ljust(16), ' / '.join(str(x) for x in v[w]))
