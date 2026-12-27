// The explorer's "Since last block's header time" card (round 7): it says it counts from the
// block's header time, which is the start of the minute its job was made in, not the moment the
// block was found.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const EXPLORER = join(dirname(fileURLToPath(import.meta.url)), '../public/explorer.html');

test('explorer_last_block_names_header_minute: the Last block card counts from the header time, the minute its job was made in', () => {
  const source = readFileSync(EXPLORER, 'utf8');
  const card = source.match(/<article class="panel-card"><div class="label">([^<]*)<\/div><div class="value" id="ex-updated">/);
  assert.ok(card, 'the card of #ex-updated');
  assert.match(card[1], /header time/i);
  // The page says what that time is.
  const note = source.match(/<p class="label" id="ex-updated-note">([^<]*)<\/p>/);
  assert.ok(note, 'the note on the Last block card');
  assert.match(note[1], /header time/i);
  assert.match(note[1], /start of the minute/);
  assert.match(note[1], /millisecond after/);
  assert.doesNotMatch(source, /was made \(its header time\)/);
});
