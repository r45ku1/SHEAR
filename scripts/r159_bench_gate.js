#!/usr/bin/env node
/**
 * R159 bench gate. Reads the frozen measured-sizes fixture and the floor
 * recorded in site/tests/test_shares_floor.js. Does not prove, mine, or
 * write those files. Share math matches that test: gadget worst case on the
 * padded sends and the claim, then room = block − header − DAG − payment
 * bytes, and the rest is 8-slot claims.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const FIXTURE = path.join(root, 'site/tests/fixtures/measured-sizes.json');
const FLOOR_TEST = path.join(root, 'site/tests/test_shares_floor.js');

/** The owner's recorded floor. A lower number in the test file does not loosen this gate. */
const FLOOR_MIN = { quiet: 530, typical: 430 };

export function recordedFloor(source) {
  const m = String(source).match(/const FLOOR = \{ quiet: (\d+), typical: (\d+) \}/);
  if (!m) throw new Error('test_shares_floor.js has no recorded FLOOR');
  const recorded = { quiet: Number(m[1]), typical: Number(m[2]) };
  if (recorded.quiet < FLOOR_MIN.quiet || recorded.typical < FLOOR_MIN.typical) {
    throw new Error(`recorded floor ${recorded.quiet}/${recorded.typical} is below ${FLOOR_MIN.quiet}/${FLOOR_MIN.typical}`);
  }
  return recorded;
}

export function readFixture(text = fs.readFileSync(FIXTURE, 'utf8')) {
  const fixture = JSON.parse(text);
  const block = fixture.block || {};
  if (block.floor_bytes !== 1_000_000) throw new Error('floor block is not 1 MB');
  if (block.header_bytes !== 1000) throw new Error('header is not 1,000 B');
  if (block.dag_bytes !== 300) throw new Error('DAG is not 300 B');
  if (block.typical_payments !== 18) throw new Error('typical block is not 18 payments');
  if (!fixture.claim_bytes || fixture.claim_bytes.slots !== 8) throw new Error('claim is not 8 slots');
  const gadget = fixture.dummy_gadget_extra_bytes;
  if (!gadget || gadget.max !== 128) throw new Error('dummy-gadget worst case is not 128 B');
  return fixture;
}

/** Spend sizes are the padded sends the floor charges; claim size is the claim proof. */
export function measureProofSizes(fixture) {
  const send = fixture.send_bytes || {};
  const claim = fixture.claim_bytes || {};
  const spendClass2 = send.class2;
  const spendClass8 = send.class8;
  const claimBytes = claim.bytes;
  for (const [name, n] of [['class2', spendClass2], ['class8', spendClass8], ['claim', claimBytes]]) {
    if (!Number.isInteger(n) || n <= 0) throw new Error(`measured ${name} proof size is not a positive integer`);
  }
  const rows = Array.isArray(fixture.spend) ? fixture.spend : [];
  if (!rows.some((row) => row && row.tag === 'M' && Number.isInteger(row.bytes) && row.bytes > 0)) {
    throw new Error('fixture has no measured spend proof row');
  }
  return { spendClass2, spendClass8, claimBytes };
}

function paymentBytes(fixture, spendClass2, spendClass8) {
  const mix = fixture.payment_mix;
  return mix.tx_per_payment * (mix.class2 * spendClass2 + mix.class8 * spendClass8);
}

/** Sizes after the fixture's dummy-gadget worst case, which still applies. */
export function worstCaseSizes(fixture, measured) {
  const extra = fixture.dummy_gadget_extra_bytes.max;
  const applies = new Set(fixture.dummy_gadget_extra_bytes.applies_to || []);
  return {
    spendClass2: measured.spendClass2 + (applies.has('send_bytes.class2') ? extra : 0),
    spendClass8: measured.spendClass8 + (applies.has('send_bytes.class8') ? extra : 0),
    claimBytes: measured.claimBytes + (applies.has('claim_bytes.bytes') ? extra : 0),
  };
}

export function sharesAtFloor(fixture, sizes, payments) {
  const block = fixture.block;
  const room = block.floor_bytes - block.header_bytes - block.dag_bytes - payments * paymentBytes(fixture, sizes.spendClass2, sizes.spendClass8);
  const claims = Math.floor(room / sizes.claimBytes);
  return claims * fixture.claim_bytes.slots;
}

/**
 * @param {object} fixture frozen measured-sizes object
 * @param {{spendClass2: number, spendClass8: number, claimBytes: number}} measured pre-gadget proof sizes
 * @param {{quiet: number, typical: number}} floor
 */
export function evaluate(fixture, measured, floor) {
  const worst = worstCaseSizes(fixture, measured);
  const quiet = sharesAtFloor(fixture, worst, 0);
  const typical = sharesAtFloor(fixture, worst, fixture.block.typical_payments);
  const holds = quiet >= floor.quiet && typical >= floor.typical;
  return {
    spendClass2: measured.spendClass2,
    spendClass8: measured.spendClass8,
    claimBytes: measured.claimBytes,
    worst,
    quiet,
    typical,
    floor,
    holds,
  };
}

function argInt(argv, i, flag) {
  const raw = argv[i + 1];
  if (raw === undefined || !/^\d+$/.test(raw)) throw new Error(`${flag} needs a non-negative integer`);
  return Number(raw);
}

export function parseOverrides(argv) {
  const over = {};
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    if (flag === '--claim-bytes') over.claimBytes = argInt(argv, i, flag);
    else if (flag === '--spend-class2') over.spendClass2 = argInt(argv, i, flag);
    else if (flag === '--spend-class8') over.spendClass8 = argInt(argv, i, flag);
    else throw new Error(`unknown argument ${flag}`);
    i += 1;
  }
  return over;
}

export function formatReport(result) {
  return [
    `spend_proof_bytes class2=${result.spendClass2} class8=${result.spendClass8}`,
    `claim_proof_bytes ${result.claimBytes}`,
    `worst_spend_class2 ${result.worst.spendClass2}`,
    `worst_spend_class8 ${result.worst.spendClass8}`,
    `worst_claim_bytes ${result.worst.claimBytes}`,
    `quiet_shares ${result.quiet}`,
    `typical_shares ${result.typical}`,
    `floor_quiet ${result.floor.quiet}`,
    `floor_typical ${result.floor.typical}`,
    `result ${result.holds ? 'pass' : 'fail'}`,
  ].join('\n');
}

export function main(argv = process.argv.slice(2)) {
  try {
    const over = parseOverrides(argv);
    const fixture = readFixture();
    const floor = recordedFloor(fs.readFileSync(FLOOR_TEST, 'utf8'));
    const measured = { ...measureProofSizes(fixture), ...over };
    if (Object.keys(over).length === 0) {
      const barePay = paymentBytes(fixture, measured.spendClass2, measured.spendClass8);
      if (Math.abs(barePay - fixture.payment_mix.bytes_per_payment) >= 1) {
        throw new Error('measured send sizes do not reproduce the fixture payment size');
      }
    }
    const result = evaluate(fixture, measured, floor);
    console.log(formatReport(result));
    if (!result.holds) {
      console.error(`shares per round quiet ${result.quiet} typical ${result.typical} are below the floor ${floor.quiet}/${floor.typical}`);
      return 1;
    }
    return 0;
  } catch (err) {
    console.error(err.message);
    return 2;
  }
}

const invoked = process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;
if (invoked) process.exit(main());
