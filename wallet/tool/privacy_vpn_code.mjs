// The Privacy VPN vortice's code hash and vortice key (as wallet/tool/launchpad_code.mjs does
// for the launchpad): the SHA-384 hash of the vortice's code as the wallet ships it, and the
// vort1 key that names it. Writes wallet/lib/qr/qr_privacy_vpn_code.dart; with --check, writes
// nothing and exits 1 when that file is not what the code makes
// (wallet/test/qr_privacy_vpn_code_test.dart makes the same hash in Dart).
//
// The hash: H(vortCode, id length || id || for each file below, in this order: u16le path
// length || path || u32le length || content), each file's CRLF read as LF.
// Run from the repository: node wallet/tool/privacy_vpn_code.mjs [--check]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { H } from '../../crypto/qr/suite.js';
import { bech32mEncode } from '../../crypto/qr/bech32m.js';

export const PRIVACY_VPN_PROGRAM = 'shear-privacy-vpn-v1';
// The vortice's code: its loopback link to the Shear Privacy VPN app, its tab, its billing and
// its top-up (where the money goes). The wallet file's lock and save (shear_session.dart) are the
// wallet's own code, under the wallet's own review, and are not in this hash.
export const PRIVACY_VPN_FILES = Object.freeze([
  'wallet/lib/qr/qr_privacy_vpn.dart',
  'wallet/lib/qr/qr_privacy_vpn_panel.dart',
  'wallet/lib/qr/qr_privacy_vpn_billing.dart',
  'wallet/lib/qr/qr_privacy_vpn_pay.dart',
]);

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const OUT = path.join(ROOT, 'wallet/lib/qr/qr_privacy_vpn_code.dart');

const lf = (b) => Buffer.from(b.toString('latin1').replace(/\r\n/g, '\n'), 'latin1');

export function privacyVpnCodeHash(root = ROOT) {
  const id = Buffer.from(PRIVACY_VPN_PROGRAM, 'ascii');
  const parts = [Buffer.from([id.length]), id];
  for (const f of PRIVACY_VPN_FILES) {
    const p = Buffer.from(f, 'utf8');
    const content = lf(fs.readFileSync(path.join(root, f)));
    const pl = Buffer.alloc(2);
    pl.writeUInt16LE(p.length);
    const cl = Buffer.alloc(4);
    cl.writeUInt32LE(content.length);
    parts.push(pl, p, cl, content);
  }
  return H('vortCode', Buffer.concat(parts));
}

export function privacyVpnKey(hash) {
  const id = Buffer.from(PRIVACY_VPN_PROGRAM, 'ascii');
  return bech32mEncode('vort', Buffer.concat([Buffer.from([1, id.length]), id, hash]));
}

export function privacyVpnCodeDart(root = ROOT) {
  const hash = privacyVpnCodeHash(root);
  return `// Made by wallet/tool/privacy_vpn_code.mjs from the vortice's code; do not edit by hand.
// test/qr_privacy_vpn_code_test.dart fails when it is not the hash of the files below.

/// The files that make the Privacy VPN vortice's code, in the order they are hashed.
const List<String> kQrPrivacyVpnFiles = [
${PRIVACY_VPN_FILES.map((f) => `  '${f}',`).join('\n')}
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrPrivacyVpnCodeHash = '${hash.toString('hex')}';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = '${privacyVpnKey(hash)}';
`;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const want = privacyVpnCodeDart();
  if (process.argv.includes('--check')) {
    const have = fs.existsSync(OUT) ? fs.readFileSync(OUT, 'utf8').replace(/\r\n/g, '\n') : '';
    if (have !== want) {
      console.error('wallet/lib/qr/qr_privacy_vpn_code.dart is stale: run node wallet/tool/privacy_vpn_code.mjs');
      process.exit(1);
    }
    console.log('privacy vpn code hash up to date');
  } else {
    fs.writeFileSync(OUT, want);
    console.log(`wrote wallet/lib/qr/qr_privacy_vpn_code.dart (${privacyVpnKey(privacyVpnCodeHash())})`);
  }
}
