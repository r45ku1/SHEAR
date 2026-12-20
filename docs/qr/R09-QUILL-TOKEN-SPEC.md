# R09 on QUILL: confidential token spec

Owner rulings: SY-7 B (C-942), write a QUILL R09 token spec in this slice, hash-only (C-887), each
open choice a NEEDS-OWNER card, and a supply review of the spec by the lanes before any token
build (Supply Auditor N3); SY-9 A (C-944, amended by C-956 and C-957), a token payment is a batch
of two plain spends; SY-16 A plus one name ever (C-951); the creation tool is an addable vortice
(C-954) with a Rust core (C-955); token payments look like SHE batches (C-956); the batch levy
floor (C-957); SY-17 A, a 24-word creator phrase (C-958, C-959); SY-18 C, a public maximum
(C-960); SY-19, every creation and every later issuance pays the levy ceiling (C-961, C-962);
SY-20 A, no burn and no claim-back (C-963); SY-21 A, name and decimals set once (C-964). This
spec replaces, for QUILL, the v12 R09 spec of C-530 (ed25519, Pedersen, SHA-256), none of whose
parts QUILL can use. Nothing here is built until the cards in section 3 are ruled and the lanes
have reviewed the supply rules (C-942). Public copy says "Shear's Quantum-Immune Ledger Locks".

## 1. What is fixed (whitepaper v3.3 section 3; rulings)

1. Tokens live in the note tree with SHE and move the same way. A note's asset is hidden like its
   amount: every note already commits to (value, asset tag, owner tag, rho, blind), the tag is 48
   bytes and never public in a payment (`crypto/qr/note.js`, `params.js` `assetTag`), and SHE is
   `SHE_ASSET`. The note format does not change. A note's value is 64 bits.
2. Every transaction balances for each asset separately, proved without showing which assets it
   moves.
3. Each token's total issuance is public. New units come only from that token's own public
   issuance, never from a payment.
4. Tokens never create SHE and never count towards SHE's supply. The levy, the pot, the hash
   bonus, Reserve locks, locked return, claims and DINS credit are SHE only. Their statements
   keep refusing any other tag (reason `asset`), as they do today.
5. A token payment (SY-9 A) is a batch of two plain spends, one per asset, each balanced on its
   own. There is no new transfer shape. A batch shows one public levy, not one per spend (C-956
   A), so no spend of it stands out as the one that pays nothing; the levy is paid in SHE, and
   the token spend's own part of it is 0. The levy floor holds per batch: a batch of n spends
   pays at least n rho (C-957, built: `levyRefuse` in ledger.js), so a token payment pays at least
   2 rho.
6. Wallets also send SHE-only payments as batches of the same shape, some of the time, as cover
   (C-956 A): a token payment cannot be told from a SHE batch by its kind, its part sizes or its
   levy field.
7. No token is ever burned, and no send is ever taken back (C-963): tokens sent to a wrong or dead
   address stay counted in the public total, and a confirmed send is final. The wallet guards the
   send screen instead (section 2.6).

## 2. The parts

### 2.1 A token's identity and its name (C-951, C-964)

A token has a name, chosen by its creator at creation and public. A name may be created once on
the whole chain: a creation that names a name already taken is refused (`token_name_taken`), so
the second creator of a name is refused whoever it is. A name is written in a closed alphabet
(SY-23 A, C-997): capital letters A to Z, digits 0 to 9 and hyphens inside the name, 3 to 12
characters. It is stored only in that form, so two names are the same exactly when they are the
same text, and no name has a look-alike from another alphabet. A name outside the alphabet is
malformed and refused. The names `SHE` and `RHO` are never a token's (`token_name_reserved`): the
check is made on the name in its one stored form, as every name comparison is (SY-28 A item 3,
C-1005; Supply Auditor round 6 P3-2), after the alphabet check, so a name is refused as reserved
exactly when its text is `SHE` or `RHO`, and any other spelling of them (small letters, letters
from another alphabet) is outside the alphabet and refused as malformed before it.

A token's tag is `assetTag` over its creator's fingerprint (section 2.4) and its name (issuer-bound,
SY-16 A): 48 bytes, SHA-384 based like every other hash in QUILL. It is public in the token's own
issuances, where the amounts are public too (item 3), and never in a payment.

A tag is the chain's, not the creator's (SY-28 A item 1, C-1005; Supply Auditor round 6 P2-1): a
node works the tag out itself from the creation's public fingerprint and name, and refuses a
creation that shows any other tag (`token_tag`). The registry (section 2.2) keeps every tag in
use, and a creation whose tag is already a token's is refused (`token_tag_taken`). So no creation
can take another token's tag and issue under it past that token's maximum, and every later
issuance is held to the one entry its tag names.

A token's number of decimal places is set at creation, 0 to 18, and is public. The name and the
decimals are set once and never change (SY-21 A): a later issuance carries neither, and one that
does is malformed and refused.

### 2.2 The token registry in chain state

The chain keeps one entry per token: its name, tag, creator fingerprint, decimals, maximum supply
and issued total. The entries are the leaves of a tree in name order, and its root is a new part
of every block's template (`tokenRoot`), so the header covers the registry as it covers the note,
claim and lock trees. A creation adds a leaf; a later issuance raises its issued total. Nothing
else changes an entry.

The registry grows by one leaf per creation, and only by a creation. Its spam rule is the creation
fee (C-951, the cost B named; C-961): every creation pays the levy ceiling, 0.001 SHE, so a name
costs 0.001 SHE and the registry grows by at most one leaf per 0.001 SHE paid. Names are first come,
first served; the fee is the only limit, besides the block size. (At that price a squatter takes
1,000 names for 1 SHE. A higher price for a name would need a fee above the levy ceiling, which no
ruling gives.)

### 2.3 Per-asset spend statement

A plain spend (2-in/2-out) proves, besides what it proves today:
- both inputs and both outputs carry one tag `A`, hidden;
- a dummy input or output carries `A` as well;
- the balance `in = out + fee` holds in `A`;
- `fee` is 0 unless `A` is SHE.

A batch proves each of its spends so, with each spend's fee hidden, and that the fees together are
the batch's one public levy (C-956 A). Its floor and its cap are checked on that levy: a batch of
n spends pays at least n rho (C-957) and at most n x 0.001 SHE (SY-25 A, C-999), the cap of each
spend summed, as today's per-spend check allows. A spend that moves SHE alone is the spend of today. This is a change to the
spend statement (Binius64), to the batch format (one levy field) and to the prover: a consensus
change, built and pinned under the Owner's GO. Its cost is measured, not guessed.

Before any of it is built, the new statement gets a soundness review by the lanes: that one
hidden tag binds all four notes, dummies included, so no spend can move value from one asset to
another; that the fee is 0 in every asset but SHE; that the hidden fees sum to the public levy;
and that SHE spends prove nothing less than they do today. The first build step is a red test
that a spend proof mixing two tags is refused (Proof and Soundness Auditor, lanes round 5).

A token payment, like any batch, may be replaced as a send is (Owner ruling C-1005, SY-28 A
item 9; Mutation Engineer SY5-5): a batch with the same spend tags, as many spends and outputs,
none of the waiting copy's outputs, and the levy raised by at least 100 rho for each spend, at
most three times (`replacementFault`, `honestQBatchReplace`; QR-DESIGN, the mempool).

### 2.4 The creator phrase and the fingerprint (C-958, C-959)

A token's creator holds a secret made from a 24-word creator phrase (24 words, not 12, for the
post-quantum margin). The phrase is the only seed phrase anywhere in the wallet (C-959): the
wallet has no money recovery phrase and gains no other. The token-creation tab (section 2.7)
makes the phrase and shows it once, at the first creation, for the creator to write down or learn;
on any new install the creator enters it (the entry has a show/hide toggle) to reclaim their tokens.

- The secret is the phrase stretched by a SHA-384 based key derivation (hash-only, C-887). The
  words come from Shear's own list of 2,048 plain, common words, each told apart from every other
  by its first four letters (SY-24 A, C-998): no list is taken from elsewhere, so there is no
  licence question.
- A token's fingerprint is one SHA-384 hash over the secret and the token's name (a hash of the
  issuer secret, C-958, taken with the name so that tokens do not show their creator). The chain keeps
  only the fingerprint, in the token's registry entry. One creator's tokens have unrelated
  fingerprints, so the registry does not show which tokens share a creator.
- A later issuance proves, inside its Binius64 proof, knowledge of a secret whose hash with the
  token's name is the stored fingerprint. The secret is never shown.
- A wallet given the phrase finds its creator's tokens by hashing the secret with each name in the
  registry and comparing fingerprints.
- The creator stays hidden: the chain shows that someone created or issued a token, its name, its
  maximum and the amounts issued, and not who (C-961).

### 2.5 Issuance: a new block item kind

`issue` is a new kind. By the closed kind set (QR-DESIGN section 27, R43) every node must run the
same kinds; QUILL is not yet live (build forwards), so it enters the rules before testnet, and it
changes consensus bytes like any new kind. There are two forms:

A creation (the first issuance of a name) shows in public: the name, the decimals, the maximum
supply (SY-18 C, C-960), the fingerprint, the tag and the amount issued. A later issuance shows in
public: the tag and the amount issued, and no name, decimals or maximum. Both:
- make the issued amount as hidden token notes (1 or 2 outputs, the owner tags hidden);
- pay exactly the levy ceiling, 0.001 SHE (`LEVY_CAP_RHO`), with the transaction's whole fee in
  that sum, not on top (C-961, C-962), from one SHE input with SHE change; less is refused;
- prove that the token notes sum to the public amount, and, for a later issuance, the creator's
  authority (section 2.4);
- never name SHE: an issuance whose tag is `SHE_ASSET` is refused by consensus (reason `asset`),
  since new SHE comes only from the pot, the hash bonus and the locked return (Supply Auditor P2-2).

The supply rule (SY-18 C): the maximum is set at creation, in base units, at most 2^63 - 1
(SY-28 A item 2, C-1005; Supply Auditor round 6 P2-2), and is never raised; a node refuses a
creation whose maximum is 0 or above 2^63 - 1 (`token_max`), and any issuance that would take the
issued total past the maximum. A note value is 64 bits, so with the maximum below 2^63 neither the
issued total, nor any amount issued, nor the sum of two token notes can wrap.

### 2.6 Supply audit

The Public Supply Audit (R69, `crypto/qr/supply.js`) grows one line per token: the replay keeps
its own registry, holds every issuance to the rules above, and publishes each token's name,
decimals, maximum and issued total. SHE's figures do not change, since tokens are not SHE (item
4). With no burn (item 7) a token's circulating supply is its issued total.

The replay's levy sum (`levyOf` in supply.js) today reads `fee` from every kind but a batch.
Before `issue` exists it gets one explicit case for each kind: plain send, batch (its one levy,
C-956), issue (whose SHE levy counts like any other), claim, lock and Reserve. A kind it does not
know stops the replay as a mismatch, and is never counted as 0 (Supply Auditor P3-3, Protocol F7).

### 2.7 Wallet

A wallet shows a token's balance only from notes it can open, as for SHE (C-519: figures are
chain-proven, never painted). A token's name and decimals come from the registry or from nowhere.
Integer units chain to screen (C-590): the base units, shown with the token's decimals.

Token creation is not in the wallet by default (C-954). It is an addable vortice: the user enters
its vort1 string and the creation tool appears as a new tab, the way The Reserve and The Join are
added. The vortice never mints SHE (`VORTICE_NO_MINT`; only The Reserve extra-mints). The v12
vortice key (`crypto/vortex.js`) is a SHA-256 form that fetches a bundle from an origin; its QUILL
form is SHA-384 throughout and fetches nothing: the key names the tool's program id and the
SHA-384 hash of the tab's code as the wallet ships it, and the wallet shows the tab only when that
hash is the code it holds. No code is downloaded and nothing phones home.

The tool's logic (the creator phrase and secret, the fingerprint, the issuance and its proof) is
written in Rust, the most secure of the languages at hand and the language of the Binius64 prover
and the wallet's native libraries (C-955). The tab is a thin Flutter screen over that Rust core,
called the way the wallet already calls its native libraries, and keeps the wallet's layout (no
redesign).

The send screen guards every send, of SHE and of tokens alike (C-963, wallet UI only, no consensus
change): the address checksum refuses a mistyped or garbled address before sending; the confirm
screen shows the start and end of the address in large text with the amount; a first send to an
address never used before is warned; and a guard stops an address swapped on the clipboard.

## 3. Choices (cards)

Ruled: SY-16 A with one name ever (C-951), SY-17 A (C-958, C-959), SY-18 C (C-960), SY-19 as the
levy ceiling for every creation and later issuance (C-961, C-962), SY-20 A (C-963), SY-21 A
(C-964), SY-23 A (C-997), SY-24 A (C-998), SY-25 A (C-999). No card is open.

## 4. Consensus and build order (after the cards and the supply review)

Each step is red-first, and each consensus step is pinned under GO:
1. The per-asset spend statement and the one-levy batch (consensus). Its tests: a token spend
   balances in its asset; a mixed-asset spend is refused; a token spend that proves a fee above 0
   is refused; the hidden fees sum to the levy; a batch's floor and cap are on its levy; a token
   payment and a SHE cover batch in one block have the same item kind, the same part sizes and
   one levy field (Privacy Auditor, C-956); SHE spends are unchanged.
2. The token registry and the `issue` kind, with the supply rule. Its tests include: a creation
   paying less than 0.001 SHE refused; a creation of a taken name refused; a name outside the
   alphabet, of 2 or 13 characters, with a leading or trailing hyphen, or SHE or RHO (`token_name_reserved`), refused; a
   creation whose maximum is 0 or 2^63 refused (`token_max`), and one at 2^63 - 1 taken; an
   issuance past the maximum refused; a later issuance that carries a name, decimals or a maximum refused; a later
   issuance without the creator's proof refused; an issuance whose tag is `SHE_ASSET` refused
   (reason `asset`); a creation that shows a tag other than the one worked out from its
   fingerprint and name refused (`token_tag`); a creation whose tag is already a token's
   refused (`token_tag_taken`); and the replay's levy sum stopping on a kind it does not know.
3. The supply audit's token lines.
4. The wallet: the creation vortice (Rust core, Flutter tab) with the creator phrase, token
   discovery and display, cover batches, and the send-screen guards.

The lanes' supply review of this spec (Supply Auditor N3) comes before step 1.
