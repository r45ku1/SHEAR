# R10 Confidential tokens on QUILL: design note

Roadmap R10 (P1, Type Y): "Confidential tokens build: a hidden asset tag in every note from
genesis, every transaction balances per asset, and units are issued only by each token's public
issuance." This note reads the row against the whitepaper (v3.3, section 3, "Confidential
tokens") and the QUILL rules (`crypto/qr/`). It builds only what is ruled. Every choice the
owner has not ruled is a NEEDS-OWNER card in the channel (SY-7, SY-9). The token spec itself is
R09, a Type N row outside this slice.

## What the whitepaper fixes

1. Tokens live in the same note tree as SHE and move the same way.
2. A note's asset type is hidden like its amount; a payment does not show which asset moved.
3. Each token's total issuance is public, so anyone can check its supply.
4. Every transaction balances for each asset separately, proved without showing which assets it
   moves.
5. New units of a token come only from that token's own public issuance, never from a payment.
   Tokens never create SHE and do not count towards its supply.
6. Every note carries a hidden asset tag from genesis, with SHE as the first asset, so tokens
   need no change to the note format.

## What QUILL holds today

- Items 1, 2 and 6 hold. Every note commits to (value, asset tag, owner tag, rho, blind)
  (`note.js` `noteCommit`); the tag is 48 bytes, `assetTag(name)` = H('asset', length, name)
  (`params.js`), and it is never public. SHE is `SHE_ASSET`. A token note would be a note of the
  same form in the same tree. Tests: `crypto/qr_asset.test.js`, `crypto/qr_rules.test.js`.
- Item 4 holds only for SHE. Every proof statement (spend `tx.js`, claim `dins.js`, lock
  `lock.js`, Reserve `reserve_tx.js`) shows that every note it makes or spends is SHE (reason
  `asset`), and the balance is one sum. A per-asset balance is not built.
- Items 3 and 5 are not built. There is no issuance transaction, no per-token supply in chain
  state and no token in the supply audit.

## What a build needs, and who rules it

| Choice | Why it is open | Ruled by |
|---|---|---|
| A token's identity: what its asset tag is made from (an issuer commitment, a name, both) | names must not collide and must not be claimable by anyone else | R09 |
| Who may issue: the issuer's authority | a key needs a signature scheme; QUILL's pre-mainnet gate list asks for hash-based signatures (section 36), or the issuer proves a SHA-384 preimage inside the issuance proof | R09 |
| The issuance transaction: public token id and amount, hidden notes out, a per-token supply sum in chain state | new transaction kind and statement | R09, then a build |
| The transfer shape (card SY-9) | the levy is SHE (floor 1 rho), so a token payment spends a token note and a SHE note; 2-in/2-out leaves no room for the token change and the SHE change at once | owner |
| The per-asset balance statement | a Binius64 statement change and a prover build; the cost is measured, not guessed | after the shape |
| Supply audit for tokens | the QUILL supply audit (gate list) grows a per-token line | with the audit |

## Card SY-7 (posted): what R10 builds without a QUILL token spec

R09's spec (C-530) is written for ed25519, Pedersen and SHA-256 v12 parts, which hash-only QUILL
cannot use (C-887). Option A (recommended): build only what holds without a spec (the genesis
hooks proven by tests: the tag in every note, the SHE-only checkers refusing any other tag, the
tag inside the delivery ciphertext) plus this note; issuance and transfers wait for a QUILL token
spec. Option B: write a QUILL R09 now, widening the slice to a Type N row.

## Card SY-9 (posted): the transfer shape

QUILL spends are 2-in/2-out with the levy in SHE. A token payment needs four outputs (token to
the payee, token change, SHE change, and the levy as a public sum), or two linked spends. Options:
A, a token payment is a batch of two plain spends, one per asset, each balancing on its own,
with the levy on the SHE spend and a levy of zero on the token spend (no new shape, as the batch
already proves 2 to 8 spends together, but one rule moves: today every spend of a batch keeps
the levy floor, and under A the floor would hold per batch);
B, a new 2-in/4-out token spend; C, the levy may be paid in the token (refused by item 5: the
levy is SHE). Recommendation: A. A batch already exists; the per-asset statement and the per-batch levy floor
are the only changes. It does show that a batch item spends notes together; the assets stay
hidden.

Nothing in this note is built until the cards are answered.

## Rulings (15 Dec 2026)

- SY-7 B (C-942): a QUILL R09 token spec is written in this slice, hash-only (C-887). It is
  `docs/qr/R09-QUILL-TOKEN-SPEC.md`. Its open choices are cards SY-16 to SY-21, and the lanes
  review its supply rules before any token build (Supply Auditor N3).
- SY-9 A (C-944): a token payment is a batch of two plain spends, one per asset, with the levy on
  the SHE spend and none on the token spend; the levy floor holds per batch. The spec carries it.

Nothing of a token is built in this slice: issuance and transfers follow the spec's rulings and
the supply review.
