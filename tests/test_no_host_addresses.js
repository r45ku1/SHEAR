/**
 * No real host address in the repo (Raskul, 3 Nov 2026: "Mask now, history later", then the
 * host address rule).
 * - The one public host kept by address for mainnet (shear-netcup) is listed once, in
 *   config/public_hosts.json. Their addresses may appear where wallets or nodes need them to
 *   connect, and in tests of that public list. That file is the only exemption.
 * - Every other host is named by alias, never by address. Tests use loopback, documentation
 *   ranges or the alias.
 * Every tracked text and code file is read (.md .txt .html .js .mjs .cjs .dart .json .service
 * .sh, and the wallet's native runners .kt .cc .cpp .h .swift). Any public IPv4 address, in
 * dotted, Markdown-escaped, HTML-entity or dash (ip-a-b-c-d, a-b-c-d.sslip.io) form, and any
 * global IPv6 address outside the documentation range, fails unless it is a listed public host.
 * Findings name file and line only; the value is never printed. The reader is
 * tests/host_addresses.js.
 * Not addresses: a dotted version right after "jdk-" or "OpenJDK ", and a dotted run longer than
 * four parts (a version such as 1.2.3.4.5).
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {
  root, PUBLIC_HOSTS_FILE, PUBLIC_ALIASES, publicHostAddresses, hostAddressLines,
  homePathLines, PLACEHOLDER_ACCOUNTS,
} from './host_addresses.js';

export const SCANNED = /\.(md|txt|html|js|mjs|cjs|dart|json|service|sh|kt|cc|cpp|h|swift)$/i;

export function trackedScannedFiles() {
  return execFileSync('git', ['ls-files', '-z'], { cwd: root, encoding: 'utf8' })
    .split('\0').filter((f) => SCANNED.test(f) && f !== PUBLIC_HOSTS_FILE);
}

/** The quoted dotted addresses in the wallet's refusal set (wallet/lib/shear_read_sync.dart). */
function walletRefusedAddresses() {
  const src = fs.readFileSync(path.join(root, 'wallet/lib/shear_read_sync.dart'), 'utf8');
  const body = src.match(/const kRefusedPublicNodeIps = <String>\{([^}]*)\}/);
  assert.ok(body, 'wallet/lib/shear_read_sync.dart keeps kRefusedPublicNodeIps');
  return new Set([...body[1].matchAll(/'([^']+)'/g)].map((m) => m[1]));
}

describe('no real host address in the repo', () => {
  const pub = [8, 8, 4, 4].join('.');

  it('the reader flags a public address in every spelling and passes reserved ranges and versions', () => {
    assert.deepEqual(hostAddressLines(`ok\nssh root@${pub} "x"\n`), [2]);
    assert.deepEqual(hostAddressLines(`a ${pub}:30303 b`), [1]);
    assert.deepEqual(hostAddressLines(`ssh root@${pub.replaceAll('.', '\\.')}`), [1]);
    assert.deepEqual(hostAddressLines(`h ${pub.replaceAll('.', '&#46;')} h`), [1]);
    assert.deepEqual(hostAddressLines(`ip-${pub.replaceAll('.', '-')}.example`), [1]);
    assert.deepEqual(hostAddressLines(`${pub.replaceAll('.', '-')}.sslip.io`), [1]);
    assert.deepEqual(hostAddressLines(`wait...${pub}`), [1]);
    assert.deepEqual(hostAddressLines(`end of sentence.${pub}`), [1]);
    assert.deepEqual(hostAddressLines(['2a01', '4f8', 'c0c', '1234', '', '1'].join(':')), [1]);
    for (const quiet of ['127.0.0.1:18332', '0.0.0.0', '10.1.2.3', '192.168.0.9', '172.20.1.1',
      '192.0.2.7', '198.51.100.7', '203.0.113.7', '224.0.0.1', 'jdk-17.0.12.7-hotspot',
      'OpenJDK 17.0.12.7', 'v1.2.3.4.5', '1.2.3.400', '2001:db8::1', '::1', 'fe80::1',
      'global unicast is 2000::/3', 'date 2026-11-03-12', 'sha 3a5f:9c', '1-2-3-4 items']) {
      assert.deepEqual(hostAddressLines(quiet), [], quiet);
    }
  });

  it('a listed public host passes; the same address unlisted fails', () => {
    assert.deepEqual(hostAddressLines(`seed ${pub}:30303`, new Set([pub])), []);
    assert.deepEqual(hostAddressLines(`seed ${pub}:30303`, new Set()), [1]);
  });

  it('the allow-list names only the one public host, once, with a stated reason', () => {
    const text = fs.readFileSync(path.join(root, PUBLIC_HOSTS_FILE), 'utf8');
    const list = JSON.parse(text);
    assert.match(String(list._comment), /[Pp]ublic on purpose/);
    assert.deepEqual(list.hosts.map((h) => h.alias).sort(), PUBLIC_ALIASES);
    const addrs = publicHostAddresses(text);
    assert.equal(addrs.size, 1);
    assert.equal(list.hosts[0].name, 'pool.shear.digital', 'the seed is also found by its name');
    for (const a of addrs) assert.deepEqual(hostAddressLines(a), [1], `${PUBLIC_HOSTS_FILE} holds a public address`);
    assert.throws(() => publicHostAddresses(JSON.stringify({ hosts: [{ alias: 'devnet-core', address: pub }] })));
  });

  it('the wallet refuses exactly the listed public hosts as an own node', () => {
    assert.deepEqual([...walletRefusedAddresses()].sort(), [...publicHostAddresses()].sort());
  });

  it('text, page and code files are all scanned, and the allow-list itself is not', () => {
    const files = trackedScannedFiles();
    for (const re of [/\.md$/, /\.txt$/, /\.html$/, /\.js$/, /\.dart$/, /\.json$/, /\.service$/, /\.sh$/]) {
      assert.ok(files.some((f) => re.test(f)), `scanned ${re}`);
    }
    assert.equal(files.includes(PUBLIC_HOSTS_FILE), false);
  });

  it('every tracked file names hosts by alias; only the listed public hosts appear by address', () => {
    const allowed = publicHostAddresses();
    const found = [];
    for (const f of trackedScannedFiles()) {
      let text;
      try { text = fs.readFileSync(path.join(root, f), 'utf8'); } catch { continue; }
      for (const ln of hostAddressLines(text, allowed)) found.push(`${f}:${ln} <IP>`);
    }
    assert.deepEqual(found, [], `host addresses (use the host alias, or list a public host in ${PUBLIC_HOSTS_FILE}):\n${found.join('\n')}`);
  });
});

describe('no CI host scratch path in a tracked file (r46b WH46b-7; no machine paths)', () => {
  // Built at run time so this file names no such path itself.
  const scratch = ['', 'root', 'claude-'].join('/');
  const RUNNER = /\.(ps1|yml|yaml|toml|rs|py)$/i;

  it('every tracked text, code and runner file is free of the CI scratch tree', () => {
    const extra = execFileSync('git', ['ls-files', '-z'], { cwd: root, encoding: 'utf8' })
      .split('\0').filter((f) => RUNNER.test(f));
    const found = [];
    for (const f of [...trackedScannedFiles(), ...extra]) {
      let text;
      try { text = fs.readFileSync(path.join(root, f), 'utf8'); } catch { continue; }
      text.split('\n').forEach((line, i) => { if (line.includes(scratch)) found.push(`${f}:${i + 1}`); });
    }
    assert.deepEqual(found, [], `a tracked file names the CI host's scratch tree (use a neutral path such as /home/user/build):\n${found.join('\n')}`);
  });
});

describe('no home-directory path naming a real account (Raskul 3 Nov: internal paths are never public)', () => {
  it('the reader flags a named account in every home-path form and passes placeholders', () => {
    // The fixture account is built at run time so this file holds no home path itself.
    const acct = ['j', 'doe'].join('');
    const bs = String.fromCharCode(92);
    for (const bad of [
      `from the Mac (\`/Users/${acct}/shear\`)`,
      `dist = "/mnt/c/Users/${acct}/shear-testnet/dist"`,
      `set SRC=C:${bs}Users${bs}${acct}${bs}shear-testnet`,
      `cd C:/Users/${acct}/shear-testnet`,
      `cp unit /home/${acct}/.config/x`,
    ]) assert.deepEqual(homePathLines(bad), [1], bad);
    for (const ok of [
      '/Users/tester/shear', '/home/ubuntu/shear', `C:${bs}Users${bs}<you>${bs}shear`, '/mnt/c/Users/<you>/x',
      '$HOME/src/shear', `%USERPROFILE%${bs}shear`, '`<laptop-repo>`',
    ]) assert.deepEqual(homePathLines(ok), [], ok);
    assert.equal(PLACEHOLDER_ACCOUNTS.has(acct), false);
  });

  it('every tracked file uses a placeholder or alias, never a real account home path', () => {
    const found = [];
    for (const f of trackedScannedFiles()) {
      let text;
      try { text = fs.readFileSync(path.join(root, f), 'utf8'); } catch { continue; }
      for (const ln of homePathLines(text)) found.push(`${f}:${ln} <home path>`);
    }
    assert.deepEqual(found, [], `home paths naming an account (use <laptop-repo>, $HOME or a placeholder):\n${found.join('\n')}`);
  });
});

describe('no machine of ours is named (C-1250 P3-2: a public tree names no laptop, no work box and no box path)', () => {
  // The words are built at run time so this file holds none of them itself.
  const windowsName = new RegExp(`${['DESK', 'TOP'].join('')}-[A-Z0-9]{5,}`);
  const workBox = new RegExp(`\\b${['Co', 'S'].join('')} (box|host)\\b`);
  const boxPath = new RegExp(`(^|[\\s"'\`(=])/${['work', 'space'].join('')}/`);
  const namedLines = (text) => text.split(/\r?\n/).flatMap((l, i) => (windowsName.test(l) || workBox.test(l) || boxPath.test(l) ? [i + 1] : []));

  it('the reader flags a Windows machine name, the work box and a box path', () => {
    const pc = `${['DESK', 'TOP'].join('')}-AB12CD3`;
    for (const bad of [`real runs only on ${pc};`, `not on the ${['Co', 'S'].join('')} box or a laptop`, `cd /${['work', 'space'].join('')}/repo`]) assert.deepEqual(namedLines(bad), [1], bad);
    for (const ok of ['the host named in SHEAR_E2E_WINDOWS_HOST', 'a coordination host', 'the desktop wallet', 'packages/workspace/index.js']) assert.deepEqual(namedLines(ok), [], ok);
  });

  it('no tracked file names one', () => {
    const found = [];
    for (const f of trackedScannedFiles()) {
      let text;
      try { text = fs.readFileSync(path.join(root, f), 'utf8'); } catch { continue; }
      for (const ln of namedLines(text)) found.push(`${f}:${ln}`);
    }
    assert.deepEqual(found, [], `a machine of ours is named (name the host by a setting, or say what kind of host it is):\n${found.join('\n')}`);
  });
});
