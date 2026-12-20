// The parameters the owner locked on 11 Dec 2026 after Stop Point 1 (card Q10 and its four
// sub-questions). A change to any of them is a consensus change and needs a new ruling.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { SPEND_PROOF, MAX_FRESH_BLOCK_BYTES, freshBlockBytesOk } from './qr/params.js';
import { GENERATION_NOTES, GENERATIONS } from './qr/tree.js';
import { QTX_INPUTS, QTX_OUTPUTS } from './qr/tx.js';

test('spend proof: Binius64, SHA-384 statement, 128-bit target, zero-knowledge on', () => {
  assert.equal(SPEND_PROOF.system, 'binius64');
  assert.equal(SPEND_PROOF.statementHash, 'sha384');
  assert.equal(SPEND_PROOF.securityBits, 128);
  assert.equal(SPEND_PROOF.zeroKnowledge, true);
  assert.equal(SPEND_PROOF.logInvRate, 3);
  assert.ok(Object.isFrozen(SPEND_PROOF));
});

test('fresh block size is 48 MiB (C-819)', () => {
  assert.equal(MAX_FRESH_BLOCK_BYTES, 48 * 1024 * 1024);
  assert.equal(freshBlockBytesOk(MAX_FRESH_BLOCK_BYTES), true);
  assert.equal(freshBlockBytesOk(0), true);
});

test('attack: a block one byte over the fresh size, or with a size that is not a count, is refused', () => {
  assert.equal(freshBlockBytesOk(MAX_FRESH_BLOCK_BYTES + 1), false);
  assert.equal(freshBlockBytesOk(-1), false);
  assert.equal(freshBlockBytesOk(1.5), false);
  assert.equal(freshBlockBytesOk('16777216'), false);
});

test('a generation is 2^34 notes and the transaction shape is 2 in, 2 out', () => {
  assert.equal(GENERATION_NOTES, 17_179_869_184);
  assert.equal(GENERATIONS, 64);
  assert.equal(QTX_INPUTS, 2);
  assert.equal(QTX_OUTPUTS, 2);
});

// The prover build (C-831 cleanup): the Binius64 pin ships a 96-bit query target as one constant
// and has no 128-bit revision, so the repo carries the pin, a one-line patch and the routing that
// makes every Binius64 crate come from the patched tree. Nothing outside the repo is needed, and
// a build at any other level does not compile. A second patch (C-899) lets the pin's prover
// hold the 48-byte digests of the proof's SHA-384 trees: its buffer pool takes only elements
// whose size is a power of two, and with the patch any other is not pooled.
const PROVER = new URL('./native/qr/binius-spend/', import.meta.url);
const prover = (name) => readFileSync(new URL(name, PROVER), 'utf8');

test('the prover builds Binius64 at the ruled pin and the 128-bit target from the repo alone', () => {
  const cargo = prover('Cargo.toml');
  const deps = [...cargo.matchAll(/^(binius-[a-z0-9-]+) = \{ git = "https:\/\/github\.com\/binius-zk\/binius64", rev = "([0-9a-f]{40})" \}$/gm)];
  assert.ok(deps.length >= 10, 'the Binius64 crates the circuit uses');
  for (const [, name, rev] of deps) assert.equal(rev, SPEND_PROOF.pin, `${name} is at the ruled pin`);
  // Every Binius64 crate of the pin is routed to the patched tree: one left out would be built
  // twice, once at each level.
  const patched = cargo.split('[patch."https://github.com/binius-zk/binius64"]')[1] ?? '';
  const routed = [...patched.matchAll(/^(binius-[a-z0-9-]+) = \{ path = "\.\.\/binius64-s128\/crates\/([a-z0-9-]+)" \}$/gm)];
  // The pin has 24 crates. binius-examples is the one the prover neither depends on nor routes
  // (commit 000f977b17: through it the lock file held two GPL-3.0 crates and a TLS stack).
  assert.equal(routed.length, 23, 'the 23 crates of the pin other than its examples');
  assert.ok(!cargo.includes('binius-examples'), 'the examples crate is not a dependency');
  assert.ok(!prover('Cargo.lock').includes('name = "binius-examples"'));
  for (const [, name, dir] of routed) assert.equal(name, `binius-${dir}`);
  for (const [, name] of deps) assert.ok(routed.some(([, r]) => r === name), `${name} is routed to the patched tree`);
  // The patch is the one constant, and the fetch script takes exactly the ruled pin.
  const patch = prover('binius64-128bit.patch');
  const changed = patch.split('\n').filter((l) => /^[+-][^+-]/.test(l));
  assert.deepEqual(changed, ['-pub const SECURITY_BITS: usize = 96;', `+pub const SECURITY_BITS: usize = ${SPEND_PROOF.securityBits};`]);
  const fetch = prover('fetch-binius64.sh');
  assert.ok(fetch.includes(`PIN=${SPEND_PROOF.pin}\n`), 'the fetch script names the ruled pin');
  assert.ok(fetch.includes('git -C "$DIR" apply "$HERE/binius64-128bit.patch"\n'));
  // The second patch touches the buffer pool alone: the size check out, and an element whose
  // size is not a power of two neither taken from the pool nor given back to it.
  const digest48 = prover('binius64-digest48.patch');
  assert.deepEqual(digest48.split('\n').filter((l) => l.startsWith('+++ ') || l.startsWith('--- ')), ['--- a/crates/alloc/src/buffer_pool.rs', '+++ b/crates/alloc/src/buffer_pool.rs']);
  const code = (sign) => digest48.split('\n').filter((l) => l.startsWith(sign) && !l.startsWith(sign.repeat(3)) && !/^.\s*\/\//.test(l)).map((l) => l.slice(1).trim());
  assert.deepEqual(code('+'), ['if !mem::size_of::<T>().is_power_of_two() || capacity == 0 {', 'if !mem::size_of::<T>().is_power_of_two() || elem_cap == 0 {']);
  assert.deepEqual(code('-'), [
    'assert!(', 'mem::size_of::<T>().is_power_of_two() || mem::size_of::<T>() == 0,', '"element size must be a power of two for byte-size-keyed reuse"', ');',
    'if mem::size_of::<T>() == 0 || capacity == 0 {', 'if mem::size_of::<T>() == 0 || elem_cap == 0 {',
  ]);
  assert.ok(fetch.includes('git -C "$DIR" apply "$HERE/binius64-digest48.patch"\n'));
  // The third patch touches the 128-bit field word alone. The pin compares and interleaves with
  // SSE4.1 PTEST and SSSE3 PSHUFB and asks the CPU nothing first; every shipped x86-64 native
  // holds to the x86-64 baseline (scripts/isa_scan.py), so the patch does both in SSE2.
  const baseline = prover('binius64-baseline.patch');
  assert.deepEqual(baseline.split('\n').filter((l) => l.startsWith('+++ ') || l.startsWith('--- ')), ['--- a/crates/field/src/arch/x86_64/m128.rs', '+++ b/crates/field/src/arch/x86_64/m128.rs']);
  const lines = (sign) => baseline.split('\n').filter((l) => l.startsWith(sign) && !l.startsWith(sign.repeat(3)));
  assert.equal(lines('-').filter((l) => l.includes('_mm_shuffle_epi8(')).length, 6);
  assert.equal(lines('-').filter((l) => l.includes('_mm_test_all_zeros(')).length, 1);
  const above = /_mm_(shuffle_epi8|test_|testz|blend|insert_epi|extract_epi(8|32|64)|min_ep[iu](8|16|32)|max_ep[iu](8|16|32)|cmpeq_epi64|mullo_epi32|clmul|aes|sha)/;
  for (const l of lines('+')) assert.doesNotMatch(l.replace(/\/\/.*$/, ''), above, l);
  assert.ok(fetch.includes('git -C "$DIR" apply "$HERE/binius64-baseline.patch"\n'));
  assert.ok(fetch.includes('git -C "$DIR" apply "$HERE/binius64-baseline.patch"\nsh "$HERE/check-binius64-baseline.sh" "$DIR"\n'), 'the fetch script checks the patch took');
  // The fourth patch touches the number of FRI test queries alone (Owner ruling C-1184). The pin
  // works it out in floating point with the platform's log2; a rule every verifier must agree
  // on then rests on a maths library, and on Windows that library's log2 is above the x86-64
  // baseline. The patch puts a fixed table in its place and refuses any other rate.
  const queries = prover('binius64-queries.patch');
  assert.deepEqual(queries.split('\n').filter((l) => l.startsWith('+++ ') || l.startsWith('--- ')), ['--- a/crates/iop/src/fri/common.rs', '+++ b/crates/iop/src/fri/common.rs']);
  const q = (sign) => queries.split('\n').filter((l) => l.startsWith(sign) && !l.startsWith(sign.repeat(3))).map((l) => l.slice(1).trim());
  assert.deepEqual(q('-'), [
    'let rate = 2.0f64.powi(-(log_inv_rate as i32));',
    'let per_query_err = 0.5 * (1f64 + rate);',
    '(security_bits as f64 / -per_query_err.log2()).ceil() as usize',
  ]);
  const table = q('+').map((l) => /^\((\d+), (\d+)\) => (\d+),$/.exec(l)).filter(Boolean).map(([, bits, rate, n]) => [Number(bits), Number(rate), Number(n)]);
  assert.deepEqual(table, [[128, 1, 309], [128, 2, 189], [128, 3, 155], [128, 4, 141]]);
  // Each count is the least n with ((1 + 2^-rate) / 2)^n <= 2^-bits, in whole numbers:
  // (2^rate + 1)^n * 2^bits <= 2^(n * (rate + 1)). And it is what the pin's own formula gives.
  const least = (bits, rate) => {
    for (let n = 1n; ; n += 1n) if ((2n ** BigInt(rate) + 1n) ** n * 2n ** BigInt(bits) <= 2n ** (n * BigInt(rate + 1))) return Number(n);
  };
  for (const [bits, rate, n] of table) {
    assert.equal(bits, SPEND_PROOF.securityBits);
    assert.equal(n, least(bits, rate), `rate ${rate}`);
    assert.equal(n, Math.ceil(bits / -Math.log2(0.5 * (1 + 2 ** -rate))), `rate ${rate}, the pin's formula`);
  }
  assert.ok(table.some(([, rate]) => rate === SPEND_PROOF.logInvRate), 'the rate the chain proves at is in the table');
  for (const l of q('+')) assert.doesNotMatch(l.replace(/\/\/.*$/, ''), /f64|f32|log2|powi|ceil/, l);
  assert.ok(q('+').includes('_ => panic!("no test query count is fixed for {security_bits} bits at log_inv_rate {log_inv_rate}"),'));
  assert.ok(fetch.includes('git -C "$DIR" apply "$HERE/binius64-queries.patch"\nsh "$HERE/check-binius64-queries.sh" "$DIR"\n'), 'the fetch script checks the patch took');
  // The binary refuses a rate outside the table by name, before any setup.
  assert.ok(prover('src/main.rs').includes('\tif !(1..=4).contains(&log_inv_rate) {\n\t\tbail!("log_inv_rate {log_inv_rate}: no test query count is fixed for this rate");\n\t}\n'));
  assert.equal(fetch.split('git -C "$DIR" apply ').length, 5, 'four patches and no other');
  // The Sentinel pack checks a tree it is handed (offline) for the same four.
  const pack = readFileSync(new URL('../sentinel/pack/build_linux.sh', import.meta.url), 'utf8');
  assert.ok(pack.includes('  sh crypto/native/qr/binius-spend/check-binius64-baseline.sh "${BINIUS_TREE}"\n'));
  assert.ok(pack.includes('  sh crypto/native/qr/binius-spend/check-binius64-queries.sh "${BINIUS_TREE}"\n'));
  // So does the Windows pack: its verifier is built from the same tree.
  const packWin = readFileSync(new URL('../sentinel/pack/build_windows.sh', import.meta.url), 'utf8');
  assert.ok(packWin.includes('  sh crypto/native/qr/binius-spend/check-binius64-baseline.sh "${BINIUS_TREE}"\nelse\n'));
  assert.ok(packWin.includes('  sh crypto/native/qr/binius-spend/check-binius64-queries.sh "${BINIUS_TREE}"\n'));
  // A panic in the middle of a proof zeroes the parsed inputs too: they sit in a guard.
  assert.ok(prover('src/main.rs').includes('let j = Parsed(serde_json::from_slice(&text)?, wipe_value);'));
  // The binary refuses to compile against any other level.
  assert.ok(prover('src/main.rs').includes(`const _: () = assert!(binius_verifier::SECURITY_BITS == ${SPEND_PROOF.securityBits});`));
  // The lock file is in the repo, so the build takes the same versions everywhere.
  assert.ok(prover('Cargo.lock').includes('name = "binius-verifier"'));
});

// Lanes C-1163 item 2 (PA N2). A tree handed to the Sentinel pack offline says nothing of how it
// was patched. The check asks for every line the baseline patch puts in, not only that the
// instructions it takes out are gone: a tree whose field word was changed some other way fails.
test('the baseline check wants every line of the patch in the tree, and none of the old instructions', () => {
  const here = dirname(fileURLToPath(import.meta.url));
  const check = join(here, 'native/qr/binius-spend/check-binius64-baseline.sh');
  const put = readFileSync(join(here, 'native/qr/binius-spend/binius64-baseline.patch'), 'utf8')
    .split('\n').filter((l) => /^\+[^+]/.test(l)).map((l) => l.slice(1));
  assert.equal(put.length, 14);
  const work = join(process.env.QUILL_WORK_DIR ?? here, `.qr-params-baseline-${process.pid}`);
  const run = (lines) => {
    const dir = join(work, 'crates/field/src/arch/x86_64');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'm128.rs'), `${lines.join('\n')}\n`);
    const r = spawnSync('sh', [check, work], { encoding: 'utf8', timeout: 60_000 });
    return { ok: r.status === 0, said: r.stderr };
  };
  try {
    assert.deepEqual(run(['// m128', ...put, '// end']), { ok: true, said: '' });
    for (let i = 0; i < put.length; i++) {
      const r = run(put.filter((_, at) => at !== i));
      assert.equal(r.ok, false, put[i]);
      assert.ok(r.said.includes('the baseline patch is not applied (missing: '), r.said);
    }
    // A line that is nearly the patch's is not the patch's.
    assert.equal(run(put.map((l) => l.replace('== 0xffff', '== 0xfffe'))).ok, false);
    for (const old of ['let x = _mm_shuffle_epi8(a, m);', 'let z = _mm_test_all_zeros(a, b);']) {
      const r = run([...put, old]);
      assert.equal(r.ok, false, old);
      assert.ok(r.said.includes('an instruction above the x86-64 baseline is left'), r.said);
    }
    rmSync(join(work, 'crates'), { recursive: true });
    assert.ok(spawnSync('sh', [check, work], { encoding: 'utf8', timeout: 60_000 }).stderr.includes('no crates/field/src/arch/x86_64/m128.rs'));
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

// Owner ruling C-1184. A tree handed to the Sentinel pack offline is checked for the query
// count patch the same way: every line the patch puts in, and no floating-point log2 left.
test('the query count check wants every line of the patch in the tree, and no floating-point log2', () => {
  const here = dirname(fileURLToPath(import.meta.url));
  const check = join(here, 'native/qr/binius-spend/check-binius64-queries.sh');
  const put = readFileSync(join(here, 'native/qr/binius-spend/binius64-queries.patch'), 'utf8')
    .split('\n').filter((l) => /^\+[^+]/.test(l)).map((l) => l.slice(1));
  assert.ok(put.length >= 6, 'the table, its refusal and its note');
  const work = join(process.env.QUILL_WORK_DIR ?? here, `.qr-params-queries-${process.pid}`);
  const run = (lines) => {
    const dir = join(work, 'crates/iop/src/fri');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'common.rs'), `${lines.join('\n')}\n`);
    const r = spawnSync('sh', [check, work], { encoding: 'utf8', timeout: 60_000 });
    return { ok: r.status === 0, said: r.stderr };
  };
  try {
    assert.deepEqual(run(['// common', ...put, '// end']), { ok: true, said: '' });
    for (let i = 0; i < put.length; i++) {
      const r = run(put.filter((_, at) => at !== i));
      assert.equal(r.ok, false, put[i]);
      assert.ok(r.said.includes('the query count patch is not applied (missing: '), r.said);
    }
    // A count that is nearly the table's is not the table's.
    assert.equal(run(put.map((l) => l.replace('=> 155,', '=> 154,'))).ok, false);
    const left = run([...put, '\t(security_bits as f64 / -per_query_err.log2()).ceil() as usize']);
    assert.equal(left.ok, false);
    assert.ok(left.said.includes('a floating-point log2 is left'), left.said);
    rmSync(join(work, 'crates'), { recursive: true });
    assert.ok(spawnSync('sh', [check, work], { encoding: 'utf8', timeout: 60_000 }).stderr.includes('no crates/iop/src/fri/common.rs'));
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});
