# R170 The Shear Buidl on QUILL: design note

Roadmap R170 (P1, Type Y): an open, full-stack layer where any developer or AI agent can build on
Shear in any programming language: open node and wallet interfaces for apps, plus on-chain
programs compiled to one common format that every node checks the same way, built into the chain
rules before testnet so no fork is needed later, and using only Shear's own quantum-safe signing,
hashing and locking functions. This note reads the row against the whitepaper (v3.3, section 13)
and the QUILL rules. The whitepaper says "The detailed design is still to be done", so nothing
here is built; each choice is a NEEDS-OWNER card in the channel (SY-10, SY-11).

## What the whitepaper fixes

1. Apps and services use Shear's open node and wallet interfaces.
2. On-chain programs are written in any language and compiled to WebAssembly (WASM), one common
   format every node runs and checks in exactly the same way.
3. Programs get Shear's own quantum-safe signing, hashing and locking functions (Shear's
   Quantum-Immune Ledger Locks) and cannot bring in any other cryptography.
4. Programs keep Shear's privacy: no amounts, addresses or links between transactions exposed.
5. It is built into the chain rules before public testnet, so no fork is needed later.

## Where QUILL stands

- Interfaces (item 1): the node's entry points (`QNode.submitTx`, `acceptBlock`, `serve`,
  `serveScan`, `syncChain`) and the peer protocol (`peer.js`, section 34) are the node interface
  today; there is no stable, versioned app interface and no wallet library yet (the QUILL wallet is
  slice 6).
- Programs (items 2 to 4): nothing. Every QUILL transaction is one of five fixed kinds, each with
  its own proof statement, and the ledger refuses any other kind (`tx_kind`, R43).
- Hashing is SHA-384 throughout; locking is the QUILL lock tree; there is no signature scheme in
  QUILL yet (hash-based signatures are on the pre-mainnet gate list, section 36).

## The central tension

Item 2 says every node runs the program; item 4 says the program exposes nothing. A node can only
run a program on what it can see, and on QUILL every amount and owner is hidden in a note. So
either the program runs where the secrets are (the wallet) and every node checks a proof that it
ran (item 2 then means "checks in exactly the same way", the proof check), or the program runs on
every node over public state only, and then it cannot touch a hidden note without showing it.

## Card SY-10 (posted): how programs run

- A (recommended): proven execution. A program is WASM; the wallet runs it on its own notes and
  makes a proof that this WASM program, run on these hidden inputs, gives these hidden outputs;
  every node checks the proof the same way. Keeps item 4 and needs a WASM proving system built
  on SHA-384 (research: no such Binius64 system exists today; this is the large part).
- B: public execution. Every node runs the WASM program on public state (program storage, public
  sums); programs never read hidden notes. Simple and deterministic, but anything a program does
  with money shows it, against item 4.
- C: both, B first for public-only programs (names, registries, issuance rules) and A later.

## Card SY-11 (posted): what goes into the chain rules before testnet

Item 5 asks for no fork later. Any rule that later lets a new kind of transaction in is a fork
unless the rules already name it. Options:
- A (recommended): reserve now a program transaction kind and a program-state root slot in the
  body root, both refused or held at zero until a ruled activation height (the way the
  block-proof slot is held at zero by R176). The formats then do not change later. Turning it on
  still needs the program checker in every node by that height, so it is a scheduled upgrade,
  not a free one; the reserve only keeps today's blocks and transactions valid under it.
- B: reserve nothing until the design is done (a fork later, or a later testnet start).
- C: build the whole layer before testnet (needs SY-10 and the proving research first).

Nothing in this note is built until the cards are answered.

## Rulings (15 Dec 2026)

- SY-10 A (C-945): proven execution. The wallet runs the WASM program on its own notes and
  proves the run; every node checks the proof. Privacy (item 4) holds.
- SY-11 C (C-946): the whole program layer is built before testnet. No chain reset or pin
  without an Owner order. Replaced by WR-2 D (C-980), below.
- WR-2 D (C-980): the program layer is not in the testnet or mainnet launch rules. Its work
  starts now on its own branch, in its own window, apart from the launch work, so it never holds
  launch up. It is tested on a private test chain, switched on at a ruled height on testnet, and
  reaches mainnet as one announced upgrade at a ruled height, with months of notice. "No hard
  fork after mainnet" is relaxed for this one upgrade only.
- SY-22 (C-965): the proving research of the questions below runs in its own Research window.
- WR-5 A (C-984), reaffirmed with WR-6 A (C-985): program state lives only in the user's own
  hidden notes. There is no public program storage and no program-state root, and no public
  shared pots (no Uniswap-style pool): private person-to-person swaps are the exchange path.
  Program transactions are one visible `program` kind, and every transaction inside the kind
  looks the same: which program, who and what stay hidden. Plain payments do not carry the
  machine. So the public execution of card SY-10 B, and the program-state root slot of card
  SY-11 A, are not taken: both stand above only as the cards were put.

What follows: the layer cannot be built before its proving system exists, and none exists for
WASM on SHA-384 today (Binius64 proves fixed statements, not a machine). The research comes
first and must answer:
1. The machine. Prove WASM directly, or compile WASM to a smaller machine (a RISC-V or a
   register machine of our own) and prove that. Each choice has a different cost per step and a
   different compiler to trust.
2. The proof system. A machine proof over binary fields with SHA-384 commitments, hash-only (no
   pairings, no elliptic curves: C-887), at a soundness the gate list accepts.
3. Composition. A program proof must bind to the spend statement it moves notes with, so a node
   checks one transaction. That is recursion or a shared commitment, the same SHA-384 recursion
   R176 gates the block proof on.
4. Cost. Proving time and memory on a phone for a program of a given size, and verifying time
   in a node, measured, not guessed. A program too dear to prove on a phone is not a wallet
   program.
5. Program state. Ruled (C-984, C-985): only in hidden notes, so the question left is how a
   program's notes are laid out and how a node bounds what a program transaction adds. The
   lanes review it for supply before any R170 build: no program state may hold, make or move SHE outside the spend
   statement, and the Public Supply Audit must be able to replay it (Supply Auditor, lanes
   round 5).

The research and the build run in their own windows (SY-22, C-965; C-980), and their rulings
are recorded there, not in this note.
