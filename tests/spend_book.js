import { MAGIC_TESTNET } from '../crypto/reserve_books.js';

/**
 * The chain a spend is signed for in a test that builds no chain: the testnet
 * book name and a fixed 32-byte value in place of a height-1 block hash.
 * A test that has a store signs for that store's own chain (store.spendChain()).
 */
export const TEST_SPEND_BOOK = Object.freeze({
  magic: MAGIC_TESTNET,
  genesis: Buffer.alloc(32, 0x5b),
});
