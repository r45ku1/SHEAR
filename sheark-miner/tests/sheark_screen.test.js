// The miner's live window (quill/screen.js, quill/main.js, quill/config.js).
// A scripted run checks the words. Nothing here hashes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { minerConfig, MinerConfigError, USAGE } from '../quill/config.js';
import { openScreen, plainStatus, terminalKind } from '../quill/screen.js';
import { blockWork, shareFloorTier, shareTopTier, tierWork } from '../../crypto/qr/share_dag.js';
import { pickTier } from '../../sentinel/src/solo.js';

const MAIN = fileURLToPath(new URL('../quill/main.js', import.meta.url));
const tag = encodeClaimTag(randomBytes(48));
const at = { platform: 'linux', env: {}, home: '/home/tester' };
const strip = (s) => String(s).replace(/\x1b\[[0-9;]*m/g, '').replace(/\x07/g, '');
const sameFrames = (s) => s.replace(/[╭╮╰╯╔╗╚╝]/g, '+').replace(/[─═]/g, '-').replace(/[│║]/g, '|');
const visibleLines = (s) => strip(s).split('\n').filter((l) => l.length > 0);

function clockAt(start) {
  let t = start;
  return {
    now: () => new Date(t),
    set(ms) { t = ms; },
    add(ms) { t += ms; },
  };
}

function openAt(columns, extra = {}) {
  const clock = clockAt(Date.parse('2026-12-29T19:00:00.000Z'));
  const screen = openScreen({
    columns,
    rows: extra.rows ?? 40,
    theme: extra.theme ?? 'dark',
    terminal: extra.terminal ?? 'linux',
    plain: extra.plain === true,
    noColor: extra.noColor === true,
    now: clock.now,
  });
  return { screen, clock };
}

test('a scripted run says what the miner knows, and never a hash unit other than Rho/s', () => {
  const { screen, clock } = openAt(120);
  screen.facts({
    version: '11.2.0',
    worker: 'rig-7',
    threads: 4,
    cpus: 8,
    hashMode: 'jit',
    pool: { name: 'pool.example:3334', feeText: '1%' },
    pages: { requested: false, datasetLarge: 0, datasetPlain: 1 },
  });
  let view = screen.text();
  assert.equal(view.includes('not known'), false);
  assert.match(view, /rig-7/);
  assert.equal(view.includes('Speed'), false);
  assert.equal(view.includes('temperature'), false);
  assert.equal(view.includes('H/s'), false);
  assert.equal(view.includes('reward'), false);

  screen.sample(0);
  clock.add(10_000);
  screen.sample(10_000);
  view = screen.text();
  assert.match(view, /1\.0 kRho\/s/);
  assert.match(view, /rig-7/);
  assert.match(view, /large pages off/);
  assert.match(view, /Sentinels decide on blocks/);
  assert.match(view, /The pool passes work and shares/);
  assert.equal(strip(view).split('Sentinels decide on blocks').length - 1, 1);
  assert.equal(view.includes('not known'), false);
  assert.equal(view.includes('pool accepts'), false);
  assert.equal(view.includes('pays'), false);
  assert.equal(view.includes('H/s'), false);

  clock.add(10_000);
  screen.sample(15_000);
  view = screen.text();
  assert.match(strip(view), /500\.0 Rho\/s now/);
  assert.match(view, /750\.0 Rho\/s/);
  assert.equal(strip(view).includes('best'), false);

  screen.event({ type: 'share' });
  clock.add(120_000);
  screen.event({ type: 'share' });
  screen.event({ type: 'refused', reason: 'share_work' });
  screen.event({ type: 'lost' });
  screen.event({ type: 'block', height: 1200, phase: 'committing' });
  view = screen.text();
  assert.match(view, /share accepted/);
  assert.match(view, /share refused: the work was not enough/);
  assert.match(view, /the link was lost/);
  assert.match(view, /BLOCK FOUND!!/);
  assert.match(view, /Sentinels committing your block/);
  assert.equal(view.includes('Committed to the chain'), false);
  assert.equal(view.includes('sent to the pool'), false);
  assert.match(strip(view), /average between shares\s+2m00s/);
  assert.match(strip(view), /accepted\s+2/);
  assert.match(strip(view), /stale \/ refused\s+0 \/ 1/);
  assert.match(strip(view), /found\s+1/);

  const first = screen.place();
  assert.equal(first.includes('\x07'), true);
  const second = screen.place();
  assert.equal(second.includes('\x07'), false);
  assert.equal(second.includes('\x1b[2J'), false);
  assert.equal(second.includes('\x1b[H'), true);
  assert.equal(strip(second).split('BLOCK FOUND!!').length - 1, 1);

  screen.event({ type: 'block-step', height: 1200, phase: 'committed' });
  view = screen.text();
  assert.match(view, /Committed to the chain at height 1,200/);

  screen.event({ type: 'block-step', height: 1200, phase: 'lost', committedHeight: 1201, shareCounts: true });
  view = screen.text();
  assert.match(view, /Another miner's block was committed at height 1,201/);
  assert.match(view, /your share still counts/);
  assert.match(strip(view), /accepted\s+2/);

  clock.add(30_000);
  view = screen.text();
  assert.equal(view.includes('BLOCK FOUND!!'), false);
  assert.match(view, /height 1,200/);
  assert.match(strip(view), /found\s+1/);
});

test('one mad tick is not the best speed', () => {
  const { screen, clock } = openAt(120);
  screen.facts({ worker: 'rig-7', threads: 4, cpus: 4 });
  screen.sample(0);
  for (let i = 1; i <= 9; i += 1) {
    clock.add(1_000);
    screen.sample(0);
  }
  clock.add(1_000);
  screen.sample(35_900);
  let text = strip(screen.text());
  assert.equal(text.includes('best'), false);
  assert.equal(text.includes('35.9 kRho/s now'), false);
  assert.match(text, /3\.6 kRho\/s now/);

  clock.add(50_000);
  screen.sample(35_900);
  text = strip(screen.text());
  assert.equal(text.includes('35.9 kRho/s'), false);
  assert.match(text, /best\s+598\.3 Rho\/s/);
  assert.match(text, /0\.0 Rho\/s now/);

  clock.add(60_000);
  screen.sample(35_900 + 120_000);
  text = strip(screen.text());
  assert.match(text, /best\s+2\.0 kRho\/s/);
  assert.equal(text.includes('35.9 kRho/s'), false);
});

test('the window follows a smaller size, and a narrow window uses a few plain lines', () => {
  const { screen } = openAt(100);
  screen.facts({ version: '11.2.0', worker: 'rig-7', threads: 4, cpus: 8, pool: { name: 'pool.example:3334' } });
  screen.event({ type: 'share' });
  screen.event({ type: 'block', height: 40, phase: 'committing' });
  const full = screen.text();
  assert.match(full, /╭─/);
  assert.match(full, /\x1b\[97m/);
  for (const line of visibleLines(full)) assert.ok(line.length <= 100, line);

  screen.resize(70, 40);
  const compact = screen.text();
  const compactWords = strip(compact);
  assert.equal(compactWords.split('\n').some((line) => line.includes('SHARES') && line.includes('BLOCKS')), false);
  assert.match(compactWords, /SHARES/);
  assert.match(compactWords, /BLOCKS/);
  assert.match(compact, /BLOCK FOUND!!/);
  assert.match(compact, /share accepted/);
  for (const line of visibleLines(compact)) assert.ok(line.length <= 70, line);

  screen.resize(40, 12);
  const narrow = screen.text();
  assert.equal(narrow.includes('Hour'), false);
  assert.equal(narrow.includes('\x1b['), false);
  assert.match(narrow, /BLOCK FOUND!!/);
  assert.match(narrow, /Sentinels committing your block/);
  assert.ok(visibleLines(narrow).length <= 8);
  for (const line of visibleLines(narrow)) assert.ok(line.length <= 40, line);

  const placed = screen.place();
  assert.equal(placed.includes('\x1b[H'), true);
  assert.equal((placed.match(/\x1b\[2J/g) || []).length, 1);
  assert.equal(placed.includes('\x1b[J'), false);
  assert.equal(placed.includes('\x1b[97m'), false);
  const again = screen.place();
  assert.equal(again.includes('\x1b[2J'), false);
  assert.equal(again.includes('\x1b[J'), false);
});

test('dark and light, on each named terminal, say the same words', () => {
  const terminals = ['windows-cmd', 'powershell', 'windows-terminal', 'linux', 'ssh'];
  const words = [];
  for (const terminal of terminals) {
    for (const theme of ['dark', 'light']) {
      const { screen } = openAt(100, { theme, terminal });
      screen.facts({ worker: 'rig-7', threads: 2, cpus: 4, pool: { name: 'pool.example:3334' } });
      screen.event({ type: 'refused', reason: 'share_work' });
      const raw = screen.text();
      const text = strip(raw);
      assert.match(text, /share refused: the work was not enough/);
      assert.match(text, /refused\s+0 \/ 1/);
      if (theme === 'dark') assert.match(raw, /\x1b\[97m/);
      if (theme === 'light') assert.match(raw, /\x1b\[30m/);
      words.push(sameFrames(text));
      if (terminal === 'windows-cmd') {
        assert.equal(text.includes('╭'), false);
        assert.match(text, /\+-/);
      }
    }
  }
  for (const text of words) assert.equal(text, words[0]);
});

test('--plain and NO_COLOR print plain lines and do not redraw', () => {
  for (const extra of [{ plain: true }, { noColor: true }]) {
    const { screen } = openAt(120, extra);
    screen.facts({ worker: 'rig-7', threads: 4, cpus: 8 });
    screen.event({ type: 'share' });
    const raw = screen.place();
    assert.equal(raw.includes('\x1b['), false);
    assert.equal(raw.includes('\x07'), false);
    assert.match(raw, /share accepted/);
    assert.equal(raw.includes('not known'), false);
    assert.equal(raw.includes('H/s'), false);
  }
});

test('a short window keeps the block notice and who decides', () => {
  const { screen } = openAt(100, { rows: 18 });
  screen.facts({ worker: 'rig-7', threads: 4, cpus: 8, pool: { name: 'pool.example:3334' } });
  screen.seenHeight(10);
  screen.event({ type: 'block', height: 11, phase: 'committing' });
  for (let i = 0; i < 12; i += 1) screen.event({ type: 'share' });
  const text = strip(screen.text());
  assert.match(text, /BLOCK FOUND!!/);
  assert.match(text, /Sentinels decide on blocks/);
  assert.match(text, /building height\s+10/);
  assert.ok(visibleLines(screen.text()).length <= 18);
  for (const line of visibleLines(screen.text())) assert.ok(line.length <= 100, line);
});

test('a figure the miner does not have is left out, and temperature is left out until given', () => {
  const { screen } = openAt(100);
  screen.facts({ worker: 'rig-7', threads: 4, cpus: 8 });
  const before = screen.text();
  assert.equal(before.includes('not known'), false);
  assert.equal(before.includes('temperature'), false);
  assert.equal(before.includes('each thread'), false);
  screen.facts({ temperature: '61 C', threadRates: [10.5, 11.0] });
  const after = screen.text();
  assert.match(after, /temperature 61 C/);
  assert.match(after, /10\.5 Rho\/s/);
  assert.match(after, /11\.0 Rho\/s/);
  assert.match(after, /low /);
  assert.match(after, /high /);
});

test('a new tip is counted only when the height changes, and a path or a secret is not shown', () => {
  const { screen } = openAt(100);
  screen.facts({ worker: 'rig-7', pool: { name: '203.0.113.8:3334' } });
  assert.match(screen.text(), /203\.0\.113\.8:3334/);
  assert.equal(screen.text().includes('not known'), false);
  assert.equal(screen.text().includes('new blocks'), false);
  screen.seenHeight(10);
  assert.match(strip(screen.text()), /new blocks\s+0/);
  assert.match(strip(screen.text()), /building height\s+10/);
  screen.seenHeight(10);
  assert.match(strip(screen.text()), /new blocks\s+0/);
  assert.match(strip(screen.text()), /building height\s+10/);
  screen.seenHeight(11);
  assert.match(strip(screen.text()), /new blocks\s+1/);
  assert.match(strip(screen.text()), /building height\s+11/);

  screen.event({ type: 'refused', reason: 'see /home/ada/secret.json for the cause' });
  const shown = screen.text();
  assert.equal(shown.includes('/home/ada'), false);
  assert.equal(shown.includes('secret.json'), false);
  assert.match(shown, /share refused/);

  assert.throws(() => screen.facts({ claimKey: 'shc1example' }), /sheark_screen_private/);
  assert.throws(() => screen.facts({ machineAddress: '203.0.113.9' }), /sheark_screen_private/);
  assert.doesNotThrow(() => screen.facts({ worker: 'shc1example' }));
  assert.equal(screen.text().toLowerCase().includes('shc1'), false);
});

test('Ctrl+C puts the cursor back and prints a plain summary', () => {
  const { screen } = openAt(100);
  screen.facts({ worker: 'rig-7', threads: 4, cpus: 8, version: '11.2.0' });
  screen.event({ type: 'share' });
  screen.event({ type: 'block', height: 9, phase: 'committing' });
  const back = screen.restore();
  assert.match(back, /\x1b\[\?25h/);
  const summary = screen.summary();
  assert.equal(summary.includes('\x1b['), false);
  assert.match(summary, /stopped/);
  assert.match(summary, /accepted 1/);
  assert.match(summary, /found 1/);
  assert.match(summary, /rig-7/);
  assert.equal(summary.includes('H/s'), false);
});

test('the plain minute line uses Rho/s', () => {
  const solo = plainStatus({ rate: 12.5, shares: 3, blocks: 1, refused: 0, tip: 10 });
  assert.match(solo, /12\.5 Rho\/s/);
  assert.match(solo, /3 shares/);
  assert.match(solo, /1 block/);
  assert.match(solo, /tip 10/);
  assert.equal(solo.includes('hashes a second'), false);
  assert.equal(solo.includes('H/s'), false);
  const none = plainStatus({ rate: 0, shares: 0, blocks: 0, refused: 0, tip: null });
  assert.match(none, /none: no node answers/);
  const pool = plainStatus({ rate: 1500, accepted: 2, stale: 1, refused: 0 });
  assert.match(pool, /1\.5 kRho\/s/);
  assert.match(pool, /2 shares taken/);
  assert.match(pool, /1 too late/);
  assert.equal(pool.includes('H/s'), false);
});

test('shear-k accepts --plain and refuses a value on it', () => {
  const base = ['--network', 'regtest', '--claim-key', tag, '--pool', 'pool.example:3334'];
  assert.equal(minerConfig(base, at).plain, false);
  assert.equal(minerConfig([...base, '--plain'], at).plain, true);
  assert.throws(() => minerConfig([...base, '--plain=1'], at), (e) => e instanceof MinerConfigError && /--plain takes no value/.test(e.message));
  assert.match(USAGE, /--plain/);
  assert.equal(USAGE.includes('H/s'), false);
  const help = spawnSync(process.execPath, [MAIN, '--help'], { encoding: 'utf8', timeout: 30_000 });
  assert.equal(help.status, 0);
  assert.match(help.stdout, /--plain/);
  const readme = readFileSync(fileURLToPath(new URL('../pack/quill/README.txt', import.meta.url)), 'utf8');
  assert.match(readme, /--plain/);
  assert.match(readme, /next block is being built on yours/);
});

test('forty-eight threads stay on one short line', () => {
  const { screen } = openAt(100);
  const rates = Array.from({ length: 48 }, (_, i) => 100 + i);
  screen.facts({ worker: 'rig-7', threads: 48, cpus: 48, threadRates: rates, hashMode: 'jit-full' });
  const text = strip(screen.text());
  assert.match(text, /low 100\.0 Rho\/s/);
  assert.match(text, /middle 123\.0 Rho\/s/);
  assert.match(text, /high 147\.0 Rho\/s/);
  assert.ok(text.split('\n').length < 40);
  assert.ok((text.match(/Rho\/s/g) || []).length < 12);
});

test('a regtest window says test chain, and another network does not', () => {
  const { screen } = openAt(120, { rows: 30 });
  screen.facts({ worker: 'show-1', threads: 4, cpus: 8, network: 'regtest' });
  const wide = strip(screen.text());
  assert.match(wide, /test chain/);
  assert.equal(wide.includes('Public Testnet'), false);
  const other = openAt(120, { rows: 30 });
  other.screen.facts({ worker: 'show-1', threads: 4, cpus: 8, network: 'mainnet' });
  assert.equal(strip(other.screen.text()).includes('test chain'), false);
  const narrow = openAt(80, { rows: 25 });
  narrow.screen.facts({ worker: 'show-1', network: 'regtest' });
  assert.match(strip(narrow.screen.text()), /test chain/);
  const mainSrc = readFileSync(MAIN, 'utf8');
  assert.equal((mainSrc.match(/network: config\.network/g) || []).length, 2);
});

test('many found blocks stay inside the window', () => {
  const rows = 30;
  const { screen, clock } = openAt(120, { rows });
  screen.facts({
    version: '11.2.0',
    worker: 'show-1',
    threads: 4,
    cpus: 4,
    network: 'regtest',
    pool: { name: '127.0.0.1:3391', feeText: 'none', reconnects: 0 },
  });
  for (let height = 1; height <= 40; height += 1) {
    const id = randomBytes(48).toString('hex');
    screen.event({ type: 'block', height, phase: 'committing', id });
    screen.event({
      type: 'job',
      prev: id,
      bits: 20 << 16,
      timeMs: String(clock.now().getTime()),
      answerMs: 40,
      height,
    });
    clock.add(1000);
  }
  const raw = screen.text();
  const text = strip(raw);
  const lines = text.split('\n');
  assert.ok(lines.length <= rows, `drew ${lines.length}`);
  assert.match(text, /BLOCK FOUND!!/);
  assert.match(text, /SHARES/);
  assert.match(text, /test chain/);
  assert.match(text, /Sentinels decide on blocks/);
  assert.match(text, /height 40 /);
  assert.equal(text.includes('height 1 '), false);
  const boxes = boxCounts(raw);
  assert.equal(boxes.open, boxes.close);
  assert.equal(boxes.goldOpen, boxes.goldClose);
  for (const line of lines) assert.equal(line.length, 120, `line is ${line.length}`);
});

test('each block line carries its own time and height', () => {
  const { screen, clock } = openAt(120, { rows: 40 });
  const first = randomBytes(48).toString('hex');
  const second = randomBytes(48).toString('hex');
  screen.event({ type: 'block', height: 4, phase: 'committing', id: first });
  screen.event({ type: 'job', prev: first, bits: 20 << 16, timeMs: String(clock.now().getTime()), height: 4 });
  clock.add(5000);
  screen.event({ type: 'block', height: 5, phase: 'committing', id: second });
  screen.event({ type: 'job', prev: second, bits: 20 << 16, timeMs: String(clock.now().getTime()), height: 5 });
  const lines = strip(screen.text()).split('\n');
  const own = (height, clockText) => lines.find((line) => line.includes(`height ${height}`) && line.includes('being built on yours') && line.includes(clockText));
  assert.ok(own(4, '19:00:00'));
  assert.ok(own(5, '19:00:05'));
  assert.notEqual(own(4, '19:00:00'), own(5, '19:00:05'));
  const bare = openAt(120, { rows: 40 });
  bare.screen.event({ type: 'block', phase: 'committing', id: randomBytes(48).toString('hex') });
  assert.equal(strip(bare.screen.text()).includes('height ?'), false);
  assert.match(strip(bare.screen.text()), /19:00:00/);
});

test('a redraw fills the window and writes nothing past the frame', () => {
  const rows = 30;
  const { screen } = openAt(120, { rows });
  screen.facts({ worker: 'show-1', threads: 4, cpus: 4, pool: { name: '127.0.0.1:3391', feeText: 'none' } });
  const raw = screen.place();
  assert.equal(raw.endsWith('\n'), false);
  assert.equal(raw.includes('\x1b[J'), false);
  assert.equal(raw.includes('\x1b[2J'), false);
  const body = raw.replace(/^\x1b\[\?25l\x1b\[H/, '');
  const painted = body.split('\n');
  assert.equal(painted.length, rows);
  const text = strip(raw).replace(/\x1b\[K/g, '').split('\n');
  const footer = text.findIndex((line) => line.includes('Sentinels decide on blocks'));
  assert.ok(footer >= 0 && footer < rows - 1);
  assert.ok(text.slice(footer + 1).every((line) => line.trim() === ''));
});

test('bits and speed show difficulty and the expected time', () => {
  const { screen, clock } = openAt(120);
  const bits = 20 << 16;
  const jobAt = Date.parse('2026-12-29T19:00:00.000Z') - 12_000;
  screen.facts({ worker: 'rig-7', threads: 4, cpus: 8, pool: { name: 'pool.example:3334' } });
  screen.event({ type: 'job', bits, timeMs: String(jobAt), answerMs: 40 });
  let text = strip(screen.text());
  const work = blockWork(bits);
  assert.equal(work, 1048576n);
  assert.match(text, /block difficulty\s+1\.0 M/);
  assert.equal(text.includes(String(work)), false);
  assert.match(text, /answer time\s+40 ms/);
  assert.match(text, /job age\s+12s/);
  assert.equal(text.includes('share difficulty'), false);
  assert.equal(text.includes('not known'), false);
  screen.sample(0);
  clock.add(10_000);
  screen.sample(10_000);
  text = strip(screen.text());
  const rate = 1000;
  const tier = pickTier({ floor: shareFloorTier(bits), top: shareTopTier(bits), hashesPerSec: rate });
  const share = tierWork(tier);
  assert.equal(share, 1048576n);
  assert.match(text, /share difficulty\s+1\.0 M/);
  assert.equal(text.includes(String(share)), false);
  const big = openAt(120);
  big.screen.facts({ worker: 'rig-7', threads: 4, cpus: 8 });
  big.screen.event({ type: 'job', bits: 25 << 16, timeMs: String(jobAt), confirm: false });
  const bigText = strip(big.screen.text());
  assert.equal(blockWork(25 << 16), 33554432n);
  assert.match(bigText, /block difficulty\s+33\.6 M/);
  const round = openAt(120);
  const roundBits = 1786056;
  round.screen.facts({ worker: 'rig-7', threads: 4, cpus: 8 });
  round.screen.event({ type: 'job', bits: roundBits, timeMs: String(jobAt), confirm: false });
  assert.equal(blockWork(roundBits), 159950665n);
  assert.match(strip(round.screen.text()), /block difficulty\s+160\.0 M/);
  assert.match(text, /17m28s/);
  assert.equal(/next, on average\s+55m/.test(text), false);
});

test('the next job prev confirms this miner block and no other', () => {
  const ours = randomBytes(48).toString('hex');
  const other = randomBytes(48).toString('hex');
  const { screen } = openAt(120);
  screen.event({ type: 'block', height: 12, phase: 'committing', id: ours });
  screen.event({ type: 'job', prev: ours });
  let text = strip(screen.text());
  assert.match(text, /Committed to the chain: the next block is being built on yours/);
  assert.equal(text.includes("Another miner's block"), false);

  const second = openAt(120);
  second.screen.event({ type: 'block', height: 12, phase: 'committing', id: ours });
  second.screen.event({ type: 'job', prev: other });
  text = strip(second.screen.text());
  assert.match(text, /BLOCK FOUND!!/);
  assert.match(text, /Sentinels committing your block/);
  assert.match(text, /sent, not confirmed here/);
  assert.equal(text.includes('Committed to the chain'), false);
  assert.equal(text.includes("Another miner's block"), false);
  second.clock.add(180_000);
  text = strip(second.screen.text());
  assert.equal(text.includes('BLOCK FOUND!!'), false);
  assert.match(text, /sent, not confirmed here/);
});

test('a lost link before the next job stays at committing', () => {
  const { screen } = openAt(120);
  screen.event({ type: 'block', height: 12, phase: 'committing', id: randomBytes(48).toString('hex') });
  screen.event({ type: 'lost' });
  const text = strip(screen.text());
  assert.match(text, /Sentinels committing your block/);
  assert.match(text, /the link was lost/);
  assert.equal(text.includes('sent, not confirmed here'), false);
  assert.equal(text.includes('Committed to the chain'), false);
});

test('two blocks found close together are judged apart', () => {
  const { screen } = openAt(120);
  const first = randomBytes(48).toString('hex');
  const second = randomBytes(48).toString('hex');
  screen.event({ type: 'block', height: 12, phase: 'committing', id: first });
  screen.event({ type: 'block', height: 13, phase: 'committing', id: second });
  screen.event({ type: 'job', prev: second });
  const text = strip(screen.text());
  assert.match(text, /height 12/);
  assert.match(text, /height 13/);
  assert.match(text, /sent, not confirmed here/);
  assert.equal(text.split('being built on yours').length - 1, 2);
  assert.equal(text.includes("Another miner's block"), false);
  const framed = text.split('\n');
  const eventsAt = framed.findIndex((line) => line.includes('EVENTS'));
  assert.ok(eventsAt >= 0);
  assert.equal(framed.slice(0, eventsAt).filter((line) => line.includes('being built on yours')).length, 1);
  assert.equal(framed.slice(eventsAt).filter((line) => line.includes('being built on yours')).length, 1);
});

test('a block notice is bright, and the same words are on a light window', () => {
  const { screen } = openAt(120);
  screen.facts({ worker: 'rig-7', pool: { name: 'pool.example:3334' } });
  screen.event({ type: 'block', height: 3, phase: 'committing' });
  const raw = screen.text();
  assert.match(raw, /\x1b\[1;93mBLOCK FOUND!!/);
  assert.match(raw, /Sentinels committing your block/);
  assert.match(raw, /\x1b\[97m/);
  const light = openAt(120, { theme: 'light' });
  light.screen.facts({ worker: 'rig-7', pool: { name: 'pool.example:3334' } });
  light.screen.event({ type: 'block', height: 3, phase: 'committing' });
  const lightRaw = light.screen.text();
  assert.match(lightRaw, /\x1b\[38;5;136mBLOCK FOUND!!/);
  assert.match(lightRaw, /\x1b\[30m/);
  assert.equal(strip(raw), strip(lightRaw));
  const cmd = openAt(80, { terminal: 'windows-cmd' });
  cmd.screen.event({ type: 'block', height: 3, phase: 'committing' });
  const cmdText = strip(cmd.screen.text());
  assert.match(cmdText, /BLOCK FOUND!!/);
  assert.equal(cmdText.includes('╔'), false);
  assert.match(cmdText, /\+={3,}\+/);
  assert.match(cmdText, /\* \* \*   BLOCK FOUND!!   \* \* \*/);
  assert.equal(cmdText.includes('★'), false);
  assert.match(strip(raw), /★ ★ ★   BLOCK FOUND!!   ★ ★ ★/);
});

test('the drawn window uses box frames, a 60-mark hour, and side by side sections', () => {
  const { screen, clock } = openAt(80);
  const perThread = 394;
  const threads = 48;
  const rate = perThread * threads;
  screen.facts({
    version: '11.2.0',
    worker: 'rig-7',
    threads,
    cpus: threads,
    processor: 'AMD EPYC',
    hashMode: 'jit-full',
    threadRates: Array.from({ length: threads }, () => perThread),
    pool: { name: 'pool.example:3334', feeText: '1%', reconnects: 0 },
    pages: { requested: true, datasetLarge: 1, datasetPlain: 0 },
    memoryUsed: '420 MiB',
    temperature: '61 C',
  });
  screen.sample(0);
  for (let i = 1; i <= 60; i += 1) {
    clock.add(60_000);
    screen.sample(rate * 60 * i);
  }
  const text = strip(screen.text());
  const lines = text.split('\n');
  assert.ok(lines.every((line) => line.length === 80), lines.find((line) => line.length !== 80));
  const versionLine = lines.find((line) => line.includes('v11.2.0'));
  assert.match(versionLine, /^│ v11\.2\.0/);
  assert.match(versionLine, / │$/);
  assert.match(text, /╭─ SHEARK MINER/);
  assert.match(text, /╭─ SPEED/);
  assert.match(text, /v11\.2\.0/);
  assert.match(text, /18\.9 kRho\/s now/);
  assert.match(text, /48 threads/);
  assert.match(text, /per thread\s+low 394\.0 Rho\/s\s+middle 394\.0 Rho\/s\s+high 394\.0 Rho\/s/);
  const graph = lines.find((line) => line.includes('last hour'));
  assert.ok(graph);
  assert.equal((graph.match(/[▁▂▃▄▅▆▇█]/g) || []).length, 60);
  assert.ok(lines.some((line) => line.includes('SHARES') && line.includes('BLOCKS')));
  assert.match(text, /fast mode \(jit-full\)/);
  assert.match(text, /large pages on/);
  assert.equal(text.includes('not known'), false);
  assert.equal(text.includes('H/s'), false);
  const raw = screen.text();
  assert.match(raw, /\x1b\[1;92m/);
  assert.match(raw, /\x1b\[96m/);
  assert.equal(raw.includes('\x1b[2J'), false);
  assert.equal(raw.includes('\x1b[J'), false);
  const light = openAt(80, { theme: 'light' });
  light.screen.facts({ worker: 'rig-7', threads, cpus: threads, hashMode: 'jit-full' });
  light.screen.sample(0);
  light.clock.add(60_000);
  light.screen.sample(rate * 60);
  assert.equal(strip(light.screen.text()).includes('╭─ SPEED'), true);
  assert.match(light.screen.text(), /\x1b\[30m/);
  assert.equal(strip(screen.text()).includes('fast mode (jit-full)'), strip(light.screen.text()).includes('fast mode (jit-full)'));

  const cmd = openAt(80, { terminal: 'windows-cmd' });
  cmd.screen.facts({ worker: 'rig-7', threads, cpus: threads, hashMode: 'jit-full' });
  cmd.screen.sample(0);
  cmd.clock.add(60_000);
  cmd.screen.sample(rate * 60);
  const cmdText = strip(cmd.screen.text());
  assert.match(cmdText, /\+- SPEED/);
  assert.equal(cmdText.includes('╭'), false);

  screen.resize(70, 40);
  const stacked = strip(screen.text()).split('\n');
  assert.equal(stacked.some((line) => line.includes('SHARES') && line.includes('BLOCKS')), false);
  assert.ok(stacked.some((line) => line.includes('SHARES')));
  assert.ok(stacked.some((line) => line.includes('BLOCKS')));
  assert.ok(stacked.every((line) => line.length === 70));
});

test('a Windows console without Windows Terminal uses plain frames', () => {
  assert.equal(terminalKind('linux', {}), 'linux');
  assert.equal(terminalKind('win32', {}), 'windows-cmd');
  assert.equal(terminalKind('win32', { WT_SESSION: '1' }), 'windows-terminal');
  assert.equal(terminalKind('win32', { TERM_PROGRAM: 'vscode' }), 'windows-terminal');
});

function fillRig(columns, rows) {
  const { screen, clock } = openAt(columns, { rows });
  const perThread = 394;
  const threads = 48;
  const rate = perThread * threads;
  screen.facts({
    version: '11.2.0',
    worker: 'rig-7',
    threads,
    cpus: threads,
    processor: 'AMD EPYC',
    hashMode: 'jit-full',
    threadRates: Array.from({ length: threads }, () => perThread),
    pool: { name: 'pool.example:3334', feeText: '1%', reconnects: 0, linkedSince: new Date(clock.now().getTime()) },
    pages: { requested: true, datasetLarge: 1, datasetPlain: 0 },
    memoryUsed: '420 MiB',
    temperature: '61 C',
  });
  screen.seenHeight(8988);
  screen.sample(0);
  for (let i = 1; i <= 60; i += 1) {
    clock.add(60_000);
    screen.sample(rate * 60 * i);
  }
  screen.event({ type: 'share' });
  clock.add(31_000);
  screen.event({ type: 'share' });
  clock.add(60_000);
  screen.event({ type: 'share' });
  const id = randomBytes(48).toString('hex');
  const bits = 20 << 16;
  screen.event({ type: 'block', height: 8988, phase: 'committing', id });
  screen.event({
    type: 'job',
    prev: id,
    bits,
    timeMs: String(clock.now().getTime()),
    answerMs: 40,
    height: 8988,
  });
  clock.add(31_000);
  return screen;
}

function boxCounts(raw) {
  const s = strip(raw);
  let open = 0;
  let close = 0;
  let goldOpen = 0;
  let goldClose = 0;
  let depth = 0;
  let gold = 0;
  for (const line of s.split('\n')) {
    const opens = (line.match(/╭/g) || []).length;
    const closes = (line.match(/╰/g) || []).length;
    const gopens = (line.match(/╔/g) || []).length;
    const gcloses = (line.match(/╚/g) || []).length;
    const bar = line.includes('│') || line.includes('║');
    if (bar && depth === 0 && gold === 0 && opens === 0 && gopens === 0) {
      throw new Error('a line sits outside a box');
    }
    open += opens;
    close += closes;
    goldOpen += gopens;
    goldClose += gcloses;
    depth += opens - closes;
    gold += gopens - gcloses;
    if (depth < 0 || gold < 0) throw new Error('a box closes before it opens');
  }
  if (depth !== 0 || gold !== 0) throw new Error(`a box stays open (${depth} round, ${gold} gold)`);
  return { open, close, goldOpen, goldClose };
}

test('each window size fits whole boxes, and a narrow line keeps its words', () => {
  const sizes = [[200, 60], [120, 30], [100, 40], [80, 28], [80, 25], [78, 28], [78, 24], [70, 40], [59, 20], [40, 12]];
  const problems = [];
  for (const [columns, rows] of sizes) {
    const screen = fillRig(columns, rows);
    const raw = screen.text();
    const text = strip(raw);
    const lines = text.split('\n');
    const framed = columns >= 60 && rows >= 24;
    try {
      const boxes = boxCounts(raw);
      assert.equal(raw.includes('\x1b[2J'), false);
      assert.equal(raw.includes('\x1b[J'), false);
      assert.ok(lines.length <= rows, `drew ${lines.length}`);
      for (const line of lines) assert.ok(line.length <= columns, `line is ${line.length}`);
      assert.equal(boxes.open, boxes.close, `round boxes ${boxes.open} open and ${boxes.close} closed`);
      assert.equal(boxes.goldOpen, boxes.goldClose, `gold boxes ${boxes.goldOpen} open and ${boxes.goldClose} closed`);
      if (framed) {
        for (const line of lines) assert.equal(line.length, columns, `line is ${line.length}`);
        assert.match(text, /SPEED/);
        assert.match(text, /SHARES/);
        assert.match(text, /BLOCKS/);
        assert.match(text, /Sentinels decide on blocks/);
        const tokens = text.replace(/[╭╮╰╯│╔╗╚╝║─═]/g, ' ').split(/\s+/).filter(Boolean);
        for (const word of ['being', 'built', 'yours', '394.0', 'Rho/s']) {
          assert.ok(tokens.includes(word), `${word} missing`);
        }
        assert.equal(tokens.includes('Rho'), false);
        assert.equal(tokens.includes('you'), false);
        if (columns >= 78 && rows >= 28) {
          assert.match(text, /48 of 48 threads/);
          assert.match(text, /large pages on/);
        }
        const jammed = lines.find((line) => /large pages on running/.test(line));
        assert.equal(jammed, undefined, 'large pages and the running time need a space between them');
      } else {
        assert.equal(raw.includes('\x1b['), false);
        assert.ok(lines.length <= 8);
      }
    } catch (err) {
      problems.push(`${columns}x${rows}: ${err.message}`);
    }
  }
  assert.equal(problems.length, 0, problems.join('\n'));
});

test('a resize clears the old frame once, and a found block stays whole', () => {
  const { screen } = openAt(100, { rows: 40 });
  screen.facts({
    version: '11.2.0',
    worker: 'rig-7',
    threads: 48,
    cpus: 48,
    processor: 'AMD EPYC',
    hashMode: 'jit-full',
    pool: { name: 'pool.example:3334' },
  });
  screen.event({ type: 'block', height: 8988, phase: 'committing' });
  const first = screen.place();
  assert.equal(first.includes('\x1b[2J'), false);
  assert.equal(first.includes('\x1b[J'), false);
  screen.resize(100, 40);
  const same = screen.place();
  assert.equal(same.includes('\x1b[2J'), false);
  screen.resize(78, 24);
  const next = screen.place();
  assert.equal((next.match(/\x1b\[2J/g) || []).length, 1);
  assert.equal(next.includes('\x1b[J'), false);
  const steady = screen.place();
  assert.equal(steady.includes('\x1b[2J'), false);
  assert.equal(steady.includes('\x1b[J'), false);
  const raw = screen.text();
  assert.equal(raw.includes('\x1b[2J'), false);
  assert.equal(raw.includes('\x1b[J'), false);
  const text = strip(raw);
  const lines = text.split('\n');
  const boxes = boxCounts(raw);
  assert.match(text, /BLOCK FOUND!!/);
  assert.match(text, /SHARES/);
  assert.match(text, /BLOCKS/);
  assert.ok(lines.length <= 24, `drew ${lines.length}`);
  for (const line of lines) assert.equal(line.length, 78, `line is ${line.length}`);
  assert.equal(boxes.open, boxes.close, `round boxes ${boxes.open} open and ${boxes.close} closed`);
  assert.equal(boxes.goldOpen, boxes.goldClose, `gold boxes ${boxes.goldOpen} open and ${boxes.goldClose} closed`);
  assert.ok(boxes.goldOpen >= 1);
});
