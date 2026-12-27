// The explorer page, by the round-9 lanes: a found-in time of whole minutes is written as whole
// minutes, and a find in the same minute as the one before is a figure, not the dash of one
// not given; and it says its header-time rule only of blocks made from this pool's
// jobs, since a block made elsewhere carries the time its maker set.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const EXPLORER = join(repo, 'pool/public/explorer.html');
const T = 1_797_811_300_000;
const id = (c) => c.repeat(48);
const found = [
  { id: id('a1'), height: 14, foundAt: T, foundInMs: 0, status: 'pending' },
  { id: id('b2'), height: 13, foundAt: T - 0, foundInMs: 120_000, status: 'pending' },
  { id: id('c3'), height: 12, foundAt: T - 120_000, foundInMs: 90_000, status: 'pending' },
  { id: id('d4'), height: 10, foundAt: T - 210_000, foundInMs: null, status: 'confirmed' },
];
const stats = { ok: true, book: 'shear-regtest-q1', height: 14, hashrate: 5_000_000, poolHashrate: 12_000, miners: 2, workerCount: 3, feeBps: 150, uptimeMs: 1000, lastFoundAt: T, nodesOnline: 1, recentBlocks: found };
const circ = { ok: true, status: 'verified', height: 14, tipHeight: 14, circulating: '0', potEmitted: '0', hashBonusEmitted: '0', lockedShe: '0', lockedReturnAccrued: '0', lockedReturnMinted: '0', burned: '0' };
// The found-in cell of each row, highest first.
const foundInCells = (html) => [...html.matchAll(/<tr>([\s\S]*?)<\/tr>/g)].map((row) => [...row[1].matchAll(/<td>([^<]*)<\/td>/g)].map((m) => m[1])[0]);

test('found_in_whole_minutes_written_so: whole minutes are written as minutes, and a find in the same minute as a figure', async () => {
  const explorer = pageVm(EXPLORER, { answers: { '/api/stats': stats, '/api/explorer/recent': { ok: true, blocks: [] }, '/api/explorer/circulation': circ } });
  await explorer.settle();
  const html = explorer.body('#ex-txs tbody').innerHTML;
  assert.deepEqual(foundInCells(html), ['under 1m', '2m', '1m 30s', '—'], html);
  assert.doesNotMatch(html, /\dm 0s/);
});

test('header_time_rule_of_this_pools_jobs: the explorer says the minute-start header time only of blocks made from this pool\'s jobs', () => {
  const source = readFileSync(EXPLORER, 'utf8');
  const note = source.match(/<p class="label" id="ex-updated-note">([^<]*)<\/p>/)[1];
  assert.match(note, /this pool's jobs/);
  assert.match(note, /start of the minute/);
  assert.match(note, /millisecond after/);
  // A block made elsewhere is not said to be timed so.
  assert.match(note, /made elsewhere[^.]*the time its miner set/);
  assert.doesNotMatch(note, /^A block's header time is/);
});
