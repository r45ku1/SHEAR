# R09 confidential token specification

Draft for the implementer of R10. This document is not a consensus change and not a pin. Its open decisions were ruled by the owner in C-530 (section I). R10 is the build. R10's consensus changes ride the single R14 pin and need the owner's GO. They land before genesis: there is no hard fork after mainnet (owner ruling, 12 Nov 2026 15:46 GMT). They are not a post-mainnet activation.

The design, ruled in C-530 for a genesis landing, is confidential assets in the same note tree, in the style of the Zcash shielded-asset drafts: transfer and burn as in ZIP 226, public issuance as in ZIP 227, the asset type hidden, issuance public. Every departure from those drafts is a D-item in section I.

This tip has no `docs/ROADMAP.md`. In-tree row documents exist for R71 (`docs/R71-DANDELION.md`) and for the post-quantum hooks (`crypto/pq_hooks.js`). The R70 plan commit is not in this checkout. R68 and R98 are named in `docs/R01c-DESIGN.md` and have no row document here. R10, R69, R97, R100, R137, R154, and R163 have no row document at this tip. Where this text uses those rows, it uses the public row text: R10 confidential tokens (a hidden asset tag in every note from genesis, every transaction balances per asset, units issued only by each token's public issuance); R68 uniform transaction shape; R69 public supply audit in every block; R97 block size and two outputs per spend; R98 unlinkable output keys; R100 uniform input count and merge shape; R137 dynamic levy; R154 one recursive proof per block; R163 canonical share templates.

The code citations below are the tree at `defc0108`.

## A. Today, one asset

A note is a Pedersen commitment on ristretto255 plus the openings and ciphertexts a later spend needs. There is one value base. The file header in `crypto/note.js` states `C = v·G + r·H`. `G` is `Point.BASE`. `H` is `consensusNoteH`: SHA-512 of the bytes `shear-bpplus-v2` followed by `shear-note-H-v1`, then `Point.hashToCurve`. `loadH` uses the native point when the admit library is loaded and the same map otherwise. `commit(v, r)` returns `v·G + r·H`. Amounts are canonical integers in `0 .. 2^64-1` (`NOTE_BITS`, `noteU64`).

Two different fields are both called commitments in the code. They must not be collapsed.

| Field | Bytes | What it binds | Function |
| --- | --- | --- | --- |
| `commit` | 32, compressed ristretto | the amount under `G`, blinded by `r` | `commit` |
| `noteCommit` | 32 | SHA-256 of `shear-note-commit-v1` and a 20-byte dest | `noteCommitOfDest20` |

`noteCommit` does not contain the amount, the blinding factor, or an asset. It is a dest tag.

Hidden send. `sealHiddenNote` builds `commit` with `commit(n, r)`, a range proof from `proveRange`, and, when an admit base is passed, `wrapNoteBlind`. `wrapBlind` stores `rEph` (32), `rCt` (32), and `amtCt` (8). `amtCt` is the 8-byte amount XOR a mask from the shared secret. `openNoteAmount` in `crypto/note.js` unwraps `amtCt` and `rCt`, then accepts `(v, r)` only when `commit(v, r)` equals the posted `commit`. That commitment is `v·G + r·H`. The copy in `wallet/lib/shear_note.dart` does the same with `commitBytesUnits`, which multiplies `v` by `G` and `r` by `H`, and `_amtCtDigits` in `wallet/lib/shear_ledger.dart` calls that copy. A note whose base is not `G` fails both. `compactTx` in `crypto/chronoflux.js` drops `r`. The sealed output keeps `rEph`, `rCt`, and `amtCt`.

Public coinbase. `sealCoinbaseNote` calls `proveValue`, which is a Schnorr proof that `C - v·G` lies in the subgroup of `H`, with the public `v` stored on `valueProof`. The range proof is `proveRange(v, blind, { public: true })`. `openedCoinbaseNanos` accepts the output only when `verifyRange` and `verifySealedNote` both succeed. `coinbaseVoutsBound` requires every committing coinbase output to open and `verifyMintSum` to match the opened total. `crypto/coinbase_notes.js` `expectedCoinbasePays`, `sealedPotIsCustody`, and `coinbasePotIsCustodial` pay that same integer (pot, hash, fees) and do not carry a second unit.

Range proof. The wire is not Bulletproofs+. The label in `crypto/note.js` and `crypto/native/admit/src/bpplus.rs` is a packed 64-bit proof, marker byte `0x02`. Both files use the same length: `1 + 32 + 64·32 + 64·192 + 64` = 14433 bytes. `proveRange` / `verifyRange` in `crypto/note.js` call the native prover (`shear_range_prove`, `shear_range_verify` in `crypto/native/admit/src/lib.rs`) whenever the admit library is loaded, including a public coinbase. The JavaScript prover runs only when that library is absent. `proveRange` then allows it for `{ public: true }` or `SHEAR_RANGE_JS=1`. `verifyRange` uses it only when `SHEAR_RANGE_JS=1`. The JavaScript prover is not constant-time. `verifyRange(Cbytes, proof)` checks the proof against `commit`. It takes no asset. The packed proof opens its bits under `G`.

Balance. `verifyFlowConservation` in `crypto/note.js` checks one equation:

`sum(C_out) + (fee + lock)·G = sum(C̃_in) + excess·H + payout·G`

`fee` is `tx.fee`. `lock` is `flowBLockNanos` (0 unless the tx is creating a leaf). `payout` is the vault payout argument, 0 for an ordinary send. The comment on `verifyFlowConservation` is that equation, with the leaf lock written `B` and the payout written `W`. `kernelExcess` is `Σ r_out − Σ (r_in + t)`. Its own comment is the fee-only form `sum(C_out) + fee·G = sum(C̃_in) + k·H`, without the leaf lock or the payout. `mintTotal` adds the posted points. An empty list sums to the identity point. There is no per-asset term. A token amount and a SHE amount would be added as if they were the same unit, because both are multiples of `G`. `verifyFlowConservation` returns false when `vout` is empty or `vin` is empty, before the equation. That reject is the length guard. It is not the identity sum.

`flowInputsBound` runs before that sum. Every non-coinbase input must carry a commit and must not carry `prev`, `index`, `noteCommit`, `dest20`, or `address` (`vinIdentifiesSpent`). Each input is bound to one admit proof whose `cTilde` equals the input commit. `leafVoteConserved` is the same one-base equation for a one-input vote.

FS-1 spend, which is the ADMITv3 spend. `crypto/fs1_spend.js` defines one aggregate blob and one record per input.

- Aggregate `tx.fs1`: `0xF1 || depth || n || root || FCMP`. `FS1_HEAD_BYTES` is 35 (`SPEND_HEAD` in the native spend is `3 + 32`). Depth is `FS1_DEPTH` 7. `n` is 1..`FS1_INPUT_MAX` (8). `fs1BlobFits` rejects any other length, wire, depth, or count.
- Record, `FS1_RECORD_BYTES` 321: byte 0 is `0xF1`, bytes 1..33 the spend tag, bytes 33..65 `C̃`, bytes 65..161 the three 32-byte points `O~ || I~ || R`, bytes 161..321 the 160-byte SA+L (`SAL_BYTES` is `5 · 32`). The native writer is the record fill in `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/spend.rs`.

`fs1ProveSpend` proves membership of the input notes in the admit tree at the anchor (`fs1RootAt` over `pubs` and `commits`) and returns the aggregate blob, one record per input, and the rerandomisation `t` with `C̃ = C + t·H`. `t` stays off the wire. `txBodyDigestFs1` hashes the domain, the wire byte, the magic, the kind, the anchor, the fee as one integer, the input count, the output count, and each output's kind, `commit`, `admitPub`, `noteCommit`, `rEph`, `rCt`, `amtCt`, view tag, the SHA-256 of the range proof, and dest bytes, then `portalId`, `programId`, `payoutPortalId`, the reserve suffix when present, and the memo digest when `memoCt` is present. It does not hash an asset id, because there is none.

`verifyFlowAdmitFs1` in `crypto/admit_v3.js` is the check a node runs. `checkAdmitAnchor` places the anchor in the window. `txAllFs1` and `flowInputsBound` require one FS-1 record per input. Spent or repeated tags fail `admit_link_tag`. The blob's root must equal `fs1RootAt` of the anchor row. `fs1VerifySpend` checks the blob, the records, that root, `txBodyDigestFs1`, and the anchor. `verifyFlowAdmitV3` accepts only that FS-1 path; any other presented proof is `admit_version`. `verifyTypedAdmitFunding` handles `lock`, `vote`, `withdraw`, and `leaf-vote`. A `vote` is not an FS-1 spend: `typedAdmitStructure` skips a vote that has no FS-1 blob, no proof, and no input, and returns `admit_version` when any of those is present. `lock`, `withdraw`, and `leaf-vote` go through `verifyFlowAdmitFs1` when `vaultFs1Active` says the height is active. Below that height a vault kind this function funds is refused.

Shape today is not yet uniform. `txIoCap` allows up to `MAX_TX_INPUTS` 8 and `MAX_TX_OUTPUTS` 8. A coinbase uses `coinbaseOutputCap` in `crypto/block_budget.js` instead of the output cap. The kind string is inside `txBodyDigestFs1`, so a `send` and a `lock` do not hash the same way. R68's uniform shape and R100's uniform input count are not implemented in this tip. R98, named in `docs/R01c-DESIGN.md` as unlinkable output keys, is not a second key field in the digest: the output key on the wire is `admitPub`.

### Where the code assumes one asset

| Site | File | Function | What is single-asset |
| --- | --- | --- | --- |
| Value | `crypto/note.js` | `commit`, `proveValue`, `verifyValue` | every amount is a multiple of `G` |
| Opening | `crypto/note.js`, `wallet/lib/shear_note.dart` | `openNoteAmount`, `commit`, `commitBytesUnits` | `(v, r)` is accepted only when `v·G + r·H` equals `commit`. `_amtCtDigits` uses the wallet opener |
| Range | `crypto/note.js`, `crypto/native/admit/src/bpplus.rs` | `proveRange`, `verifyRange`, `shear_range_verify` | the proof opens `commit` under `G` |
| Balance | `crypto/note.js` | `verifyFlowConservation`, `kernelExcess`, `leafVoteConserved` | `fee`, `lock`, and `payout` are multiples of `G`; inputs and outputs are not grouped |
| Spend | `crypto/fs1_spend.js`, `crypto/admit_v3.js` | `txBodyDigestFs1`, `fs1ProveSpend`, `verifyFlowAdmitFs1` | the digest's fee is one integer; the leaf is `(pub, commit)` with that `commit` |
| Levy | `crypto/levy.js` | `levyTaxed`, `levyNeed`, `levyFromWeight`, `bindWeightFee`, `flowWeight` | the levy is one integer. `levyBase` ignores the amount. `levyFromWeight` is `max(LEVY_FLOOR_UNITS, ceil(weight / 2048))` with `LEVY_WEIGHT_RATE_NUM` 1 and `LEVY_WEIGHT_RATE_DEN` 2048. `bindWeightFee` writes that integer to `tx.fee`. Coinbase, claim, and reserve kinds are not taxed. A taxed kind includes `send`, `lock`, `withdraw`, `roll`, `reward-claim`, and `leaf-vote` |
| Coinbase | `crypto/note.js`, `crypto/coinbase_notes.js` | `sealCoinbaseNote`, `openedCoinbaseNanos`, `coinbaseVoutsBound`, `expectedCoinbasePays` | pot, hash, finder fee, reserve fee, and pool fee are the same unit |
| Supply | `node/src/supply.js` | `supplyStep`, `foldSupply`, `auditCirculatingSupply` | separate counters. The coinbase commitment total is minted pot plus minted hash plus the public levy. Minted interest is checked equal to permitted interest. Minted pot plus minted hash is checked against the schedule, the carry, and permitted hash. `supplyReport` circulating is minted pot plus minted hash plus minted interest, minus a caller-supplied burned argument that defaults to 0. Minted levy and vault principal are not inside that circulating figure. `supplyIdentity` in `crypto/reserve_vault.js` is the vault's public principal, matched to note-paid locks minus opened withdraws |
| Supply audit | `node/src/public_supply_audit.js` | `auditPublicSupply` | the snapshot equations on public claim sums, public withdraw sums, and `vaultPrincipalSum`. The file header says this does not open notes and does not show complete issuance. There is one book, passed by the caller |
| Vault | `crypto/reserve_vault.js` | `appendVaultLockNote`, `lockFundContext`, `commitVaultLockRoot` | a lock note is principal of the one unit. `supplyStep` rejects a block whose note principal does not match `supplyIdentity` |
| Wallet | `wallet/lib/shear_ledger.dart` | `spendableNote`, `_spendableNanosOn`, `displayedSpendableNanos`, `isVaultLockNote` | Spendable is the sum of nanos on notes that `spendableNote` accepts. `spendableConfirmations` is 9, and the note must also be in an FS-1 anchor (`fs1AnchorReady`). `isVaultLockNote` is a `lock` note with a vault flag, a 64-hex portal, a `lockIndex`, or a non-negative `lockEpoch`. `_spendableNanosOn` skips those notes. `lockNoteIsLocked` never treats a vault lock as unlocked |

No function in this list takes an asset id. Adding a public asset field to any of them would be a new consensus input.

## B. Asset model

R10 adds a hidden asset tag to every note from genesis, including SHE, so a SHE note and a token note are the same wire object. The tag is not a new public field. It is the value base inside the 32-byte `commit`.

Recommended derivation, which is ZIP 227's shape (issuer key, then a hash of the description, then a group element) on Shear's existing hash and curve. The hash choice and the signature scheme are D7 and D8, not a claim that ZIP 227's BLAKE2b-256 and BIP 340 instantiations are already Shear's.

For a token:

1. `asset_desc` is a non-empty byte string. UTF-8 is recommended and is not consensus-enforced, for the reason ZIP 227 gives: a consensus rule that demanded UTF-8 would still accept a hash of an off-chain string.
2. `asset_desc_hash = SHA-256("shear-asset-desc-v1" || u32le(len) || asset_desc)`.
3. `issuer` is the 32-byte ed25519 verifying key that signs issuance.
4. `asset_id = SHA-256("shear-asset-id-v1" || issuer || asset_desc_hash)`. This is 32 bytes.
5. `asset_base` is the ristretto point `hashToCurve(SHA-512("shear-asset-base-v1" || asset_id))`, the same map `consensusNoteH` uses for `H`.

`asset_id` is public at issuance and at burn. `asset_base` is public at issuance, because the verifier recomputes it from the public id, and it is hidden on an ordinary spend.

SHE is not issued. Its value base is the `G` that `commit` already uses, so a SHE-only transaction still satisfies `verifyFlowConservation` with no new term. Its public id is the 32-byte constant `SHA-256("shear-asset-she-v1")`. No issuer key can produce that id, and an issuance action that names it is invalid. This is a deliberate departure from ZIP 226, which omits the native asset base from the native note-commitment input and keeps a second commitment function for the native asset. Shear has one commitment function from genesis, so SHE cannot be distinguished from a token by which function was used. That departure is D9.

A note's value commitment becomes `C = v·asset_base + r·H`. For SHE, `asset_base = G` and this is today's `commit`. For a token, `G` is replaced by that note's `asset_base`. `H` does not change. `noteCommit` stays the dest tag it is today and still does not carry the asset. `admitPub` stays the output key (R98) and does not carry the asset.

Recovery stays inside the ciphertext this tip already has. `amtCt` stays 8 bytes. `rCt` stays the blind. `wrapBlind` does not take a base. The recipient unwraps `(v, r)` with `unwrapAmount` and `unwrapBlind`, the calls `openNoteAmount` already makes, and then applies the base check below. R10 changes the acceptance check in both copies of `openNoteAmount`, the one in `crypto/note.js` and the one in `wallet/lib/shear_note.dart`. Today the check is `commit(v, r)` or `commitBytesUnits(v, r)`, each of which is `v·G + r·H`. For a positive `v`, the new check accepts the unique base `B` in `{G}` plus the `asset_base` of every id in the public issued set, such that `C = v·B + r·H`. `G` is SHE. It is not a row of that set. No match, or two matches, returns null. One match returns `v`, `r`, and that base, together with SHE's constant id or the matching issued id. When `v = 0`, `v·B` is the identity for every base, so `C = r·H` satisfies `v·B + r·H` for every `B`. The unique-base rule would then return null for every zero note as soon as any asset is issued, including the SHE padding note in section C. The opener does not trial bases in that case. It accepts the note only as SHE: `C` must equal `r·H`, and the returned base is `G`. A zero-value output under any other base is rejected at creation. The range statement rejects a hidden output with `v = 0` whose base is not `G`. An issuance output whose amount is 0 is rejected. The commitment cannot name a token when the amount is zero, so that note is not created, and the opener does not return a token id for it. For a positive amount the wallet does one unwrap, then one equality per base. For a zero amount it checks `C = r·H` and returns `G`. It does not trial-decrypt. The bases are `G` and every `asset_base` in the public map the wallet has synced, which is a superset of the map at the note's height. A later id that collides fails closed, because two matches return null. A fixed-length encrypted asset id on every note, including SHE, is the other option in D12. R10 does not add that field. It would change every output and the `txBodyDigestFs1` preimage of a send.

A spend proves that input and output tags match without revealing them by the binding equation in section C, not by publishing the base and not by ZIP 226's per-action split note. Shear is already n inputs and m outputs (`txIoCap`), not an Orchard action of one input and one output (ZIP 224). The FS-1 proof continues to prove membership of each input `commit` in the admit tree and authorisation of the spend. The range proof on each output continues to prove that the hidden `v` is in `0 .. 2^64-1`. R10 extends that range statement so the hidden base in a send output is a canonical base: SHE's `G`, or, when `v` is positive, the `asset_base` of an asset id in the public issued set. A hidden output with `v = 0` is valid only for `G`. The issued-set digest is defined in section D. The send-output statement uses the digest at the transaction's admit anchor, the anchor `checkAdmitAnchor` already requires. It does not use the tip digest. An issuance, burn, or finalise mined after that anchor does not change the statement and does not invalidate a proof still inside the anchor window. A proof whose anchor has left the window fails for the same reason an FS-1 proof fails, and the sender rebuilds it. The digest is not a transaction field, so it does not change a send's bytes or its levy weight. `verifyRange` today takes `(C, proof)` only. R10's send-output check takes that same 14433-byte proof and the anchor's digest. A lock output and a coinbase output are stricter: the statement fixes the base to `G`. Their kind is already public. The input note's base is the one its `commit` was created under, and FS-1 membership says that note is in the tree. The binding equation then forces each output's net to be covered by inputs of the same base. A prover who substitutes a non-canonical base, including a multiple of `G`, fails the range statement. That is the ZIP 226 counterfeit warning, applied at note creation. A spend does not re-prove issuance. It binds the commitment that was checked when the note was created. If this packed proof cannot express a hidden canonical base without a second proof object or a length other than 14433, R10 stops for an owner card.

The FS-1 record layout and the aggregate blob length stay what section A states. The asset base is a witness inside the existing range statement, not a new public byte. If a proof change cannot keep the 14433-byte range proof and the 321-byte record, R10 stops for an owner card. A longer ordinary spend is a different transaction shape and fails R68.

## C. Balance and range rules

Every transfer and every burn balances per asset. The public check stays a single point equation, which is what makes a token transfer indistinguishable from a SHE transfer. Issuance is a mint. Section D checks it. It does not run this equation on the issued outputs.

Ordinary transfer, no burn, no issuance. With `C = v·asset_base + r·H`:

`sum(C_out) + (fee + lock)·G = sum(C̃_in) + excess·H + payout·G`

For an ordinary transfer this is `verifyFlowConservation` unchanged, including the length guard: an empty `vout` or an empty `vin` is still false. It holds when, for SHE, the input SHE amount equals the output SHE amount plus the fee plus the leaf lock minus the vault payout, and, for every other base, the input amount equals the output amount, with the blinds collected in `excess`. Distinct canonical bases are independent while the discrete log between them is unknown: a token base is a hash-to-curve output, and SHE's base is `G`. A known relation between two bases is the ZIP 226 counterfeit, which the range statement rejects at note creation. Token nets of zero contribute nothing observable. The fee is a multiple of `G`, so it is SHE.

The levy is paid in SHE only (D3). `levyNeed` already ignores the amount and charges `tx.fee` from the sealed body's weight. R10 does not add a public asset id to that fee, and it does not accept a token output as the fee. A dynamic levy (R137) is not specified in this tip. The live rule is the weight levy above. If R137 changes the rate, the unit it charges is still SHE. The weight is the sealed JSON size (`flowWeight`). An ordinary token transfer must therefore be the same JSON shape as a SHE send, or the levy itself becomes an oracle for "this is a token". Issuance and burn are public and may be larger. They are not required to match a send's weight.

Range proofs stay one per output that carries a hidden amount, the same 14433-byte proof, still checked by `verifyRange` against that output's `commit`. Coinbase outputs stay on `proveValue` / `openedCoinbaseNanos` under `G`, because coinbase is SHE and the amount is public. A token output does not use `proveValue`. A SHE hidden output and a token hidden output use the same prover and the same verifier entry point; the base is a witness, not an argument the verifier passes in.

Burn is public and is not a field on an ordinary spend (D10). ZIP 226 carries an `assetBurn` set inside the transfer transaction and forbids burning the native asset. Shear should not put that set on every spend: an empty set and an absent field hash and weigh differently, and a present set names the asset. A burn is its own public action, kind `burn`. It is absent from a send. A transaction does not both burn and issue. It spends notes through the same FS-1 path a send uses, because the burned units have to come out of notes the spender holds. The public map must not decrease for units that stay in other holders' notes. The equation gains one term on the output side, `burn_value·asset_base`, with a zero blind, and `burn_value` is an integer in `1 .. 2^63-1` (ZIP 226's maximum, so the amount fits a signed 64-bit balance elsewhere). SHE's id is rejected. Against the running map, `burned + burn_value` must not exceed `issued`. The check is not wrapping subtraction, and it is not only against the map from the start of the block. The fee is still SHE, so the burn also carries enough SHE input to pay `levyNeed`. A burn that spends inputs is taxed by today's `levyTaxed` fallback. The fee is `tx.fee` under `G`.

A full burn spends token notes equal to `burn_value` and SHE notes equal to the fee, and it has no change output. An exact-fee issuance has SHE inputs, no SHE change, and its issued notes are not `tx.vout` entries. Both hit the length guard in section A: `verifyFlowConservation` returns false when `vout` is empty, before the equation. `mintTotal` of that empty list is the identity, so the output commitment sum is the identity once the guard is lifted. R10 lifts the empty-`vout` half of the guard only for kind `burn` and kind `issue`. An empty `vin` is still false for every kind. Every other kind, including an ordinary send and a lock, keeps both rejects. For a burn the output side is that identity, or the change commitments when change exists, plus `(fee + lock)·G`, plus `burn_value·asset_base`. For an issuance the output side is the SHE change commitments or the identity, plus the fee under `G`. Issued points are not added. The function still requires `tx.excess` and a commit on each input. A zero-value SHE change note is not required. It would add an admit leaf and a 14433-byte range proof to a public action that does not need one.

Uniform shape. A token send uses the kind a SHE send uses, the same input and output caps `txIoCap` enforces today, and, once R100 freezes a single input count and a merge shape, that same count and that same merge. R10 does not add an input or an output because the asset changed. R97's "two outputs per spend" is not in this tip. If it lands, a token spend has two outputs for the same reason a SHE spend does, not because one output is the token and another is a revealed change. Padding, if R100 requires a fixed input count, is a zero-value note under SHE's `G`, which needs no issuance proof and does not reveal that another asset is in the transaction. A zero-value note under any other base is rejected. Its commitment is `r·H` for every base, so it would be the same point as the SHE padding note, and the opener would not be able to name a token. ZIP 226 split inputs are not added. They exist there because each Orchard action is one input and one output. Shear's balance is per transaction.

`txBodyDigestFs1` keeps today's preimage for a send. R10 appends the issuance-action bytes, or the burn bytes, only when that public action is present. A send that has neither stays byte-for-byte on the preimage this tip already hashes.

## D. Issuance

Issuance is public. An ordinary spend cannot create units of a token. Only an issuance action under that token's issuer key can.

Who may issue is D2. The ZIP 227 requirement is that any user can issue, and that is the ruling (D2 (a), C-530). The issuer key is a fresh ed25519 key (D7). It is not the spend key of a note. ZIP 227 already separates the issuance authorising key from the keys that spend notes, and Shear should keep that separation so a leaked spend key is not an issuer and a leaked issuer key is not a spend key.

An issuance action carries the public fields in section G. Issued outputs are a mint. They do not enter `verifyFlowConservation`. That function requires inputs and adds every output commitment, and a fresh `v·asset_base` has no input to cancel it. The SHE levy, if the action spends SHE notes to pay it, is a separate SHE balance: those SHE inputs, any SHE change, and `tx.fee` under `G`. A token input on an issuance is invalid. The new token notes are outputs only.

The node checks:

- the signature verifies under `issuer`. The message is `shear-asset-issue-v1`, then the issued-set digest before this action, then the action bytes, then SHA-256 of the SHE input commits in order. A copied action fails once the digest has moved or the inputs differ;
- `asset_id` is `SHA-256("shear-asset-id-v1" || issuer || asset_desc_hash)`, and `asset_base` recomputed from that id is not `G`. The description string is not on the wire. The node does not re-hash one. The signature covers the hash;
- each output carries the Schnorr opening `verifyValue` already uses (`R`, `z`), checked against that output's `commit` and its public amount, with `G` replaced by `asset_base`. `r` is not in the clear. The check is the coinbase opening moved onto the issued base;
- `rEph`, `rCt`, and `amtCt` are the wrap `wrapBlind` already writes, under that output's `admitPub`, so the recipient recovers `r` with the public amount. The node does not decrypt the wrap. The map counts the public amount. The recipient spends only if the wrap opens to that same amount and `commit`, and the section B opener returns this action's `asset_base` rather than `G`. An exact-fee issuance has no SHE change output. Section C allows that empty `vout`. The issued notes stay out of `tx.vout`. The note stores kind `issue` and the published `noteCommit`. The spend tag is the tag `spendTagHexOf` already computes from that kind, `commit`, and `noteCommit`. A missing `noteCommit`, or a kind left empty so the wallet defaults it to `pot`, does not spend;
- the sum of the public amounts equals the action's `value` with no wrap, every output amount is at least 1, and the running `issued + value` does not exceed `2^64-1`. An output amount of 0 is rejected, because a zero commitment does not bind `asset_base`. The ceiling is the map after earlier actions in the block, not the map from the start of the block;
- the asset is not already final;
- every input is a SHE note. The issuance kind is taxed, so `levyNeed` is at least `LEVY_FLOOR_UNITS` and the SHE inputs must cover that fee. A token input is invalid. Zero inputs cannot pay the fee.

The notes that enter the admit tree are new leaves `(admitPub, commit)`, the leaf `fs1RootAt` already hashes. They are not an FS-1 spend. Later spends of those notes do not point back at the issuance transaction, because the spend carries `C̃ = C + t·H` and a membership proof, not the issuance index. The issuance transaction itself does reveal the asset id, each output's amount, each output's `commit`, and each output's `admitPub`, in the same way a coinbase output reveals its dest. `r` is encrypted to that `admitPub`, not published. ZIP 227 reveals the issue-note recipient as well. D2's option that publishes only the asset id and the sum, and not each output, is the tighter variant. The recommendation is the per-output opening above, so the supply audit can check every commitment the tree will hold without learning `r`.

Finalisation. ZIP 227 puts a `finalize` boolean on each issuance action. Once set, it stays set, and a later issuance of that asset is invalid. There is no separate cap field. A capped supply is an issuance with `finalize` set, including a first issuance that is also the last. One action's `value` is a u64, so it is at most `2^64-1`, and the sum of its output amounts is that same integer with no wrap. ZIP 227's `MAX_ISSUE` is `2^64-1` on the map. Shear uses that same ceiling for `issued`. A burn cannot drive `issued - burned` negative.

Rotation and loss. ZIP 227 says the issuer identifier is the encoding of the current validating key, and that this may change in a future specification of rotation. It also says a compromised issuer should finalise and start a new asset id under a new key. R10 does not rotate keys (D11). Loss or compromise of the issuer key is not a consensus event. Holders can still transfer the asset. Nobody can issue more. The issuer can still finalise, but only by signing with the key they still hold. There is no recovery transaction.

Public per-asset supply. The node keeps a map from `asset_id` to `(issued, burned, final)`. `issued` increases by the action's public value. `burned` increases by a valid burn. Supply in circulation is `issued - burned`, and a block that would make that negative is invalid. The map is public. It is not a view of hidden notes. ZIP 227's global `issued_assets` map is this map, without ZIP 227's reference note (a zero-value note to a fixed address). Shear does not need that reference note: the first issuance's output commitments are the first notes, and they are checked by the opening above.

The node applies each issuance and each burn in block order and updates the map after each one. A later action in the same block sees that running map. Two copies of one issuance, or two burns that each fit the block-start supply but together do not, fail that running check. The block's public supply record gains one list, only when the block issues or burns. Each entry is `asset_id` (32), the `issued` delta as u64le, the `burned` delta as u64le, and `final` as one byte, 0 or 1. The delta is the running change. A delta that does not fit in a u64, or that would make `issued` exceed `2^64-1` or `burned` exceed `issued`, is invalid. The list is omitted on a block that does neither, so a SHE-only block does not grow a field. The map is the fold of those entries from genesis. The issued-set digest is `SHA-256("shear-asset-set-v1" || u32le(n) || entries)`, entries sorted by `asset_id`, each entry `asset_id || issued u64le || burned u64le || final u8`. `n` is the number of assets in the map. That digest, at the spend's admit anchor and not at the tip, is the context for the send-output range statement. It is not a transaction byte.

SHE's emission does not enter this map. `supplyStep` keeps the separate SHE checks it has today: the coinbase commitment total, the interest equality, the pot and hash schedule equality, and the vault principal identity. A token amount is not added into any of those. The SHE report's burned argument stays the caller value it is today, default 0. A token burn is not passed into that argument. `auditPublicSupply` continues to check the public vault snapshot and still does not open notes. R69's per-block audit gains one more public equation beside those, not instead of them: for each asset id touched by the block, the map delta equals the sum of issuance actions minus the sum of burns in that block. A block with no issuance and no burn has an empty delta and the SHE audit is the whole audit. A hidden transfer does not change the map. That is what keeps a transfer from being a supply event.

## E. Privacy analysis

An observer of an ordinary transfer learns what they learn about a SHE send today, and nothing about the asset.

They see the transaction shape: kind, input count, output count, the 32-byte commitments, the 14433-byte range proofs, the FS-1 blob and records, the public fee in SHE, and the relay timing. They do not see `asset_id`, `asset_base`, or the amount. The recipient learns the amount and the one matching base from the section B opener, after a local equality against `G` and the issued bases. The sender already knows the base they built. That check is not on the wire. The ciphertext is still the 8-byte `amtCt`. They do not learn whether any non-SHE asset moved. The binding equation is the same point check as `verifyFlowConservation`. The fee is SHE either way, including a pure token transfer, which still pays the levy in SHE and therefore still looks like a send that pays a fee.

They do learn issuer activity when someone issues or burns. An issuance reveals the issuer key, the asset id, the description hash, each output amount, each output commitment, and each output's `admitPub`. `r` is encrypted to that key, not published. A burn reveals the asset id and the amount, and it is a spend, so it also shows an FS-1 membership and a SHE fee. Those transactions are supposed to be public. They are outside the anonymity set of ordinary sends. A wallet that wants a private transfer does not issue or burn in the same transaction as the transfer. R10 rejects a transaction that both spends a hidden token note and issues, because the combined transaction would be visibly an issuance and would shrink the send set. SHE inputs on an issuance are allowed only to pay the SHE levy. The recipient moves the new notes later, in a normal send.

Amounts on a send stay hidden by the same range proof and the same `amtCt` as today. The recipient names the asset by which base matched, not by a new ciphertext. Amounts on an issuance or a burn are public. That is the ZIP 227 trade for a public supply. The open costs one commitment check per issued asset. That cost sits on the wallet. It does not shrink the anonymity set, and it does not change what an observer sees.

Anonymity set. The admit tree is one tree (`fs1RootAt` over every note's pub and commit). A spend proves membership in that tree at the anchor, not in a per-asset tree. Many small assets do not shrink the membership set, as long as the commitments are indistinguishable and the transaction shape does not change. They do shrink the economic set of who could be the counterparty, and an observer who also saw the issuance knows how much of that asset exists and which commitments were created in public. Those public commitments sit in the same tree. The spend does not reveal which leaf it opened. ZIP 226's own privacy note is the one this design keeps: notes of the native asset and notes of other assets in the shared pool are indistinguishable, and the thing that is revealed is issuance, burn, and the native fee.

What would weaken SHE's privacy claim, and what R10 must not do:

- A second note tree, or a different range-proof length, for tokens. Observers would partition SHE notes from token notes. That is the failure ZIP 226 records for running two pool versions side by side.
- A public asset tag, a public output kind other than the send kind, an empty `issue` or `burn` field on ordinary sends, or an encrypted asset id present on token notes only. The levy weight and `txBodyDigestFs1` would both separate the two. A fixed-length encrypted id on every note, including SHE, would not partition the sets, and D12 declines it because it still changes every send's bytes.
- Omitting the asset base from SHE notes while including it for tokens (ZIP 226's native special case). One commitment function from genesis avoids that split. D9.
- Paying the levy in the token, if the fee's base were revealed so a miner could read it. The fee would name the asset on every transfer.
- A new relay class for token transactions.

R71. `docs/R71-DANDELION.md` is the timing rule in this tip. A local transaction is stemmed, one peer at a time, and fluffed later. `queueTx` in `node/src/store.js` takes that decision as `opts.stem`. The embargo, the stem pool, and the fluff are properties of the transaction as a relay object, not of its asset. R10 does not add a stem exception for issuance, burn, or token sends. Issuance is distinguishable by its bytes, not by skipping the stem. A token send that used a different embargo would mark itself even if the bytes matched. The R71 limitations in that document (a stem peer that sees a second spend, a dead stem edge that later fluffs from this node, several connections seeing one fluff wait) apply to token sends unchanged, because the node cannot see the asset either.

## F. Interactions

Vault and Reserve. Tokens do not lock (D4). `appendVaultLockNote`, `lockFundContext`, and `supplyIdentity` account one principal. `supplyStep` rejects a block whose note principal disagrees with that identity. A token lock would either be added into SHE principal, which is false, or would need a second principal the audit does not have. `isVaultLockNote` and `lockNoteIsLocked` treat a vault lock as locked until withdraw. There is no token withdraw. R10 adds a reject, in the lock path, when a lock note's value base is not `G`. It does not add a token balance to the vault. Wallet code that skips vault locks in `_spendableNanosOn` stays correct, because those locks remain SHE.

Pool and mining. Coinbase stays SHE. `sealCoinbaseNote`, `expectedCoinbasePays`, and the pot, hash, and fee kinds stay multiples of `G`. A block whose coinbase output opens under any other base is invalid. Shares and pool payouts are not retargeted at tokens. A miner is paid the SHE fee `tx.fee`, which is the levy, and the SHE subsidy. A token transfer pays that miner in SHE, the same way a SHE transfer does.

Wallet display. Spendable stays the SHE figure `displayedSpendableNanos` and `_spendableNanosOn` already show. Those two functions are not rewritten. They add `noteNanosExact` for every note `spendableNote` accepts, and `_spendableNanosOn` skips vault locks. `spendableNote` today accepts a note that has a height, an FS-1 anchor, the confirmation count, and a positive `noteNanosExact`. It does not look at a value base. A note stored with kind `issue` and the public issuance amount in `nanos` passes, and the sum counts those nanos as SHE. R10 adds one reject in `spendableNote`: the opened value base from section B must be `G`. A token note fails it, including kind `issue`, and is not an input to either sum. A SHE note that opens under `G` still passes the same function. The reject is a spendability filter. It is not a token display, it does not paint Spendable, and it is not an owner card. Showing a token balance remains an owner card (D5). This spec does not design that display, does not name a widget, and does not change the strings the wallet paints.

R70. `crypto/pq_hooks.js` is in this tip. `noteSetHash` hashes commitment bytes as a multiset. `pqTxSidecar` feeds it `commit` values from inputs and outputs and builds blinds from `commit` and `value`. `withPqSidecar` copies the transaction and sets `pq`. The R70 plan commit is not in this checkout, so this spec does not describe that plan's text. The requirement on the hooks is narrow: the sidecar must not grow an asset-id field, or the sidecar distinguishes token transactions. A later opening of a note for post-quantum recovery has to open `asset_base` as well as `v` and `r`, or the recovered note would lose its asset. That opening is part of R70's later pin work, not a change R09 makes. `hashDerivedBlind` today hashes a value; a hidden note has no public value, and R10 must not start passing a token amount into that function on the relay path.

R154. One proof per block is not in this tip. The object it would cover is the admit leaf this spec already has: the note's `commit`, which from genesis binds `v`, `asset_base`, and `r`. R10 does not wait for R154 and does not add a second leaf for the asset. A block proof specified later commits to those same leaves.

R163. Canonical share templates are not in this tip. A template rule that orders by fee, weight, or arrival treats a token send as a SHE send, because those three are the same bytes. A template must not filter on an asset it cannot see. Issuance and burn are public transactions and are ordered by the same fee rule as any other public transaction, not in a side lane. R10 does not add a template field.

## G. Wire and storage

Ordinary objects R10 does not resize.

Output of a hidden send, as `compactVout` already posts when the fields are present:

| Field | Size |
| --- | --- |
| `kind` | the send kind string |
| `noteCommit` | 32 |
| `commit` | 32 |
| `rangeProof` | 14433 when present |
| `viewTag` | 1 when present |
| `admitPub` | 32 when present |
| `rEph` | 32 when present |
| `rCt` | 32 when present |
| `amtCt` | 8 when present |
| `dest20` | 20 only when the output already carries it |

No asset field is added, and no encrypted asset id is added. `amtCt` stays 8 bytes on a SHE output and on a token output. The recipient recovers the base by the section B check, not from a new ciphertext. A coinbase output keeps `valueProof` (`R`, `z`, and public `v`) as `sealCoinbaseNote` builds it.

Spend record, 321 bytes, unchanged: `0xF1`, spend tag 32, `C̃` 32, `O~||I~||R` 96, SA+L 160.

Aggregate `tx.fs1`, unchanged: 35-byte head (`0xF1`, depth 7, `n`, root 32) plus the FCMP whose length is `proof_len(n, 7)` in the vendored FCMP code. That length depends on the input count only. R10 does not add a per-asset FCMP.

Issuance, present only on an issuance transaction, kind `issue`. The field is absent on a send, not present as an empty list. `tx.issue` and `tx.burn` use the same raw-byte encoding the transaction already uses for `tx.fs1`. A transaction carries at most one of them.

One action, bytes in this order:

| Field | Size | Rule |
| --- | --- | --- |
| version | 1 | `0x01` |
| issuer | 32 | ed25519 verifying key |
| asset_desc_hash | 32 | as in section B |
| flags | 1 | bit 0 is finalise; every other bit must be 0 |
| value | 8 | u64le, the sum of the output amounts |
| n_out | 2 | u16le, at least 1, and the sum of the amounts equals `value` with no wrap |
| outputs | `240 · n_out` | for each output, in order: `commit` 32, amount u64le, Schnorr `R` 32, Schnorr `z` 32, `admitPub` 32, `noteCommit` 32, `rEph` 32, `rCt` 32, `amtCt` 8. The note kind is `issue`. No asset ciphertext is added. The recipient uses the section B opener against this action's base |
| sig | 64 | ed25519. The message is `shear-asset-issue-v1`, the pre-action issued-set digest, the action bytes above, and SHA-256 of the SHE input commits in order. Those extra parts are not stored twice |

The description string is what the issuer hashed. It is not required on the wire. Publishing the hash is enough for uniqueness. Wallets that want a name keep it locally. ZIP 227 warns against displaying the raw description as the asset's name. Shear wallets do not display a token name: D5 (a) specifies no token figure, and Spendable is not that display.

Burn, present only on a burn transaction, absent on a send:

| Field | Size | Rule |
| --- | --- | --- |
| asset_id | 32 | not the SHE id |
| value | 8 | u64le in `1 .. 2^63-1` |

Storage. The admit tree gains no new leaf type. The new state is the public map `asset_id → (issued u64, burned u64, final u8)`, updated once per block after the block's issuance and burn actions verify, and covered by the R69 delta in section D. SHE is not a row in that map. The map is consensus state. It is safe to prune issuance bodies only after the commitments they created are in the admit tree and the map delta is in the block's supply record. R10 does not prune them. That choice belongs with R154's sync story, which is not in this tip.

Verify cost per transaction, against today. No timing was measured.

| Work | Today | R10 ordinary send | R10 issuance | R10 burn |
| --- | --- | --- | --- | --- | --- |
| FS-1 | one `fs1VerifySpend` | one, same blob | one only when SHE inputs pay the levy; a token input is invalid | one, same as a send |
| Range | one `verifyRange` per hidden output | the same count, same 14433-byte proof; the base is a witness; the issued-set digest is the one at the admit anchor | none on issued outputs; the amount is public | the same as a send, on any hidden change |
| Opening | `verifyValue` on coinbase | unchanged for coinbase | one opening per issued output, under `asset_base` | none for the burn term |
| Balance | `verifyFlowConservation` | the same equation, and the empty-`vout` reject stays | SHE inputs and the fee. SHE change may be absent, so `vout` may be empty. Issued outputs are not in `tx.vout` and stay out of the sum | the same equation plus `burn_value·asset_base`. A full burn may have an empty `vout`. The output sum is then the identity |
| Signature | spend auth inside FS-1 | unchanged | one ed25519 verify, plus FS-1 auth when SHE inputs are present | FS-1 auth |
| Supply | `supplyStep` SHE integers | unchanged | `issued` increases by `value`, checked against `2^64-1` | `burned` increases by `burn_value`, and `issued - burned` stays non-negative |

The dominant cost of a send remains the one FS-1 verify plus one range verify per output. The recipient's `openNoteAmount` is not part of that node cost. It is one unwrap plus one equality `C = v·B + r·H` for `G` and for each issued base. R10 does not add a proof object. The range statement is larger by the canonical-base witness and by the issued-set context. That can cost more inside the same proof. It must not add a second proof, and it must not change the byte length. An issuance adds one ed25519 verify and one opening per output, and an FS-1 verify when SHE inputs pay the fee. A burn's dominant cost is the same FS-1 verify as a send.

## H. Work breakdown for R10

R10 starts only after combined-1120 has landed. Until then it does not edit the files that work is touching. In this tree those include `wallet/lib/shear_ledger.dart`, `shear_note.dart`, `shear_admit.dart`, `shear_ristretto.dart`, `shear_sodium.dart`, `shear_tip_tick.dart`, `main.dart`, `shear_lock.dart`, `shear_session.dart`; `wallet/bin/e2e_wallet.dart`; `node/src/rpc.js`, `node/src/store.js`, `crypto/mempool.js`, `crypto/admit_v3.js`, `crypto/fs1_spend.js`, `crypto/note.js`, `node/src/p2p.js`; the e2e net and tip-gap drivers; the wallet `follow_*`, `tip_*`, and `note_open_*` tests and the other tests in that same batch; the bundled miner sources; `site/whitepaper`. The same batch names `wallet/lib/shear_follow_wire.dart`. That path is not in this tree, and R10 does not create it. After that landing, the note, spend, admit, and wallet files that exist above are R10's files. This spec does not edit them.

New file, which does not collide with that list: one module for asset-id derivation, the issuance and burn parsers, and the public supply map. The balance equation, the empty-`vout` exception for `burn` and `issue`, and the range statement stay in `crypto/note.js` and `crypto/native/admit/src/bpplus.rs`. The same file's `openNoteAmount` learns the base. After combined-1120 has landed, the wallet copy of that opener in `wallet/lib/shear_note.dart` learns it the same way, and `spendableNote` in `wallet/lib/shear_ledger.dart` gains the reject for a base other than `G`. `displayedSpendableNanos` and `_spendableNanosOn` are not edited. Their sums change only because `spendableNote` rejects the token note. The lock reject stays next to `lockFundContext` in `crypto/reserve_vault.js`. The per-asset delta stays next to `supplyStep` and `auditPublicSupply`. `crypto/levy.js` adds the kinds `issue` and `burn` to the taxed set. A non-mint transaction that already has inputs is charged `levyFromWeight` by the current fallback, so naming `burn` does not change that number. Naming the kind keeps the fee if the fallback later changes. `issue` is named so the floor applies to the kind. The unit stays `tx.fee` in SHE. No rate change. `crypto/pq_hooks.js` should not gain a field.

Order of work, red test first, each test failing before the change that makes it pass:

1. Derivation. A test that SHE's base equals `G`, that two issuers or two descriptions do not share an `asset_id`, and that a token base is not `G`.
2. Issuance parser. A test that a bad signature, a replay of a valid action after the map has moved, a second copy in the same block, a second issuance after finalise, a SHE id, a commitment that does not open under the recomputed base, a running `issued + value` past `2^64-1`, a token input, and an unpaid SHE fee are rejected by the node. The node does not decrypt `amtCt`. A recipient-side test refuses a wrap that does not open to the public amount. A valid action increases the public map by the published value and leaves those outputs out of the SHE conservation sum.
3. Burn and balance. A test that equal token inputs and outputs plus a SHE fee pass the section C equation; that a created token with no input fails; that a burn of SHE fails; that a burn larger than the running `issued - burned` fails; that two burns in one block which each fit the block-start supply but together do not are rejected; that a burn with no matching token input fails; that the map decreases by the burn. The same test has a full burn with an empty `vout` pass, an exact-fee issuance with an empty SHE `vout` pass, and an ordinary send with an empty `vout` still fail.
4. Shape. A test that a token send has no issue field and no burn field, that its `txBodyDigestFs1` preimage matches a SHE send with the same outputs, and that the range proof length is still 14433.
5. Guards. A test that a lock whose base is not `G` is rejected, and that a coinbase output whose base is not `G` is rejected. `supplyStep` on a SHE-only block stays as it is.
6. Opening and Spendable. A test that `openNoteAmount` unwraps the existing 8-byte `amtCt`, accepts the one positive-`v` base where `C = v·asset_base + r·H`, returns null for a token note checked only against `G`, and returns null when two positive bases match. A zero-value SHE note, `C = r·H`, opens under `G` after another asset has been issued. A zero-value output under any other base is rejected at creation, and the opener does not return it as that asset. A positive SHE note still opens under `G`. A test that `spendableNote` rejects a note whose opened base is not `G`, including kind `issue` with a positive `nanos`, and that this note is absent from the sum `_spendableNanosOn` computes. The test does not read a painted string. `displayedSpendableNanos` is not given a new branch.

Those tests run on a light host, one file at a time, under that host's light lock. They do not run on the CoS host, on DESKTOP-ODTSQ56, or on a laptop. They do not take a heavy slot. Rebuilding the native range prover is a native build. It is not a light-host run. It needs an owner card before any heavy slot, and this spec does not schedule that build.

Host need for the red tests in steps 1 to 6: a light host that already has the node dependencies. No new toolchain. The native statement change is the step that waits on the owner card.

Effort. The public map, the issuance parser, and the burn parser are a few days once the bytes in section G are accepted. The hidden base inside the range statement, keeping the proof length and the single FS-1 verify, is the long part: on the order of two to four weeks for one implementer, including the red tests above and the review. That estimate does not include a heavy-slot soak, and it does not start before combined-1120 has landed and the owner has given the R14 GO. If the range statement cannot keep the length in section G, the implementer stops and raises a card instead of shipping a longer proof.

## I. Owner decisions (ruled, C-530)

Raskul ruled every item on 26 Nov 2026 at 21:14 GMT (INBOX C-530): option (a) on all twelve. Each item below keeps its options and reasoning for the record. These rulings bind the R10 implementation.

Every consensus byte, the R14 pin and the genesis change still need Raskul's separate GO. These rulings are not that GO.

D1. Asset model. Ruled (a), C-530: same note tree, hidden tag, public issuance (ZIP 226/227 adapted). Options: (a) the same note tree, hidden tag, public issuance, as ZIP 226 and ZIP 227 adapted in this document; (b) a second note tree for tokens; (c) transparent tokens with no hidden amount. Recommendation: (a). A second tree, or a transparent amount, partitions SHE from tokens and weakens the privacy claim section E is written to protect.

D2. Who may issue, and whether issuance can be finalised. Ruled (a), C-530: any ed25519 issuer key, ZIP 227 finalise flag, public per-note openings, recipient wrap from `wrapBlind`, SHE input only to pay the levy. Options: (a) any ed25519 issuer key, with ZIP 227's finalise flag, public per-note openings, the recipient wrap from `wrapBlind`, and a SHE input only to pay the levy; (b) any issuer key, but the wire publishes only the asset id and the sum, not each output's amount; (c) an allowlist of issuer keys; (d) no issuance until a later card. Recommendation: (a). It matches the public-issuance half of the starting recommendation, it gives the supply audit a recomputable commitment, the recipient can spend, and finalise is the cap. (b) is the alternative if the owner wants issuance recipients hidden. (c) and (d) are closed worlds this draft does not assume.

D3. Which asset pays the levy. Ruled (a), C-530: levy in SHE only (`tx.fee` under `G`) on token and SHE transfers alike. Options: (a) SHE only, as `tx.fee` under `G`, on token transfers and SHE transfers alike; (b) the asset the transfer moves, revealed so the miner can read it; (c) the asset the transfer moves, hidden. Recommendation: (a). (b) names the asset on every transfer. (c) does not pay a miner who cannot see the fee. Coinbase already pays SHE.

D4. Whether tokens may enter Vault or Reserve. Ruled (a), C-530: tokens may not enter the Vault or the Reserve. Options: (a) no; (b) yes, with a second principal and a second audit. Recommendation: (a). The vault identity and `supplyStep` are one SHE principal. A second principal is a different design and is not justified by the token row.

D5. Wallet display of token balances. Ruled (a), C-530: Spendable stays the SHE sum; `spendableNote` rejects any other value base (C-519). Options: (a) Spendable stays the SHE sum, no token figure is specified, and `spendableNote` rejects a note whose opened value base is not `G` so a token amount cannot enter that sum; (b) a separate token figure, designed only after an owner card; (c) add token amounts into Spendable. Recommendation: (a). The reject is a spendability filter, not a display. `displayedSpendableNanos` and `_spendableNanosOn` stay the sums they are. R10 does not change the Spendable strings. (c) paints Spendable with units a SHE send cannot spend. (b) is an owner card and is out of this spec.

D6. Landing of R10 before public testnet. Ruled (a), C-530: hidden tag and issuance in the public-testnet genesis; the pin still needs a separate R14 GO. Options: (a) the hidden tag and the issuance rules are in the genesis that public testnet uses; (b) public testnet starts as one asset and grows the tag later. Recommendation: (a). The owner ruling of 12 Nov 2026 15:46 GMT puts R09 and R10 before genesis because there is no hard fork after mainnet. A public testnet that starts without the tag would need a new genesis to gain it. This still needs the owner's GO on the R14 pin. It is not a licence to ship the pin inside R09.

D7. Issuer signature. Ruled (a), C-530: ed25519 issuer signatures. Options: (a) ed25519, which the tree already verifies; (b) BIP 340 on secp256k1, which is ZIP 227's issuance signature. Recommendation: (a). A second curve is not required for a public signature. ZIP 227's scheme byte can be revisited later without changing `asset_id`, if the owner wants that migration. R10 uses one scheme.

D8. Asset-id hash. Ruled (a), C-530: SHA-256 asset-id hash. Options: (a) SHA-256 with the domain strings in section B; (b) BLAKE2b-256 and BLAKE2b-512 as ZIP 227 writes them. Recommendation: (a). The note commit, the FS-1 body, and the PQ note-set hash in this tip are SHA-256. A second hash family is not required for the derivation. The domain strings keep the outputs distinct from those other SHA-256 uses.

D9. SHE's value base. Ruled (a), C-530: SHE's value base stays `G`. Options: (a) SHE's base is the existing `G`, and every note including SHE uses `C = v·asset_base + r·H` from genesis; (b) ZIP 226's native special case, where the native note commitment omits the asset base; (c) a freshly hashed SHE base, so today's `G` is abandoned. Recommendation: (a). (b) is two commitment functions. (c) rewrites the SHE equation that `verifyFlowConservation` already checks. (a) keeps that equation for every ordinary transfer.

D10. Burn placement. Ruled (a), C-530: public burn action; SHE is not burnable. Options: (a) a public burn action, absent from ordinary sends, SHE not burnable; (b) ZIP 226's burn set inside every transfer, empty when nothing burns. Recommendation: (a). (b) changes the shape or the weight of every send. The amount and the asset id of a burn stay public either way.

D11. Issuer key rotation. Ruled (a), C-530: no issuer-key rotation in R10. Options: (a) no rotation in R10; key loss stops further issuance and does not by itself finalise; holders keep transferring; (b) a rotation signature that moves an asset id to a new issuer key; (c) key loss finalises the asset by consensus. Recommendation: (a). ZIP 227 leaves rotation to a later specification and tells a compromised issuer to finalise and start a new id. (b) is that later specification. (c) finalises an asset the issuer may still have meant to issue, without their signature.

D12. How a recipient learns the asset. Ruled (a), C-530: the asset is inferred from the existing wrap; v=0 accepts only SHE. Options: (a) unwrap `(v, r)` once from the existing `amtCt` and `rCt`, then accept the unique positive-`v` base in `{G}` plus the issued bases where `C = v·asset_base + r·H`, while `v = 0` accepts only `G` and a zero output under any other base is rejected; (b) add a fixed-length encrypted asset id on every note, including SHE. Recommendation: (a). The ciphertext and the send preimage stay as they are today, a positive token note opens under its own base, and a zero SHE note still opens after other assets exist. (b) does not partition SHE from tokens, but it adds a field to every output and changes `txBodyDigestFs1` for every send.

## Sources

These are the public specifications this draft uses. ZIP 226 and ZIP 227 are Draft. Nothing here treats a draft as an owner ruling. The owner's rulings on this document are C-530, recorded in section I.

- ZIP 226, Transfer and Burn of Zcash Shielded Assets. <https://zips.z.cash/zip-0226>
- ZIP 227, Issuance of Zcash Shielded Assets. <https://zips.z.cash/zip-0227>
- ZIP 224, Orchard. Background for the action and the value commitment those drafts extend. <https://zips.z.cash/zip-0224>
- ZIP 209, Prohibit Out-of-Range Chain Value Pool Balances. ZIP 227 cites it for keeping circulating supply from going negative. <https://zips.z.cash/zip-0209>
- BIP 340, as the issuance signature ZIP 227 instantiates. Cited because D7 declines it. <https://github.com/bitcoin/bips/blob/master/bip-0340.mediawiki>

ZIP 230 is withdrawn. This spec does not use it as a wire format.
