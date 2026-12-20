// Quantum-resistant coin rules: the note tree (docs/qr/QR-DESIGN.md, section 4).
// One append-only binary hash tree of every note commitment. Spent notes stay in it.
// A root is a function of the leaf count, so any past root (an anchor) can be rebuilt.
import { H, need48 } from './suite.js';

export const TREE_DEPTH = 40;

// Generations (owner ruling C-810). The tree is a tree of generations: the lowest 34 levels are one
// generation (2^34 notes, above the 12 billion of the ruling), the 6 levels above join 64
// generations under one anchor. Generation g fills before generation g + 1 opens, by plain
// appending: no reset and no migration. A spend proves the same 40-step path for a note of any
// generation, so every generation stays spendable and a spend does not show its generation.
export const GENERATION_DEPTH = 34;
export const GENERATION_LEVELS = TREE_DEPTH - GENERATION_DEPTH;
export const GENERATION_NOTES = 2 ** GENERATION_DEPTH;
export const GENERATIONS = 2 ** GENERATION_LEVELS;

const EMPTY = [H('emptyLeaf')];
for (let l = 1; l <= TREE_DEPTH; l++) EMPTY.push(H('node', EMPTY[l - 1], EMPTY[l - 1]));

export function emptyRoot() {
  return EMPTY[TREE_DEPTH];
}

export class NoteTree {
  constructor() {
    // done[l][i] is the node at level l, index i, once all of its leaves exist.
    this.done = [[]];
  }

  get size() {
    return this.done[0].length;
  }

  append(cm) {
    const index = this.size;
    if (index >= 2 ** TREE_DEPTH) throw new Error('qr_tree_full');
    this.done[0].push(need48(cm, 'cm'));
    for (let l = 1, i = index; l <= TREE_DEPTH && (i & 1) === 1; l++) {
      i = Math.floor(i / 2);
      if (!this.done[l]) this.done[l] = [];
      this.done[l][i] = H('node', this.done[l - 1][2 * i], this.done[l - 1][2 * i + 1]);
    }
    return index;
  }

  // The node at (level, index) of the tree that holds only the first `size` leaves.
  node(level, index, size) {
    const first = index * 2 ** level;
    if (first >= size) return EMPTY[level];
    if (first + 2 ** level <= size) return this.done[level][index];
    return H('node', this.node(level - 1, 2 * index, size), this.node(level - 1, 2 * index + 1, size));
  }

  rootAt(size = this.size) {
    if (!Number.isInteger(size) || size < 0 || size > this.size) throw new Error('qr_tree_size');
    return this.node(TREE_DEPTH, 0, size);
  }

  // The root the tree would have with `more` leaves appended. Changes nothing.
  rootWith(more) {
    const size = this.size;
    const total = size + more.length;
    if (total > 2 ** TREE_DEPTH) throw new Error('qr_tree_full');
    const node = (level, index) => {
      const first = index * 2 ** level;
      if (first >= total) return EMPTY[level];
      if (first + 2 ** level <= size) return this.done[level][index];
      if (level === 0) return need48(more[first - size], 'cm');
      return H('node', node(level - 1, 2 * index), node(level - 1, 2 * index + 1));
    };
    return node(TREE_DEPTH, 0);
  }

  pathAt(index, size = this.size) {
    if (!Number.isInteger(size) || size < 0 || size > this.size) throw new Error('qr_tree_size');
    if (!Number.isInteger(index) || index < 0 || index >= size) throw new Error('qr_tree_index');
    const siblings = [];
    for (let l = 0, i = index; l < TREE_DEPTH; l++, i = Math.floor(i / 2)) {
      siblings.push(this.node(l, i % 2 === 0 ? i + 1 : i - 1, size));
    }
    return siblings;
  }
}

export function pathRoot(cm, index, siblings) {
  need48(cm, 'cm');
  if (!Number.isInteger(index) || index < 0 || index >= 2 ** TREE_DEPTH) throw new Error('qr_tree_index');
  if (!Array.isArray(siblings) || siblings.length !== TREE_DEPTH) throw new Error('qr_tree_path');
  let node = cm;
  for (let l = 0, i = index; l < TREE_DEPTH; l++, i = Math.floor(i / 2)) {
    const s = need48(siblings[l], 'sibling');
    node = i % 2 === 0 ? H('node', node, s) : H('node', s, node);
  }
  return node;
}

export function generationOf(index) {
  if (!Number.isInteger(index) || index < 0 || index >= 2 ** TREE_DEPTH) throw new Error('qr_tree_index');
  return Math.floor(index / GENERATION_NOTES);
}

function fold(node, index, siblings, levels) {
  if (!Array.isArray(siblings) || siblings.length !== levels) throw new Error('qr_tree_path');
  for (let l = 0, i = index; l < levels; l++, i = Math.floor(i / 2)) {
    const s = need48(siblings[l], 'sibling');
    node = i % 2 === 0 ? H('node', node, s) : H('node', s, node);
  }
  return node;
}

// The root of the generation that holds the note at `index`, from the lowest 34 path steps.
export function generationRoot(cm, index, siblings) {
  generationOf(index);
  return fold(need48(cm, 'cm'), index % GENERATION_NOTES, siblings, GENERATION_DEPTH);
}

// The anchor, from a generation root, its generation number and the 6 path steps above it.
export function anchorFromGeneration(genRoot, generation, siblings) {
  if (!Number.isInteger(generation) || generation < 0 || generation >= GENERATIONS) throw new Error('qr_generation');
  return fold(need48(genRoot, 'generation_root'), generation, siblings, GENERATION_LEVELS);
}
