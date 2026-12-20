// The wallet prices a fee from weight and mempool fullness. The chain
// rails are the weight floor and the 0.001 SHE cap. The papers name no tiers.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

const root = new URL('../', import.meta.url);
const paper = fs.readFileSync(new URL('site/whitepaper/whitepaper.md', root), 'utf8');
const law = fs.readFileSync(new URL('specs/law.md', root), 'utf8');

describe('fee rails', () => {
  it('the papers set the fee from weight and mempool fullness, with no tiers', () => {
    const levy = paper.slice(paper.indexOf('### The levy'), paper.indexOf('### Confidential tokens'));
    assert.match(levy, /wallet sets that levy from the transaction's weight and how full the mempool is/);
    assert.match(levy, /There are no fee tiers/);
    assert.match(levy, /weight-based floor/);
    assert.match(levy, /cap of 0\.001 SHE/);
    assert.equal(/public tiers/.test(levy), false);
    assert.equal(/1-rho floor/.test(levy), false);
    assert.match(law, /The wallet sets each fee from the transaction weight and the mempool fullness/);
    assert.match(law, /There are no tiers/);
    assert.match(law, /weight-based floor and the 0\.001 SHE cap/);
  });
});
