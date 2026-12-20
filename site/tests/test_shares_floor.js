// The shares-per-round floor (owner rulings 21 Nov 2026): the measured proof sizes in site/tests/fixtures/measured-sizes.json
// are a floor the design must always meet. This gate recomputes shares per round at the 1 MB floor block with the
// same arithmetic as the MEASURED-figures pack (section 3): room = block - 1,000 B header - 300 B DAG data; a typical
// block carries 18 payments of the {2, 8} input-class mix with its 10% upgrade; the rest is 8-slot claims, eight
// shares each.
//
// Lane round on 704cc861 (Supply P2-5, owner ruling A): the floor includes the estimated dummy-gadget cost. The gate
// adds the fixture's worst case (up to 128 bytes) to every padded send and to the claim, which gives 536 shares quiet
// and 432 typical, so the paper states "at least 530" and "at least 430", says the figures include that estimate and
// are updated from measurement once the gadget exists, only upward. The 1.5 MB and 2 MB rows are recomputed with the
// same worst case and stay "projected, not yet measured". A larger claim size in the JSON fails the floor (planted).
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const read = (rel) => fs.readFileSync(path.join(here, '..', rel), 'utf8').replace(/\r\n/g, '\n');
// The JSON names internal review packs, so it is a test fixture and never deployed with the paper.
const sizes = JSON.parse(read('tests/fixtures/measured-sizes.json'));
const paperMd = read('whitepaper/whitepaper.md');
const paper = read('whitepaper/index.html');

/** The owner's floor at 1 MB, with the dummy-gadget estimate included: shares a round credits, quiet and typical. */
const FLOOR = { quiet: 530, typical: 430 };

/** The sizes the gate uses: every padded send and the claim carry the gadget's worst-case extra bytes. */
function worstCase(s) {
  const extra = s.dummy_gadget_extra_bytes.max;
  const out = JSON.parse(JSON.stringify(s));
  for (const k of s.dummy_gadget_extra_bytes.applies_to || []) {
    const [group, field] = k.split('.');
    out[group][field] += extra;
  }
  return out;
}

/** Bytes of one payment: the input-class mix of sends, times the transactions a payment takes. */
const paymentBytes = (s) => s.payment_mix.tx_per_payment * (s.payment_mix.class2 * s.send_bytes.class2 + s.payment_mix.class8 * s.send_bytes.class8);

/** Shares a round credits in a block of `blockBytes` carrying `payments` payments; the rest is 8-slot claims. */
function sharesPerRound(s, blockBytes, payments) {
  const room = blockBytes - s.block.header_bytes - s.block.dag_bytes - payments * paymentBytes(s);
  const claims = Math.floor(room / s.claim_bytes.bytes);
  return claims * s.claim_bytes.slots;
}

/** The floor at 1 MB, quiet and typical, on the worst-case sizes. */
function floorOf(s) {
  const w = worstCase(s);
  const quiet = sharesPerRound(w, w.block.floor_bytes, 0);
  const typical = sharesPerRound(w, w.block.floor_bytes, w.block.typical_payments);
  return { quiet, typical, holds: quiet >= FLOOR.quiet && typical >= FLOOR.typical };
}

/** "about N" for a projected figure: rounded to the nearest ten, with a thousands comma. */
const about = (n) => `about ${(Math.round(n / 10) * 10).toLocaleString('en-US')}`;

/** The shares table's rows in whitepaper.md, by block size. */
function mdRows() {
  const rows = new Map();
  for (const m of paperMd.matchAll(/^\| (1 MB|1\.5 MB|2 MB) ([^|]*)\|([^\n]*)\|$/gm)) {
    rows.set(m[1], [`${m[1]} ${m[2].trim()}`.trim(), ...m[3].split('|').map((c) => c.trim())]);
  }
  return rows;
}

/** The same rows on the page. */
function pageRows() {
  const rows = new Map();
  for (const m of paper.matchAll(/<tr><td>((1 MB|1\.5 MB|2 MB)[^<]*)<\/td>((?:<td>[^<]*<\/td>)+)<\/tr>/g)) {
    rows.set(m[2], [m[1], ...[...m[3].matchAll(/<td>([^<]*)<\/td>/g)].map((x) => x[1])]);
  }
  return rows;
}

/** "Up to" before a shares figure: the paper states a floor, never a ceiling on shares. */
const UP_TO_SHARES = /\bup to (?:about |at least )?[\d,.]+[^.;|<]{0,40}?\b(?:shares?|(?:a|per) round)\b/i;

/** The paper's sentence on the gadget estimate in the floor. */
// C-1015/C-1018: whitepaper 3.3.2 calls the rows sample block sizes, not limits; the gadget and only-upward rule stay.
const GADGET_SENTENCE = /These figures are examples of how many claims fit, not the block size limits\. [^\n]*? They include the estimated cost of the dummy-input gadget, up to 128 bytes per proof, and are updated from measurement once the gadget exists, only upward;/;

describe('shares-per-round floor from the measured sizes', () => {
  it('measured-sizes.json carries the measured sizes and timings with their pack names as sources', () => {
    assert.deepEqual(Object.keys(sizes.sources).sort(), ['COST-measure-507c0821', 'MEASURED-figures-b61c1d97']);
    assert.deepEqual(sizes.spend.map((x) => [x.inputs, x.bytes, x.tag]), [[1, 6564, 'M'], [2, 7781, 'M'], [8, 14571, 'M']]);
    for (const [k, v] of Object.entries(sizes)) {
      if (k === 'about' || k === 'sources') continue;
      for (const e of Array.isArray(v) ? v : [v]) assert.ok(Object.keys(sizes.sources).some((p) => String(e.source).startsWith(p)), `${k}: a pack name as source`);
    }
    assert.equal(sizes.claim_bytes.slots, 8, 'a claim covers eight slots');
    assert.equal(sizes.block.floor_bytes, 1_000_000, 'the floor block is 1 MB');
    // The payment size the pack states is the mix the JSON carries, to the byte.
    assert.ok(Math.abs(paymentBytes(sizes) - sizes.payment_mix.bytes_per_payment) < 1, `payment ${paymentBytes(sizes)} B`);
  });

  it('the fixture carries the dummy-gadget worst case, an estimate, applied to every padded send and to the claim', () => {
    const g = sizes.dummy_gadget_extra_bytes;
    assert.equal(g.max, 128, 'up to 128 bytes per proof');
    assert.equal(g.tag, 'E', 'an estimate until the gadget is measured');
    assert.deepEqual(g.applies_to, ['send_bytes.class2', 'send_bytes.class8', 'claim_bytes.bytes']);
    const w = worstCase(sizes);
    assert.deepEqual([w.send_bytes.class2, w.send_bytes.class8, w.claim_bytes.bytes], [8399 + 128, 15189 + 128, 14579 + 128]);
  });

  it('at 1 MB, with the gadget estimate, a quiet round credits at least 530 shares and a typical one (18 payments) at least 430', () => {
    const f = floorOf(sizes);
    assert.ok(f.quiet >= FLOOR.quiet, `quiet ${f.quiet}`);
    assert.ok(f.typical >= FLOOR.typical, `typical ${f.typical}`);
    assert.equal(f.holds, true);
    // Worst case: 67 claims (536 shares) quiet, 54 claims (432 shares) beside 18 payments.
    assert.deepEqual([f.quiet, f.typical], [536, 432]);
    // Without the estimate the measured proofs alone give 544 / 440; the floor is set by the worst case, never by them.
    const bare = { quiet: sharesPerRound(sizes, 1_000_000, 0), typical: sharesPerRound(sizes, 1_000_000, 18) };
    assert.deepEqual([bare.quiet, bare.typical], [544, 440]);
    assert.ok(f.quiet < bare.quiet && f.typical < bare.typical, 'the gadget estimate lowers the floor');
  });

  it('planted: a larger claim size in the JSON fails the floor', () => {
    const planted = JSON.parse(JSON.stringify(sizes));
    planted.claim_bytes.bytes = 16000;
    assert.equal(floorOf(planted).holds, false, 'a 16,000 B claim');
    const lean = JSON.parse(JSON.stringify(sizes));
    lean.claim_bytes.bytes += 400;
    assert.equal(floorOf(lean).holds, false, 'a claim 400 B larger');
    // Supply P2-5: a gate without the estimate would compute a different, higher floor than the one the paper states.
    const noGadget = JSON.parse(JSON.stringify(sizes));
    noGadget.dummy_gadget_extra_bytes.applies_to = [];
    assert.deepEqual([floorOf(noGadget).quiet, floorOf(noGadget).typical], [544, 440], 'the bare measured floor');
    assert.notDeepEqual([floorOf(noGadget).quiet, floorOf(noGadget).typical], [floorOf(sizes).quiet, floorOf(sizes).typical], 'the gate applies the estimate');
  });

  it('the paper never says "up to" a shares figure', () => {
    for (const planted of ['up to 540 shares', 'up to 440 shares a round', 'up to about 1,090 shares', 'up to 990 per round', 'carries up to 544 of them, shares']) {
      assert.match(planted, UP_TO_SHARES, planted);
    }
    for (const fine of ['up to eight of the sender\'s notes', 'estimated to add up to 128 bytes until the real circuit is measured', 'the dummy-input gadget, up to 128 bytes per proof']) {
      assert.doesNotMatch(fine, UP_TO_SHARES, fine);
    }
    assert.doesNotMatch(paperMd, UP_TO_SHARES, 'whitepaper.md');
    assert.doesNotMatch(paper.replace(/<[^>]+>/g, ' '), UP_TO_SHARES, 'page');
  });
});

describe('the block size limit as the paper states it (C-1021)', () => {
  it('both statements of the limit name the floor, the growth and the cap that crypto/qr/params.js holds', async () => {
    const { SIZE_FLOOR_BYTES, SIZE_GROWTH, MAX_FRESH_BLOCK_BYTES } = await import('../../crypto/qr/params.js');
    const MiB = 1024 * 1024;
    const floor = SIZE_FLOOR_BYTES / MiB;
    const cap = MAX_FRESH_BLOCK_BYTES / MiB;
    assert.equal(SIZE_GROWTH, 2, 'the paper says twice');
    const rule = `size limit is twice the median size of recent blocks, where the median is counted as at least ${floor} MiB, and it is capped at ${cap} MiB, so the limit is never below ${floor * SIZE_GROWTH} MiB and never above ${cap} MiB.`;
    for (const [where, text] of [['whitepaper.md', paperMd], ['page', paper.replace(/<[^>]+>/g, '')]]) {
      assert.ok(text.includes(`A block's ${rule}`), `${where}: section 2`);
      assert.ok(text.includes(`The block ${rule}`), `${where}: section 5`);
    }
    // A planted change of any figure is caught.
    for (const planted of ['never below 2 MiB', 'at least 4 MiB', 'capped at 32 MiB']) {
      assert.equal(paperMd.replace(/never below 12 MiB|at least 6 MiB|capped at 48 MiB/, planted).includes(`The block ${rule}`) && paperMd.replace(/never below 12 MiB|at least 6 MiB|capped at 48 MiB/g, planted).includes(`A block's ${rule}`), false, planted);
    }
  });
});
