// Shared vector: the genesis allocation note as its holder sees it. For a few test seeds and
// one of each wallet's pay codes (the main code, and a private code), the note the chain builds
// for that code on the public testnet (crypto/qr/block.js genesisAllocation): its commitment,
// value, rho and r. A wallet rebuilds the same note from its own code and knows the genesis
// commitment as its own by it. Mainnet has no allocation: the same codes give no note there.
// Checked by crypto/qr_genesis_note_vectors.test.js and wallet/test/qr_genesis_note_own_test.dart.
// Run it to write the file again after a change: node crypto/vectors/qr_genesis_note.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { genesisAllocation, genesisAllocRho } from "../qr/block.js";
import { QR_NETWORKS } from "../qr/params.js";
import { spendSecret, nullifierKey, diversifier, ownerTag, nullifier } from "../qr/note.js";
import { deliveryKeys } from "../qr/note_seal.js";
import { encodePayCode } from "../qr/pay_code.js";

const hex = (b) => Buffer.from(b).toString("hex");
// A private code of slot k is delivery slot k with the address of index 2^31 + k.
const PRIVATE_BASE = 0x80000000;

export function qrGenesisNoteVectors() {
  const testnet = QR_NETWORKS.testnet.name;
  const mainnet = QR_NETWORKS.mainnet.name;
  const cases = [[0x11, 0], [0x22, 0], [0x33, 3]].map(([fill, slot]) => {
    const seed = Buffer.alloc(32, fill);
    const nk = nullifierKey(spendSecret(seed));
    const d = diversifier(seed, slot === 0 ? 0 : PRIVATE_BASE + slot);
    const k = deliveryKeys(seed, slot);
    const text = encodePayCode({ addr: ownerTag(nk, d), d, xPublic: k.xPublic, hqcPublic: k.hqcPublic });
    const note = genesisAllocation({ name: testnet, genesisPay: text });
    return {
      seed: hex(seed), slot, value: note.value.toString(), cm: hex(note.cm), rho: hex(note.rho), r: hex(note.r),
      nf: hex(nullifier(nk, note.rho)), d: hex(d),
      mainnetNote: genesisAllocation({ name: mainnet, genesisPay: text }) === null ? null : "a note",
    };
  });
  return {
    about: "The genesis allocation note for a wallet's own pay code: made by crypto/vectors/qr_genesis_note.mjs from crypto/qr/block.js, checked by crypto/qr_genesis_note_vectors.test.js and wallet/test/qr_genesis_note_own_test.dart.",
    testnet: { name: testnet, value: genesisAllocRho(testnet).toString() },
    mainnet: { name: mainnet, value: genesisAllocRho(mainnet).toString() },
    cases,
  };
}

export const VECTOR_FILE = path.join(path.dirname(fileURLToPath(import.meta.url)), "qr_genesis_note.json");

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  fs.writeFileSync(VECTOR_FILE, `${JSON.stringify(qrGenesisNoteVectors(), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), VECTOR_FILE)}`);
}
