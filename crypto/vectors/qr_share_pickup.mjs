// The known answers of share pickup (crypto/qr/share_pickup.js), for the wallet's own code to be
// checked against byte for byte. Every input is fixed. Run it to print the JSON:
//   node crypto/vectors/qr_share_pickup.mjs > crypto/vectors/qr_share_pickup.json
import { fileURLToPath } from 'node:url';
import { shareCommit } from '../qr/dins.js';
import { PICKUP_INDEX, PICKUP_MARK, pickupKeys, encodePickupKey, pickupSession, sealReceipt } from '../qr/share_pickup.js';

const fill = (n, from) => Buffer.from(Array.from({ length: n }, (_, i) => (from + i * 7) & 0xff));

export function pickupVectors() {
  const seed = fill(32, 1);
  const keys = pickupKeys(seed);
  const rand = { key: fill(32, 40), seal: { eph: fill(32, 80), m: fill(16, 120), salt: fill(16, 160) } };
  const session = pickupSession(keys, { rand });
  const claimTag = fill(48, 200);
  const receipts = [0n, 1n, 4294967301n].map((seq, i) => {
    const s = fill(32, 11 + i);
    const commitment = shareCommit(claimTag, s);
    return {
      seq: seq.toString(),
      s: s.toString('hex'),
      commitment: commitment.toString('hex'),
      receipt: sealReceipt({ key: session.key, sid: session.sid, seq, s, commitment }).toString('hex'),
    };
  });
  return {
    note: 'Share pickup known answers (crypto/qr/share_pickup.js). Hex, lower case.',
    seed: seed.toString('hex'),
    index: PICKUP_INDEX,
    mark: PICKUP_MARK.toString('hex'),
    xPublic: keys.xPublic.toString('hex'),
    hqcPublic: keys.hqcPublic.toString('hex'),
    pickupKey: encodePickupKey(keys),
    rand: { key: rand.key.toString('hex'), eph: rand.seal.eph.toString('hex'), m: rand.seal.m.toString('hex'), salt: rand.seal.salt.toString('hex') },
    header: session.header.toString('hex'),
    sid: session.sid.toString('hex'),
    claimTag: claimTag.toString('hex'),
    receipts,
  };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.stdout.write(`${JSON.stringify(pickupVectors(), null, 1)}\n`);
