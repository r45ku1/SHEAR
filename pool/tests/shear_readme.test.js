// The pool's README says what the code does: every answer the stats service gives, every
// setting the owner must fix and its exit, the fee as the pool sets it and a miner takes it
// (Owner ruling C-1244 card P5: ShearK-Miner takes a rate up to 2 percent unless its owner
// sets less), what a name's answer holds (card P4: no blocks under a name), the room of the
// miner port as it is, and how far a Sentinel node is trusted (card P3).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');
const readme = read('pool/README.md');
const main = read('pool/src/main.js');

test('the README names every answer the stats service gives', () => {
  for (const path of ['/api/stats', '/api/mempool', '/api/explorer/circulation', '/api/explorer/recent', '/api/explorer/search', '/api/explorer/block', '/api/miner/<tag>', '/api/miner/<tag>/receipts', '/api/mineview/challenge']) {
    assert.ok(readme.includes(`\`${path}`) || readme.includes(` ${path}`), path);
  }
  const http = read('pool/src/shear_http.js');
  for (const m of http.matchAll(/path === '([^']+)'/g)) assert.ok(readme.includes(m[1]), m[1]);
});

test('the README names every setting the owner must fix, and its exit', async () => {
  const { SETTING_REFUSALS } = await import('../src/main.js');
  assert.ok(Array.isArray(SETTING_REFUSALS) && SETTING_REFUSALS.length >= 10, 'SETTING_REFUSALS');
  for (const code of SETTING_REFUSALS) assert.ok(readme.includes(`\`${code}\``), code);
  assert.match(readme, /exits 2/);
  // What the code does not do, the README does not say.
  assert.doesNotMatch(readme, /Without a node, or without a working proof verifier, the process exits 2 and prints `book_unready`/);
});

test('the fee is the pool\'s one rate, and ShearK-Miner takes it up to 2 percent unless told less', () => {
  assert.doesNotMatch(readme, /A share may opt in to a fee/);
  assert.match(readme, /ShearK-Miner takes a pool's rate up to 2 percent/);
  for (const text of [readme, main]) assert.doesNotMatch(text, /--max-fee|opts in share by share/);
});

test('the README gives a name\'s answer as it is, and the miner port\'s room as it is', () => {
  assert.doesNotMatch(readme, /blocksSession|`blocks`, `blocksSession`|the blocks among them/);
  assert.doesNotMatch(readme, /closes one more with no answer|is hung up before its next share is checked|one second each second/);
  assert.match(readme, /quiet longest/);
  assert.match(readme, /waits its turn/);
  // Owner ruling C-1246: turns and room by address, told by the front in PROXY v2, kept in memory.
  assert.match(readme, /230 ms a check/);
  assert.doesNotMatch(readme, /up to 240 ms/);
  assert.match(readme, /PROXY v1/);
  assert.match(readme, /PROXY v2/);
  assert.match(readme, /`SHEAR_STRATUM_PROXY=v1`/);
  assert.match(readme, /never logged or saved/);
  assert.match(readme, /IPv6 address by its \/48/);
  assert.doesNotMatch(readme, /\/64/);
  assert.match(readme, /address that holds the most/);
  // Cards R4-2 to R4-4: quiet is the address's last accepted share; miners keep half the
  // checking time; a job's header time is its minute's start.
  assert.match(readme, /last share the pool took from that address/);
  assert.match(readme, /328 ms a second/);
  assert.match(readme, /one header time/);
  assert.match(readme, /`share_work`/);
  // Every hang-up the port makes is in its list.
  const port = readme.slice(readme.indexOf('A connection is hung up only for'));
  const list = port.slice(0, port.indexOf('\n'));
  for (const why of ['text line after login', 'login line longer', 'more than 16 shares', '`pool_syncing`', '`fee_unopened`', '`fee_unsaved`', 'no job', '`share_work`']) assert.ok(list.includes(why), why);
  // The front holds an address to 64 connections: a farm behind one address raises it there.
  assert.match(readme, /64 connections from one address/);
  // A new connection of ShearK-Miner, which dials once a job, waits a round.
  assert.match(readme, /ShearK-Miner/);
  assert.match(readme, /a new address takes no part of its own/);
  assert.match(readme, /take turns inside it by network block/);
  assert.match(readme, /at most 64 closed connections with shares waiting/);
  assert.match(readme, /An address of the pool's own machine \(a front with no PROXY setting\) is never refused/);
});

test('the README names every line the pool writes, and every one is in the code', () => {
  const src = ['shear_boot.js', 'main.js', 'shear_supply.js', 'shear_share.js'].map((f) => read(`pool/src/${f}`)).join('\n');
  // (Every one the code says, found in the code itself: a new line with no word in the README fails here.)
  const said = new Set([...src.matchAll(/event: '([a-z_]+)'/g)].map((m) => m[1]));
  for (const event of ['listening', 'stats_unsaved', 'block_refused', 'fee_unsaved', 'supply_unstarted', 'hash_fault', 'held_at_stop', 'shares_kept', 'shares_unkept', 'kept_shares_taken', 'kept_shares_unread', 'stats_names_unwritten', 'stats_file', 'kept_shares_aside']) assert.ok(said.has(event), `code: ${event}`);
  for (const event of said) assert.ok(readme.includes(`"event":"${event}"`), `README: ${event}`);
});

test('the README and the pack\'s own say how long a stop may take, and that a made folder keeps no share', async () => {
  const { STOP_HELD_MS } = await import('../src/shear_boot.js');
  assert.equal(STOP_HELD_MS, 60_000);
  const pack = read('pool/pack/README.txt');
  assert.match(readme, /A stop can take up to a minute/);
  assert.match(readme, /Do not kill it before it exits/);
  assert.match(readme, /Without `SHEAR_VERIFY_DIR` the pool works in a folder it makes and removes, and no share is kept from one run to the next/);
  assert.match(pack, /A stop can take up to a minute/);
  assert.match(pack, /no share it holds at a stop is kept for the next\nstart/);
});

test('the README says no worker name is written to the counts file, and that sealed receipts can be counted by who knows a name', () => {
  assert.doesNotMatch(readme, /writes to its file only those with a share taken/);
  assert.doesNotMatch(readme, /for its counts file/);
  assert.match(readme, /keeps 4096 names in memory and writes none of them to its file/);
  assert.match(readme, /whoever knows a worker name can fetch its sealed receipts and so see how many there are/);
  assert.doesNotMatch(readme, /read by the name alone/);
});

test('the README gives how many names the counts hold, and how far back a search by id reaches', async () => {
  const { STATS_MINERS_MAX: STATS_NAMES_MAX } = await import('../src/shear_stats.js');
  assert.ok(Number.isInteger(STATS_NAMES_MAX), 'STATS_NAMES_MAX');
  assert.ok(readme.includes(String(STATS_NAMES_MAX)), `README: ${STATS_NAMES_MAX} names`);
  const { ID_SEARCH_BLOCKS } = await import('../src/shear_http.js');
  assert.ok(Number.isInteger(ID_SEARCH_BLOCKS), 'ID_SEARCH_BLOCKS');
  assert.match(readme, new RegExp(`by \`id\` \\(among the node's last ${ID_SEARCH_BLOCKS} blocks\\)`));
  assert.match(readme, /`to` alone/);
});

test('the pack\'s README names every setting and refusal, and the deps list says what the launcher checks', async () => {
  const txt = read('pool/pack/README.txt');
  const { SETTING_REFUSALS } = await import('../src/main.js');
  for (const code of SETTING_REFUSALS) assert.ok(txt.includes(code), `README.txt: ${code}`);
  assert.match(txt, /SHEAR_STRATUM_PROXY=v1/);
  assert.match(txt, /--own-peer 127\.0\.0\.1/);
  const deps = read('pool/pack/DEPENDENCIES.md');
  assert.doesNotMatch(deps, /checked when the pack is built and again by the launcher at every start/);
  assert.match(deps, /the launcher checks its version/);
});

test('the pack\'s README says how far the Sentinel node is trusted, and that the verifier folder may be left out', () => {
  const txt = read('pool/pack/README.txt').replace(/\s+/g, ' ');
  assert.match(txt, /same machine/);
  assert.match(txt, /same release/);
  assert.match(txt, /--own-peer 127\.0\.0\.1/);
  assert.match(txt, /any process on the machine could take its port or its place/);
  assert.match(txt, /link key/);
  assert.match(txt, /is to come/);
  // SHEAR_VERIFY_DIR is optional: with none the pool makes a temporary folder and removes it.
  const verify = txt.slice(txt.indexOf('SHEAR_VERIFY_DIR=<folder>'), txt.indexOf('SHEAR_STRATUM=3333'));
  assert.doesNotMatch(verify, /needed/);
  assert.match(txt, /Without SHEAR_VERIFY_DIR the pool makes a temporary folder of its own and removes it when it stops/);
  // The stock front sends a PROXY v1 line (Owner card R4-1).
  assert.match(txt, /SHEAR_STRATUM_PROXY=v1 behind the TLS front: read each miner's address from it/);
  assert.match(txt, /with each miner's address in a PROXY v1 line, which the pool holds in memory only and never logs or saves\)/);
});

test('the README says how far the Sentinel node is trusted', () => {
  assert.match(readme, /same machine/);
  assert.match(readme, /does not prove which node answers on its port/);
  assert.match(readme, /link key/);
  // Owner ruling C-1244 card P3: the Sentinel holds the pool's place, named in its settings.
  assert.match(readme, /--own-peer 127\.0\.0\.1/);
  assert.match(readme, /same release/);
  assert.match(readme, /any process on the machine/);
});

test('the README gives ShearK-Miner\'s share interval as the miner has it, and the round-5 rules (round 5)', async () => {
  const { SHARE_EVERY_MS } = await import('../../sentinel/src/solo.js');
  const most = Math.round(SHARE_EVERY_MS / 60_000);
  assert.match(readme, new RegExp(`every ${Math.floor(most / 2)} to ${most} minutes`));
  assert.doesNotMatch(readme, /half hour|a dozen shares/);
  assert.doesNotMatch(read('pool/src/shear_stats.js'), /half hour/);
  // A name or box let go in a minute is read as it stood until the minute ends.
  assert.match(readme, /let go to make room is read as it stood when the minute began until the minute ends/);
  // A share taken after its miner went counts for its address.
  assert.match(readme, /the pool checks them and counts them under its name, and for its address/);
  // The front's room, and the crash and swap settings.
  assert.match(readme, /worker_connections 16384;/);
  assert.match(readme, /LimitCORE=0/);
  assert.match(readme, /counted by its \/48, to one explorer block request a second/);
  // The room order as the code has it: a connection with a share waiting goes last.
  assert.match(readme, /Of addresses with as many seats, the one whose shares taken carried the least work over the last two hours goes/);
  assert.match(readme, /take turns inside it by network block \(an IPv4 \/24, an IPv6 \/48\), and inside a block's turn by address/);
  assert.match(readme, /its connections not logged in past its first two give way as any other's do/);
  // The round-10 rules.
  assert.match(readme, /Figures of a branch the chain has left are `pending` with `branch_left` even while the replay cannot go on/);
  assert.match(readme, /a pool behind its node is `pending` with `pool_behind` before any other reason/);
  assert.match(readme, /for a search, the page then says where to search again for the rest/);
  assert.match(readme, /judged by the proof as it stood at the start of its minute/);
  assert.match(readme, /refused, at its third, only to the next minute's start/);
  assert.match(readme, /of the same name with no share waiting, the oldest/);
  assert.match(readme, /of blocks that hold as many, the one whose youngest came last/);
  assert.doesNotMatch(readme, /else it is refused\. Past that it is refused\./);
  assert.match(readme, /`fee_refused` \(its fee is not one of the pool's rates\)/);
  assert.match(readme, /The blocks and the runs of blocks its node takes are not paced so/);
  assert.match(readme, /None is made ahead while the supply replay is hashing a block on those threads/);
  // The replay's saves.
  assert.match(readme, /The replay goes again from the newest of its saves whose block the chain still holds, not from genesis/);
  assert.match(readme, /so a reorg of up to 8 blocks replays at most 16 again/);
  // The round-9 rules.
  assert.match(readme, /until the start of the minute after a share of it is taken/);
  assert.match(readme, /learns only the minute a share was taken in, not its second/);
  assert.match(readme, /later by its wait for its turn/);
  assert.match(readme, /reaches the node about two minutes after that time at most/);
  assert.match(readme, /is offered as a share all the same, on its parent/);
  assert.match(readme, /a later share on that job is refused `pool_commitment`/);
  assert.match(readme, /take no more turns than any/);
  assert.match(readme, /but one that then sends a text line is hung up on/);
  // The round-8 cards' rules.
  assert.match(readme, /So the port checks up to about four shares in the time one took/);
  assert.match(readme, /its next login takes the seat of its last/);
  assert.match(readme, /Past that the places are shared by network block/);
  assert.match(readme, /so its junk takes a quarter of the turns an honest address's shares do/);
  assert.doesNotMatch(readme, /the pool's own miners' shares among them/);
  // The round-8 rules.
  assert.match(readme, /a share of it is taken: a proven address is never refused past that/);
  assert.doesNotMatch(readme, /the shares its closed connections left waiting are not checked/);
  // The round-7 rules.
  assert.match(readme, /in one turn group of all the refused addresses, so together they take one part/);
  assert.match(readme, /tells a login `hash_fault` with no job, and tries its own hash every ten seconds/);
  assert.doesNotMatch(readme, /a connection with a share waiting goes last/);
  // A share the pool could not hash is checked again before it is answered.
  assert.match(readme, /is checked once more in its next turn before it is answered/);
  // A pool that starts again has the waiting transactions of its node before any block.
  assert.match(readme, /asks its Sentinel node for the open transactions it lacks/);
  // The round-5 cards.
  assert.match(readme, /A job is made again only at a new tip or at the minute's start, by the pool's own clock \(it looks every 50 ms\), never by a login/);
  assert.match(readme, /waited two seconds or more without logging in/);
  assert.match(readme, /refused new connections for ten minutes/);
  // The round-6 cards.
  assert.match(readme, /one in eight of the port's places \(577\)/);
  assert.match(readme, /a share taken in the last two hours/);
  assert.match(readme, /three of its shares fail their work within ten minutes/);
  assert.match(readme, /A proven address is never refused/);
  assert.match(readme, /sent to the node at once: the network path to the port can see the timing/);
  assert.match(readme, /share one part between them, and take turns inside it by network block/);
  assert.match(readme, /taken and counted as the miner's, and its fee is lost to the operator/);
});

test('the README says when a ShearK-Miner logs in again, and which connection it holds meanwhile', () => {
  const miner = readme.slice(readme.indexOf('## What a miner does at the port'), readme.indexOf('## Stats'));
  assert.match(miner, /logs in again for its next job about once a minute, after its own block, after a share the pool refused or called stale, and, on a pool with a fee, after each share it sends/);
  assert.match(miner, /The pool sends it nothing it did not ask for: of another miner's new tip it learns at its next login/);
  assert.match(miner, /At the minute's change it holds its last connection until the next has its job/);
  assert.match(miner, /In the other cases it leaves the job at once, and closes that connection when its shares have their answers/);
  assert.doesNotMatch(miner, /a new minute, a new tip/);
  // The login is the worker name alone.
  assert.match(readme, /a password, or any extra field is refused, and the connection is hung up/);
  assert.doesNotMatch(readme, /"tips?"|asks for tips/);
});

test('the README says when the public totals are renewed, and from whom the eight hide one share', () => {
  const stats = readme.slice(readme.indexOf('- `GET /api/stats` gives'));
  assert.match(stats, /only at one that has 8 shares taken or more since they were last renewed \(or since the pool started\), and 8 or more inside the hours `poolHashrate` is reckoned over/);
  assert.match(stats, /This hides one share from a reader who sends none\. One who mines here too knows his own shares, and can take them out of the figures/);
  const code = read('pool/src/shear_stats.js').replace(/\n\s*\/\/ ?/g, ' ');
  assert.doesNotMatch(code, /so no reader sees one share/);
  assert.equal(code.match(/so no reader who sends no share himself sees one/g)?.length, 2);
});

// A mainnet operator who sets the developer chain's setting by mistake reads why the pool
// stopped: both texts name it under book_unready, and the README lists it under its settings.
test('book_unready names SHEAR_REGTEST_GENESIS in the README and in the pack README', () => {
  const md = readFileSync(new URL('../README.md', import.meta.url), 'utf8');
  const txt = readFileSync(new URL('../pack/README.txt', import.meta.url), 'utf8');
  const entry = md.split('\n').find((l) => l.startsWith('- `book_unready`'));
  assert.match(entry, /SHEAR_REGTEST_GENESIS/);
  assert.match(entry, /a mainnet pool takes none/);
  const at = txt.indexOf('  book_unready');
  assert.match(txt.slice(at, txt.indexOf('  sentinel_refused', at)), /SHEAR_REGTEST_GENESIS/);
  assert.match(md, /^- `SHEAR_REGTEST_GENESIS=YYYY-MM-DDTHH:MM:SSZ`: for the developer book only/m);
});
