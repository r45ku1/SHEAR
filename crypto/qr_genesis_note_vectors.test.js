// The genesis note vector (crypto/vectors/qr_genesis_note.json) says what crypto/qr says now.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { VECTOR_FILE, qrGenesisNoteVectors } from "./vectors/qr_genesis_note.mjs";

test("the file is what the chain library gives", () => {
  assert.deepEqual(JSON.parse(fs.readFileSync(VECTOR_FILE, "utf8")), qrGenesisNoteVectors());
});

test("the testnet allocation is 144,000 SHE and mainnet has none", () => {
  const v = qrGenesisNoteVectors();
  assert.equal(v.testnet.value, "14400000000000000");
  assert.equal(v.mainnet.value, "0");
  for (const c of v.cases) assert.equal(c.mainnetNote, null);
});
