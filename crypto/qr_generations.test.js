// Generations (owner ruling C-810): the note tree is a tree of generations. A generation is one
// subtree of 2^34 notes; the levels above it join the generations under one anchor. A note of any
// generation is spent with the same 40-step path and the same proof, so an old generation stays
// spendable for ever, a new one opens with no reset, and a spend does not show its generation.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import {
  TREE_DEPTH, GENERATION_DEPTH, GENERATION_LEVELS, GENERATION_NOTES, GENERATIONS,
  generationOf, generationRoot, anchorFromGeneration, pathRoot,
} from './qr/tree.js';

test('a generation holds 2^34 notes and the tree holds 64 generations', () => {
  assert.equal(GENERATION_DEPTH, 34);
  assert.equal(GENERATION_LEVELS, TREE_DEPTH - GENERATION_DEPTH);
  assert.equal(GENERATION_NOTES, 2 ** 34);
  assert.ok(GENERATION_NOTES >= 12_000_000_000);
  assert.equal(GENERATIONS, 64);
});

test('the generation of a note is its position divided by the generation size', () => {
  assert.equal(generationOf(0), 0);
  assert.equal(generationOf(GENERATION_NOTES - 1), 0);
  assert.equal(generationOf(GENERATION_NOTES), 1);
  assert.equal(generationOf(5 * GENERATION_NOTES + 17), 5);
  assert.equal(generationOf(2 ** TREE_DEPTH - 1), GENERATIONS - 1);
  assert.throws(() => generationOf(2 ** TREE_DEPTH), /qr_tree_index/);
  assert.throws(() => generationOf(-1), /qr_tree_index/);
});

test('a note of a later generation is under the same anchor by the same 40-step path', () => {
  const cm = randomBytes(48);
  const siblings = Array.from({ length: TREE_DEPTH }, () => randomBytes(48));
  const index = 5 * GENERATION_NOTES + 123_456_789;
  const genRoot = generationRoot(cm, index, siblings.slice(0, GENERATION_DEPTH));
  const anchor = anchorFromGeneration(genRoot, generationOf(index), siblings.slice(GENERATION_DEPTH));
  assert.deepEqual(anchor, pathRoot(cm, index, siblings));
});

test('attack: a generation root placed under another generation number gives another anchor', () => {
  const cm = randomBytes(48);
  const siblings = Array.from({ length: TREE_DEPTH }, () => randomBytes(48));
  const index = 5 * GENERATION_NOTES + 9;
  const genRoot = generationRoot(cm, index, siblings.slice(0, GENERATION_DEPTH));
  const moved = anchorFromGeneration(genRoot, 4, siblings.slice(GENERATION_DEPTH));
  assert.notDeepEqual(moved, pathRoot(cm, index, siblings));
  assert.throws(() => anchorFromGeneration(genRoot, GENERATIONS, siblings.slice(GENERATION_DEPTH)), /qr_generation/);
});
