/**
 * Host address reader shared by the address checks (Raskul, 3 Nov 2026, host address rule).
 * The four public hosts kept for mainnet (shear-pool, p2p-a, p2p-b, p2p-c) are listed once, in
 * config/public_hosts.json, the only exemption. Every other host is named by alias.
 * A finding is a line number; the address itself is never returned or printed.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
export const PUBLIC_HOSTS_FILE = 'config/public_hosts.json';
export const PUBLIC_ALIASES = ['p2p-a', 'p2p-b', 'p2p-c', 'shear-pool'];
const VERSION_BEFORE = [/jdk-$/i, /OpenJDK $/];

/** The public host addresses, read from the one allow-list file. Throws on any other alias. */
export function publicHostAddresses(text = fs.readFileSync(path.join(root, PUBLIC_HOSTS_FILE), 'utf8')) {
  const list = JSON.parse(text);
  const out = new Set();
  for (const h of list.hosts || []) {
    if (!PUBLIC_ALIASES.includes(String(h.alias))) throw new Error(`not a public host alias: ${h.alias}`);
    out.add(String(h.address));
  }
  return out;
}

function reserved([a, b, c]) {
  return a === 127 || a === 0 || a === 10
    || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168)
    || (a === 169 && b === 254) || (a === 100 && b >= 64 && b <= 127)
    || (a === 192 && b === 0 && c === 2) || (a === 198 && b === 51 && c === 100)
    || (a === 203 && b === 0 && c === 113) || (a === 198 && (b === 18 || b === 19))
    || a >= 224;
}

/** The line with every alternate spelling of a dot turned into a plain dot. */
function plainDots(line) {
  return line
    .replace(/&#0*46;|&#x0*2e;|&period;/gi, '.')
    .replace(/\\\./g, '.')
    .replace(/\bip-(\d{1,3})-(\d{1,3})-(\d{1,3})-(\d{1,3})\b/gi, '$1.$2.$3.$4')
    .replace(/\b(\d{1,3})-(\d{1,3})-(\d{1,3})-(\d{1,3})(?=\.(?:sslip|nip|xip)\.io\b)/gi, '$1.$2.$3.$4');
}

/** A global IPv6 address (in 2000::/3) outside the documentation range. */
const IPV6 = /(?<![0-9a-f:])([23][0-9a-f]{3}(?::[0-9a-f]{0,4}){2,7})(?![0-9a-f:])/gi;

function ipv6Hit(line) {
  for (const v6 of line.matchAll(IPV6)) {
    const a = v6[1].toLowerCase();
    if (a.endsWith('::')) continue; // a prefix (2000::/3), not an address
    if ((a.match(/:/g) || []).length < 3 && !a.includes('::')) continue;
    if (a.startsWith('2001:db8:') || a.startsWith('2001:0db8:')) continue;
    return true;
  }
  return false;
}

/** Line numbers (1-based) of every address in `text` that is not in `allowed`. */
export function hostAddressLines(text, allowed = new Set()) {
  const out = [];
  String(text).split('\n').forEach((raw, i) => {
    const line = plainDots(raw);
    const re = /\d+\.\d+\.\d+\.\d+/g;
    let m;
    let hit = false;
    while (!hit && (m = re.exec(line))) {
      const before = line.slice(0, m.index);
      const after = line.slice(m.index + m[0].length);
      if (/\d\.$/.test(before) || /^\.\d/.test(after)) continue;
      const o = m[0].split('.').map((x) => (x.length > 3 ? 256 : Number(x)));
      if (o.some((x) => x > 255)) continue;
      if (reserved(o)) continue;
      if (VERSION_BEFORE.some((r) => r.test(before))) continue;
      if (allowed.has(m[0])) continue;
      hit = true;
    }
    if (hit || ipv6Hit(line)) out.push(i + 1);
  });
  return out;
}

/**
 * Home-directory paths that name a real account (Raskul, 3 Nov 2026: internal paths are never
 * public). macOS /Users/<name>, Windows C:\Users\<name> (either slash), WSL /mnt/<d>/Users/<name>
 * and Linux /home/<name>. Generic placeholder accounts used in examples and fixtures pass; any
 * other name fails. Findings name file and line only; the name is never printed.
 */
export const PLACEHOLDER_ACCOUNTS = new Set([
  'a', 'builder', 'me', 'ops', 'root', 'runner', 'tester', 'ubuntu', 'user', 'x', 'you',
]);
const HOME_PATH = /(?:\/Users\/|[A-Za-z]:[\\/]+Users[\\/]+|\/home\/)([A-Za-z][\w.-]*)/g;

/** Line numbers (1-based) of every home path in `text` that names a non-placeholder account. */
export function homePathLines(text) {
  const out = [];
  String(text).split('\n').forEach((line, i) => {
    for (const m of line.matchAll(HOME_PATH)) {
      if (!PLACEHOLDER_ACCOUNTS.has(m[1].toLowerCase())) { out.push(i + 1); break; }
    }
  });
  return out;
}
