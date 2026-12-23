import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  evaluate,
  measureProofSizes,
  readFixture,
  recordedFloor,
} from '../scripts/r159_bench_gate.js';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const fixturePath = path.join(root, 'site/tests/fixtures/measured-sizes.json');
const floorPath = path.join(root, 'site/tests/test_shares_floor.js');
const workflowPath = path.join(root, '.github/workflows/ci-shape.yml');
const scriptPath = path.join(root, 'scripts/r159_bench_gate.js');

const fixture = readFixture(fs.readFileSync(fixturePath, 'utf8'));
const floor = recordedFloor(fs.readFileSync(floorPath, 'utf8'));
const measured = measureProofSizes(fixture);

describe('R159 bench gate', () => {
  it('the recorded floor stays at least 530 quiet and 430 typical', () => {
    assert.equal(floor.quiet, 530);
    assert.equal(floor.typical, 430);
    assert.equal(recordedFloor('const FLOOR = { quiet: 600, typical: 440 }').quiet, 600);
    assert.throws(() => recordedFloor('const FLOOR = { quiet: 500, typical: 430 }'), /below 530/);
    assert.throws(() => recordedFloor('no floor here'), /no recorded FLOOR/);
  });

  it('measurement rejects a fixture with no measured spend row', () => {
    const copy = structuredClone(fixture);
    copy.spend = [];
    assert.throws(() => measureProofSizes(copy), /no measured spend proof row/);
  });

  it('measured spend and claim sizes pass the untouched floor, and the gadget still lowers both', () => {
    const got = evaluate(fixture, measured, floor);
    assert.equal(got.holds, true);
    assert.ok(got.quiet >= floor.quiet);
    assert.ok(got.typical >= floor.typical);
    const extra = fixture.dummy_gadget_extra_bytes.max;
    assert.equal(got.worst.spendClass2, measured.spendClass2 + extra);
    assert.equal(got.worst.spendClass8, measured.spendClass8 + extra);
    assert.equal(got.worst.claimBytes, measured.claimBytes + extra);
    const noGadget = structuredClone(fixture);
    noGadget.dummy_gadget_extra_bytes.applies_to = [];
    const bare = evaluate(noGadget, measured, floor);
    assert.ok(got.quiet < bare.quiet);
    assert.ok(got.typical < bare.typical);
    const sendsOnly = structuredClone(fixture);
    sendsOnly.dummy_gadget_extra_bytes = {
      ...sendsOnly.dummy_gadget_extra_bytes,
      max: 5000,
      applies_to: ['send_bytes.class2', 'send_bytes.class8'],
    };
    const withSends = evaluate(sendsOnly, measured, floor);
    const sendsOff = structuredClone(sendsOnly);
    sendsOff.dummy_gadget_extra_bytes.applies_to = [];
    const withoutSends = evaluate(sendsOff, measured, floor);
    assert.ok(withSends.typical < withoutSends.typical);
  });

  it('a below-floor claim or spend size fails', () => {
    const claim = evaluate(fixture, { ...measured, claimBytes: measured.claimBytes + 400 }, floor);
    assert.equal(claim.holds, false);
    assert.ok(claim.quiet < floor.quiet || claim.typical < floor.typical);
    const spend = evaluate(fixture, {
      ...measured,
      spendClass2: measured.spendClass2 + 8000,
      spendClass8: measured.spendClass8 + 8000,
    }, floor);
    assert.equal(spend.holds, false);
    assert.ok(spend.quiet < floor.quiet || spend.typical < floor.typical);
  });

  it('the workflow, started by hand, runs this script and no size override', () => {
    const text = fs.readFileSync(workflowPath, 'utf8');
    assert.match(text, /^on:\n(?:.*\n)*?  workflow_dispatch:/m);
    assert.doesNotMatch(text, /^ {2}(push|pull_request|schedule):/m);
    assert.match(text, /^ {6}- run: node scripts\/r159_bench_gate\.js\s*$/m);
    assert.doesNotMatch(text, /r159_bench_gate\.js.*--(claim-bytes|spend-class)/);
  });

  it('the shipped script passes on the measured sizes and fails on a larger claim', () => {
    const run = (args) => spawnSync(process.execPath, [scriptPath, ...args], {
      encoding: 'utf8',
      cwd: root,
      env: process.env,
      timeout: 120_000,
    });
    const ok = run([]);
    assert.equal(ok.status, 0, ok.stderr);
    assert.match(ok.stdout, /^spend_proof_bytes class2=\d+ class8=\d+$/m);
    assert.match(ok.stdout, /^claim_proof_bytes \d+$/m);
    assert.match(ok.stdout, /^quiet_shares \d+$/m);
    assert.match(ok.stdout, /^typical_shares \d+$/m);
    assert.match(ok.stdout, /^result pass$/m);
    const bad = run(['--claim-bytes', String(measured.claimBytes + 400)]);
    assert.notEqual(bad.status, 0);
    assert.match(bad.stdout, /^result fail$/m);
  });
});
