# Shear patches to the vendored monero-oxide crates

Upstream: <https://github.com/monero-oxide/monero-oxide>, commit
`77788c368145127f2dde2ac3e2ddce919f3ddd01`
(crypto tree `6ba344ad5412c103dab278845a8b418886fdd3d5`).

The four vendored crates (`helioselene`, `divisors`, `generalized-bulletproofs`,
`fcmps`) are that commit plus the patches in this file, and nothing else. Every
vendored file Shear changed or added is in the table below, with the SHA-256 of
the upstream file and of the patched file. Every file that is not in the table is
byte-identical to upstream.

**Re-apply on every repin.** A new upstream commit does not carry these patches.
After a repin: re-apply each patch below, run the patch check at the end of this
file, and update this file and `ADMIT_PIN.json` in the same signed pin change.

The patches are Shear code under the same MIT licence as the files they change.
No upstream audit covers them.

## Patch PA9-01 (R07): unreferenced G coordinates are constrained to zero

Finding. An FCMP proof commits to its witness in Pedersen vector commitments over
the `g` (bold) generators. The proof only binds the coordinates that a circuit
constraint references. Upstream left the others free: branch padding, divisor and
discrete-log padding, the unused `extra` slot of a divisor, and the tail of the
last commitment. A prover could put any value there.

Patch.

- `fcmps/circuit-abstraction/src/lib.rs`: new public method
  `Circuit::constrain_unreferenced_vector_terms(&mut self, vector_commitments, len) -> usize`.
  For each vector commitment `i` and each index `j < len` it checks whether a
  constraint already present has a non-zero weight for `CG { commitment: i, index: j }`.
  The weight of a constraint for a term is the sum of every weight the constraint
  lists for that term, which is the sum the proof uses. For every term with no such
  constraint it appends the constraint "this term is zero", in order of `i` then `j`.
  It returns how many it appended. It depends only on the constraints present.
- `fcmps/src/circuit.rs`: `Circuit::statement(self, generators: &Generators<C>, rows, commitments)`
  reduces the generators to `rows` itself, runs the pass with
  `vector_commitments = commitments.C().len()` and `len = rows.next_power_of_two()`
  (the amount of `g` (bold) generators `reduce` returns), then builds the statement.
  It returns `FcmpError`. Upstream took already reduced `ProofGenerators`, whose
  length is not public, which is why the signature changed.
- `fcmps/src/lib.rs`: the four calls (both curves, prove and verify) pass
  `&params.curve_N_generators` and `cN_padded_pow_2`.

Effect. The statement has more constraints, so **a proof made without the patch
does not verify with it, and the other way around**. Proof length is unchanged.
This patch does not change `generalized-bulletproofs`: it already reads a witness
value past the end of a short vector as zero, so the prover pads nothing. (Patch
PA P2-1 below does change that crate, in its prover only.)

What it does not do. It cannot constrain terms on the `h` (bold) generators; no
circuit constraint can. See ruling R-3 in `shear-fs1/src/rulings.rs`.

## Patch PA9-02 (R07): proving temporaries are wiped

- `fcmps/src/tape.rs` `VectorCommitmentTape::commit`: the list of `(value, generator)`
  terms of each commitment, which holds witness values and the blind, was built by
  `collect` and then grew by one push, and was dropped as it was. It is now sized once
  (`values.len() + 1`) and wiped after the multiexp.
- `fcmps/src/tape.rs` `CommitmentBlinds` and `fcmps/src/lib.rs` `Fcmp::prove`: the two
  lists of vector-commitment blinds (`pvc_blinds_1`, `pvc_blinds_2`) were plain `Vec`s
  consumed by value. They are now `CommitmentBlinds`: sized once, read by reference,
  wiped when dropped, on return and on every error path.
- `fcmps/src/prover/blinds.rs` `ScalarMulAndDivisor`: gains a `Drop` that wipes it, and
  the `ZeroizeOnDrop` marker. Its `x` and `y` were left in memory before. Every blind
  type is made of this type and of `ScalarDecomposition`, which upstream already wipes
  on drop, so every blind is now wiped when dropped.

No behaviour change: the same proofs are produced and accepted as with PA9-01 alone.

## Patch PA P2-1 (R07): the other witness and blind buffers on the prove path

Finding (PA lane, round 1). PA9-02 wiped three buffers. Other heap buffers that hold
witness values, blinds or masks while a proof is made were still moved, reallocated or
freed as they were. The rule applied to each buffer here: size it once so it never moves,
and wipe it on every exit; or show it holds only public data.

Sized once and wiped. The name in brackets is what the buffer reports under to the tests in
`fcmps/src/shear_r07.rs`, when it is wiped and with a flag that says if it was left clean
and had never moved. The table has 14 rows; the discrete log row holds two buffers, so 15
buffers or groups of buffers are named.

| Buffer | Where | What was wrong upstream | Now |
| --- | --- | --- | --- |
| The values of each vector commitment | `fcmps/src/tape.rs` `append` | Each 128-value word arrived as its own `Vec` and the commitment grew by it: the word and every outgrown copy were freed as they were | `append` takes a slice and copies it into a commitment made with its full capacity (`commitment_len`). It ends in `PedersenVectorCommitment`, which upstream wipes on drop [`tape.append`] |
| A branch handed to the tape | `tape.rs` `append_branch` | Padded by pushes (may move), copied out word by word, freed as it was | Read in place, wiped after the copy [`tape.branch`] |
| The 256 values of a discrete log, and its padding (O, I, C coordinates) | `tape.rs` `append_dlog` | `split_off` made a second buffer; both halves and the padding were freed as they were | Read in place from the one buffer; buffer and padding wiped [`tape.dlog`, `tape.padding`] |
| The 256 values of a divisor | `tape.rs` `append_divisor` | As above | As above [`tape.divisor`] |
| The padded copy of each branch, the flattened leaves | `fcmps/src/prover/mod.rs` `transcript_branches` | A clone grown by pushes, a second clone handed over, the first dropped as it was; leaves grown from empty | One copy, made at its full length, handed to the tape, which wipes it. The tape's report says if the copy had room to spare, which a copy padded by pushes has [`tape.branch`] |
| The outputs proven for and their paths | `prover/mod.rs` `BranchesWithBlinds`, `Branches` | Neither was wiped when dropped | Both have a `Drop` that wipes the outputs and every branch [`prover input` for the leaves and layers and `prover outputs` for the outputs; `branches`] |
| The list of paths; the outputs and the list of their blinds | `prover/mod.rs` `Branches::new`, `Branches::blind` | Elements were moved out and the lists freed with the bytes still in them; results grown by pushes | Results sized once. `new` takes the branches out of the paths in place and wipes the paths, on success and on `None` [`prover paths`]. `blind` copies the outputs and clones the blinds into its result, then wipes the list of blinds [`blind lists`]; the outputs it copied from are wiped when the `Branches` is dropped at its end [`branches`]. Nothing is moved out of a list, so a test can see each wipe |
| `aL`, `aR` | `fcmps/circuit-abstraction/src/lib.rs` | Grew by `push` from empty | New `Circuit::prove_sized(.., muls)` sizes them once; `fcmps` passes the row count [`circuit witness`]. If one still has to grow, the outgrown buffer is wiped (`push_wiping`) [`circuit witness grown`]. `ProverData`'s `Drop` is written out so tests see it |
| The copy of the root's blind | `fcmps/src/lib.rs` `Fcmp::prove`, `tape.rs` `RootBlind` | A plain `Option` on the stack | `RootBlind`, which wipes itself when dropped; its own type, not `Zeroizing`, so a test can see the wipe [`root blind`] |
| Coefficients of the `l` and `r` polynomials (clones of `aO` and of every commitment's values, `aL`, `aR·y`, `sL`, `sR·y`) | `generalized-bulletproofs/src/arithmetic_circuit_proof.rs` `prove` | Shadowed by their evaluations and dropped as they were | Wiped once evaluated [`gbp l`, `gbp r`] |
| Coefficients of `t` | same | Dropped as they were | Wiped after `tau_x` [`gbp t`] |
| The masks of the `t` commitments (`tau_before_ni`, `tau_after_ni`, `tau_x_poly`) | same | Two grew by pushes from empty; all three were consumed and freed as they were | Sized once, copied not moved, wiped [`gbp tau`] |
| `alpha`, `beta`, `rho` | same | Left in the stack frame | Wiped after `mu` [`gbp alpha beta rho`] |
| `aL`, `aR` when their lengths differ | same, `ArithmeticCircuitWitness::new` | Dropped as they were on the `None` exit | Wiped [`gbp witness refused`] |

Already wiped, by upstream or by PA9-02, and never moved: the `AI`, `AO`, `S` term lists
(`arithmetic_circuit_proof.rs`, collected at their exact size, wiped after the multiexp);
`ArithmeticCircuitWitness` (`aL`, `aR`, `aO`, `c`, `v`), `PedersenVectorCommitment`,
`PedersenCommitment`, `Poly`, `ScalarDecomposition` (all wipe on drop); the root blind's
nonce (`Zeroizing`); the `tape.commit` terms, `CommitmentBlinds`, `ScalarMulAndDivisor`
(PA9-02). After `prove` starts its masks there is no early return in
`ArithmeticCircuitStatement::prove`, so each wipe there is reached on every return.

Public data only, so left as they are:

- `fcmps/src/lib.rs` `Fcmp::prove`: `items` (the root branch, the same for every spend of
  that tree); the commitments (written to the proof); the transcript (the proof bytes).
- `fcmps/src/prover/mod.rs`, `tape.rs`, `lib.rs`: every list of `Variable` (positions in
  the circuit, the same for prover and verifier).
- `fcmps/ec-gadgets/src/dlog.rs` `inversions`, `scratch`, the challenged generators: made
  from the public generator tables and the challenges. The gadgets hold witness values only
  in stack variables.
- `arithmetic_circuit_proof.rs`: the powers of `y`, `y_inv`, `z`, `x`; `l_weights`,
  `r_weights`, `o_weights`, `cg_weights`, `V_weights`, `r[jo]` (constraint weights and
  challenges). `r[jlr]` may be moved by its `reserve`, at which point it holds weights only.
- The evaluations of `l` and `r` at `x`, and everything made from them in
  `generalized-bulletproofs/src/inner_product.rs` and the `P_terms`: Bulletproofs without
  the inner-product argument sends these two vectors to the verifier, and upstream treats
  them as public ("Safe since IpStatement isn't a ZK proof").

**Not wiped. This patch does not claim them.**

- Stack frames and registers. Field elements and points passed by value (the witness pair of
  each multiplication, evaluated linear combinations, the unblinded hash in `Fcmp::input`),
  and structs moved between frames. Rust gives no hold on these.
- `ec-divisors`. While a blind is made (`*Blind::new`, before the prove) the divisor
  calculation (`ScalarDecomposition::new`, `scalar_mul_divisor`, `new_divisor`,
  `divisor.rs`, `barycentric.rs`, `poly.rs`) uses many lists derived from the blind.
  Upstream wipes the point list and the finished divisor, not the lists in between. Wiping
  them means changes across the three files that hold the arithmetic, which a repin could
  not carry, so the crate is left byte-identical. The smallest way to cover it, and every
  other freed buffer at once, is an allocator that zeroes on free in the binary that
  proves. That is a decision for the owner and is not made here.
- The `multiexp` crate (0.5.2, not vendored). Its constant-time path wipes its own tables
  and bit groupings. Its variable-time path wipes nothing; it is only given the public
  values above.
- A panic. The types with a `Drop` are wiped during unwinding. The lists wiped by a call
  (`tape.rs` word buffers, the lists in `ArithmeticCircuitStatement::prove`) are not, if an
  `assert` or `expect` fires before the call.
- `PedersenVectorCommitment::commit` (`generalized-bulletproofs/src/lib.rs`): its term list
  grows from one. On the prove path it is reached only under `cfg(debug_assertions)`
  (`arithmetic_circuit_proof.rs`, the witness check), which no release profile turns on.
- What the caller keeps. `shear-fs1` holds its own copy of the outputs it proves for
  (`membership.rs`, `outputs`) and the tree. Not part of the vendored crates.

No behaviour change: no transcript, statement or proof byte differs. The public API gains
`Circuit::prove_sized` in the circuit abstraction and nothing else.

Re-apply on a repin: carry the hunks marked `Shear patch (R07, PA P2-1)` in the files of
the table below, add the `tests` feature to `fcmps/circuit-abstraction/Cargo.toml` and the
dev-dependency that turns it on to `fcmps/Cargo.toml`, then run the patch check.

Which test holds which row. Every name in brackets in the table is counted, and its flag
checked, by one of seven tests in `fcmps/src/shear_r07.rs` (module `fcmp`):

- `proving_temporaries_are_wiped_on_return_and_on_error` covers `Branches::new`,
  `Branches::blind` and a prove that returns and one that fails: `tape.append`,
  `tape.branch`, `tape.dlog`, `tape.padding`, `tape.divisor`, `prover paths`, `blind lists`,
  `branches`, `prover input`, `prover outputs`, `root blind`, `circuit witness`, `gbp l`,
  `gbp r`, `gbp t`, `gbp tau`, `gbp alpha beta rho`, and the three names of PA9-02
  (`tape.commit`, `commitment blinds`, `blind point`).
- `refused_paths_are_wiped`: `branches`, `prover paths` on the `None` exit of
  `Branches::new`, the only exit on which the paths still hold leaves and layers when they
  are wiped.
- `the_results_for_three_inputs_are_sized_once_and_the_lists_wiped`: `prover paths`,
  `blind lists`, `branches` with three inputs, where a result grown from empty has room to
  spare (with two it may not).
- `short_branches_are_padded_in_one_sized_copy_and_wiped`: `tape.branch` for branches that
  need padding (the paths of the first test are full).
- `unused_branches_are_wiped_when_dropped`: `prover paths`, `branches`.
- `an_outgrown_witness_list_is_wiped`: `circuit witness grown`.
- `a_refused_witness_is_wiped`: `gbp witness refused`.

Every wipe call this patch adds in `fcmps` (with the circuit abstraction) and in
`generalized-bulletproofs` was removed alone on a scratch commit, never merged, with its
report left in place, and the seven tests were run (`cargo test --release -p
full-chain-membership-proofs wiped`). Each one fails a test that names its buffer: a wipe
dropped while its report stays fails with "<name>: not clean", or with the report's flag
`false` in the list the test compares; a report that is dropped fails with "<name>: 0 of n
wiped". No wipe call survives. Where buffers report under a shared name, the name is their
row in the table above (`gbp tau` for the three masks, `prover input` for the leaves and
both layer lists). The table lists each call (line numbers at this tree), the mutant and
its run on the pool test host. The four marked "round 2" are the single-line mutants of PA
round 2; their lines have not changed since. The sizing rows are not wipes: S0 holds the
padded branch copy, S1 and S2 show that the results of `Branches::new` and
`Branches::blind` are sized once (S2 is caught only by the three-input case).

| # | Wipe call | Mutant | Run | Fails | Named in the failure |
| --- | --- | --- | --- | --- | --- |
| 1 | `generalized-bulletproofs/src/arithmetic_circuit_proof.rs:76` `aL.zeroize()` (refused) | `bc3953f7` | `r07r-o1` | `a_refused_witness_is_wiped` | `("gbp witness refused", false)` |
| 2 | `arithmetic_circuit_proof.rs:77` `aR.zeroize()` (refused) | `8f0c650f` | `r07r-o2` | `a_refused_witness_is_wiped` | `("gbp witness refused", false)` |
| 3 | `arithmetic_circuit_proof.rs:583` `l_poly.zeroize()` | `c10be1ca` | `r07r-o3` | `proving_temporaries_...` | `gbp l: not clean` |
| 4 | `arithmetic_circuit_proof.rs:584` `r_poly.zeroize()` | `4b6a27f2` | `r07r-o4` | `proving_temporaries_...` | `gbp r: not clean` |
| 5 | `arithmetic_circuit_proof.rs:620` `tau_before_ni.zeroize()` | `a3c75627` | `r07r-o5` | `proving_temporaries_...` | `gbp tau: not clean` |
| 6 | `arithmetic_circuit_proof.rs:621` `tau_after_ni.zeroize()` | `c3e5b898` | `r07r-o6` | `proving_temporaries_...` | `gbp tau: not clean` |
| 7 | `arithmetic_circuit_proof.rs:622` `tau_x_poly.zeroize()` | `b02b5a93` | `r07r-o7` | `proving_temporaries_...` | `gbp tau: not clean` |
| 8 | `arithmetic_circuit_proof.rs:640` `t.zeroize()` | `33dc468f` | `r07r-o8` | `proving_temporaries_...` | `gbp t: not clean` |
| 9 | `arithmetic_circuit_proof.rs:658` `alpha.zeroize()` | `5adc0ae9` | `r07r-o9` | `proving_temporaries_...` | `gbp alpha beta rho: not clean` |
| 10 | `arithmetic_circuit_proof.rs:659` `beta.zeroize()` | `81dd243f` | `r07r-o10` | `proving_temporaries_...` | `gbp alpha beta rho: not clean` |
| 11 | `arithmetic_circuit_proof.rs:660` `rho.zeroize()` | `48698c9e` | `r07r-o11` | `proving_temporaries_...` | `gbp alpha beta rho: not clean` |
| 12 | `fcmps/circuit-abstraction/src/lib.rs:96` `self.zeroize()` (`ProverData` drop) | `11670fc6` | `r07r-o12` | `proving_temporaries_...` | `circuit witness: not clean` |
| 13 | `circuit-abstraction/src/lib.rs:114` `list.zeroize()` (`push_wiping`) | `18e38206` (round 2) | `r07r-f5m6` | `an_outgrown_witness_list_is_wiped` | `("circuit witness grown", false)` twice |
| 14 | `circuit-abstraction/src/lib.rs:240` `push_wiping` of `aL` made a plain `push` | `5c40efbb` | `r07r-o13` | `an_outgrown_witness_list_is_wiped` | one `("circuit witness grown", true)` of two |
| 15 | `circuit-abstraction/src/lib.rs:241` `push_wiping` of `aR` made a plain `push` | `6dc5b3e9` | `r07r-o14` | `an_outgrown_witness_list_is_wiped` | one `("circuit witness grown", true)` of two |
| 16 | `fcmps/src/tape.rs:57` `self.blinds.zeroize()` (`CommitmentBlinds`) | `506dd768` | `r07r-o15` | `proving_temporaries_...` | `commitment blinds: not clean` |
| 17 | `tape.rs:74` `self.0.zeroize()` (`RootBlind`) | `f999a460` (round 2) | `r07r-f5m5` | `proving_temporaries_...` | `root blind: not clean` |
| 18 | `tape.rs:172` `branch.zeroize()` | `8a3db244` | `r07r-o16` | `proving_temporaries_...`, `short_branches_...` | `tape.branch: not clean` |
| 19 | `tape.rs:209` `padding.zeroize()` | `6277803b` (round 2) | `r07r-f5m1` | `proving_temporaries_...` | `tape.padding: not clean` |
| 20 | `tape.rs:226` `witness.zeroize()` (discrete log) | `41d39ef6` | `r07r-o17` | `proving_temporaries_...` | `tape.dlog: not clean` |
| 21 | `tape.rs:295` `witness.zeroize()` (divisor) | `037b72a7` | `r07r-o18` | `proving_temporaries_...` | `tape.divisor: not clean` |
| 22 | `tape.rs:362` `commitment.zeroize()` (`commit` terms) | `a7a41166` | `r07r-o19` | `proving_temporaries_...` | `tape.commit: not clean` |
| 23 | `fcmps/src/prover/blinds.rs:30` `self.zeroize()` (`ScalarMulAndDivisor`) | `241d7f1d` | `r07r-o20` | `proving_temporaries_...` | `blind point: not clean` |
| 24 | `fcmps/src/prover/mod.rs:129` `path.output.zeroize()` (`Branches::new`) | `773ff223` | `r07r-o21` | four tests, `refused_paths_are_wiped` among them | `prover paths: not clean`, `("prover paths", false)` |
| 25 | `prover/mod.rs:130` `path.leaves.zeroize()` | `3e9b984a` | `r07r-o22` | `refused_paths_are_wiped` | `("prover paths", false)` |
| 26 | `prover/mod.rs:131` `wipe_layers(&mut path.curve_1_layers)` | `eb8c76bb` | `r07r-o23` | `refused_paths_are_wiped` | `("prover paths", false)` |
| 27 | `prover/mod.rs:132` `wipe_layers(&mut path.curve_2_layers)` | `62d1393c` | `r07r-o24` | `refused_paths_are_wiped` | `("prover paths", false)` |
| 28 | `prover/mod.rs:292` `output_blinds.zeroize()` (`Branches::blind`) | `2111a345` (round 2) | `r07r-f5m3` | `proving_temporaries_...` | `blind lists: not clean` |
| 29 | `prover/mod.rs:305` `layer.zeroize()` (`wipe_layers`, used by the six calls) | `141055b4` | `r07r-o25` | three tests | `prover input: not clean`, `("branches", false)`, `("prover paths", false)` |
| 30 | `prover/mod.rs:323` `output.zeroize()` (`Branches` drop) | `40ceba03` | `r07r-o26` | four tests | `branches: not clean`, `("branches", false)` |
| 31 | `prover/mod.rs:325` `leaves.zeroize()` (`Branches` drop) | `1d69126f` | `r07r-o27` | `refused_paths_...`, `unused_branches_...` | `("branches", false)` |
| 32 | `prover/mod.rs:327` `wipe_layers(&mut branches.curve_1_layers)` | `6c97f6ca` | `r07r-o28` | `refused_paths_...`, `unused_branches_...` | `("branches", false)` |
| 33 | `prover/mod.rs:328` `wipe_layers(&mut branches.curve_2_layers)` | `c20322a9` | `r07r-o29` | `refused_paths_...`, `unused_branches_...` | `("branches", false)` |
| 34 | `prover/mod.rs:358` `input.output.zeroize()` (`BranchesWithBlinds` drop) | `9f82f4ac` | `r07r-o30` | `proving_temporaries_...` | `prover outputs: not clean` |
| 35 | `prover/mod.rs:364` `leaves.zeroize()` (`BranchesWithBlinds` drop) | `43a66c5c` | `r07r-o31` | `proving_temporaries_...` | `prover input: not clean` |
| 36 | `prover/mod.rs:370` `wipe_layers(&mut input.branches.curve_1_layers)` | `e1412635` | `r07r-o32` | `proving_temporaries_...` | `prover input: not clean` |
| 37 | `prover/mod.rs:371` `wipe_layers(&mut input.branches.curve_2_layers)` | `a3f4d7ed` | `r07r-o33` | `proving_temporaries_...` | `prover input: not clean` |
| S0 | sizing: the padded branch copy in `transcript_branches` made with `Vec::with_capacity(branch.len())` | `88105b25` (round 2) | `r07r-f5m8` | `short_branches_...` | one `("tape.branch", false)` of seven |
| S1 | sizing: `prover/mod.rs:179` `Vec::with_capacity(amount)` made `with_capacity(0)` | `43644aec` | `r07r-o34` | three tests, the three-input case among them | `prover paths: not clean`, `("prover paths", false)` |
| S2 | sizing: `prover/mod.rs:272` `Vec::with_capacity(self.per_input.len())` made `with_capacity(0)` | `043fe89c` | `r07r-o35` | `the_results_for_three_inputs_...` only | `("blind lists", false)` |

What the tests do not hold: the types upstream wipes (listed below the table of buffers),
and everything under "Not wiped".

## Test-only code in patched files

`fcmps/src/circuit.rs` holds `shear_r07_probe`, compiled only under `cfg(test)`: a
switch that builds a statement without the pass (the statement before the patch), a
switch that fails the next statement, a log of the statements built, and a log of
wipes. `tape.rs`, `blinds.rs` and `prover/mod.rs` report their wipes to it under
`cfg(test)`. None of it is in a normal build. `fcmps/src/shear_r07.rs` is the test module.

`fcmps/circuit-abstraction/src/lib.rs` and
`generalized-bulletproofs/src/arithmetic_circuit_proof.rs` report their wipes under the
`tests` feature of their crate (and `cfg(test)` in the second). The `tests` feature of
`generalized-bulletproofs` is turned on by dev-dependencies (of `fcmps` and `shear-fs1`)
and by `shear-fs1`'s `insecure-test-generators` feature, which only test jobs use; that of
the circuit abstraction only by the dev-dependency of `fcmps`. No normal build has either.

`generalized-bulletproofs/src/tests/mod.rs` holds the log of wipes, `tests::shear_r07_probe`
(PA P2-1). Upstream builds that module only under `cfg(test)` or the `tests` feature (see
above for what turns it on), so it is in no normal build either. The log lives in the
lowest crate so that every crate on the prove path can report to it; `fcmps` forwards its
reports there. It holds a name and a flag per wipe, never a value. Re-apply on a repin: append
the module to that file as it is.

## Files changed or added

| File | Change | Upstream SHA-256 | Patched SHA-256 |
| --- | --- | --- | --- |
| `fcmps/Cargo.toml` | PA P2-1. Tests only: a dev-dependency turns on the `tests` feature of the circuit abstraction. | `79ab66213d608e3b8faad00e602da575a84d272df3343e4030b574546a882fe6` | `65e8df0f3c30c4c89611db87f105475ad7b293bc64e8e3ffbd490ab921917c21` |
| `fcmps/circuit-abstraction/Cargo.toml` | PA P2-1. Tests only: adds the `tests` feature. | `4066714eb7513c70698c94415260a2b274ddafa18005a76a5480bcc5d65d0e11` | `e45bf64bc3054355630eb7b311654685b3876e6b87095e4051edc5ab47229c6d` |
| `fcmps/circuit-abstraction/src/lib.rs` | PA9-01. Adds `Circuit::constrain_unreferenced_vector_terms`. PA P2-1: adds `Circuit::prove_sized`; `aL` and `aR` never leave an unwiped copy. | `8933e8b6353128c6b18c8334f62ca8a851af90473e9047eb87846b637914e623` | `d30e4d1cf7b9c3890fb7d5985d358ae1a81ae7b1a468b8bf2e5774e5bdd70b81` |
| `fcmps/src/circuit.rs` | PA9-01. `Circuit::statement` takes the full generators and the row count, reduces them, and runs the pass before it builds the statement. PA P2-1: `Circuit::prove` takes the row count. Holds the test-only probe `shear_r07_probe`. | `f92c8112969e079919863fccc54004e7dce66f68064312e72e30d0ab00f69bfd` | `e5956d8b4b3fc35eac54778890f395a8bce765c4332ffdd10307554e8bcf9d58` |
| `fcmps/src/lib.rs` | PA9-01: the four `Circuit::statement` calls pass the generators and the row count. PA9-02: the two lists of commitment blinds are `CommitmentBlinds`. PA P2-1: the circuits are made with their row count; the copy of the root's blind is a `RootBlind`. Declares the test module `shear_r07`. | `9be2e6ddc5a7ee6549ef089ab0587e024b51842694177151736da1ea3f637395` | `2685262d03684c10aee62fd8ef0296f49af75143278f712a1121361868a625c9` |
| `fcmps/src/prover/blinds.rs` | PA9-02. `ScalarMulAndDivisor` wipes itself when dropped. | `7050e8be585cf128347cfba5fa2036bcb0d524dc47d415df8223f8e16bb27d79` | `ba714462c3e50019ddc988a405deff78cfdb29bd47e6157e5067edad29d713f5` |
| `fcmps/src/prover/mod.rs` | PA P2-1. `Branches` and `BranchesWithBlinds` wipe the outputs and paths when dropped; `Branches::new` and `Branches::blind` size their results once; `new` wipes the paths it was given, `blind` the list of blinds; one sized copy per branch. | `9342125a4639ef3f888c2b74d0b1736ff0c0a887dff3673aa20e03f66a858f65` | `d75d5a0cd0a6db992c4fd2e1be1e1657eedcf89d79cc9ae759aaf7697bbae4f8` |
| `fcmps/src/shear_r07.rs` | New file, tests only (`cfg(test)`): the tests for the patches. | not in upstream | `5663a9844e4dfb51300768982608621a64aa3d1e988796f7659780fd2ea384d7` |
| `fcmps/src/tape.rs` | PA9-02. `commit` sizes its term list once and wipes it. Adds `CommitmentBlinds`. PA P2-1: `append` copies from a slice into a commitment sized once; branch, discrete log and divisor words are read in place and wiped, with the padding of a discrete log. Adds `RootBlind`. | `696abee8faa4d38beb4d8bc51bd156020787bfc91053519a877e6afe144f2b3f` | `23104823e348ffb293860203d95af5a49ee313e65dd3adee630a4de5ffbcfedf` |
| `generalized-bulletproofs/src/arithmetic_circuit_proof.rs` | PA P2-1. Prover only: the `l`, `r`, `t` coefficients, the `t` masks and `alpha`, `beta`, `rho` are wiped; `ArithmeticCircuitWitness::new` wipes on its `None` exit. | `bea49fbbb2c7a5584b5cf57bafa5b9c9cc1c3884c71df89292b36726c520c4df` | `7ec00bbf61dbb1a8037d301eccca2e807f01aefec448a1931be338436ad1fc13` |
| `generalized-bulletproofs/src/tests/mod.rs` | PA P2-1. Tests only: the log of wipes, `shear_r07_probe`. | `db3e39a143d89edcd919d7d9179d1dc6a49e512a76ce3da040157e12e0c966ba` | `38c4fc8f7cfdbdee6c4552e91246b2ccaadd33e232e65b170c0fcc6600d39f77` |

Upstream SHA-256 values are the ones `ADMIT_PIN.json` recorded for the unpatched
tree. 11 files are listed; the other 50 files of the four crates are unchanged.

The pin change (signed 14 Nov 2026, with R07): `ADMIT_PIN.json` now holds the patched
values of these 11 files, 61 files in all with `fcmps/src/shear_r07.rs`, and the two
crates that differ, after PA P2-1 and its rounds 2 (P3-1) and 3 (R3-1, R3-2):

| Crate | git tree | dirSha256 |
| --- | --- | --- |
| `fcmps` | `324162e34799ac30fff3a006282abecb867c4d4d` | `439a53405625ccc2a0b1d951a32da8227d31597a1b0f96d7cc7d12bc43e2e67c` |
| `generalized-bulletproofs` | `f3ea5030aa97c54ad9609b2af916c7d8b227ae93` | `0a5fb3912aac331d42bccc0df38add5fb2b311c29f3b18b0b222fc98954c1a91` |

`helioselene` and `divisors` keep the pinned values.

## Not patched

`helioselene`, `divisors` and `fcmps/ec-gadgets` are byte-identical to upstream. In
`generalized-bulletproofs` only `src/arithmetic_circuit_proof.rs` (the prover's wipes,
PA P2-1; nothing on the verify side) and `src/tests/mod.rs` (the test log) differ.

PA9-03 (review note on `generalized-bulletproofs/src/inner_product.rs`, "`<` where the
lengths must be equal") is **not** applied. Neither comparison is an equality that
was written loosely. In `prove`, `g_bold.len() < witness.a.len().next_power_of_two()`
lets a witness be shorter than the generators, and the fold handles a short second
half. In `verify`, `verifier.g_bold.len() < self.generators.len()` grows the batch
verifier, which may already be longer because it holds a larger proof; `!=` there
would truncate it. Changing either would reject or corrupt honest uses.

## Patch check

Run from the repository root, in release, before and after applying the patches.
`--release` matters: the vendored benchmarks are tests and are slow in debug.

```
cargo test --release --manifest-path crypto/native/vendor/monero-oxide-77788c3/Cargo.toml -p full-chain-membership-proofs
cargo test --release --manifest-path crypto/native/vendor/monero-oxide-77788c3/Cargo.toml -p generalized-bulletproofs --features tests
cargo test --release --manifest-path crypto/native/vendor/monero-oxide-77788c3/Cargo.toml -p shear-fs1
```

`full-chain-membership-proofs` runs as shipped: its dev-dependencies turn on what it needs.

`generalized-bulletproofs` does not run as shipped. Its integration test
`tests/arithmetic_circuit_proof.rs` imports `generalized_bulletproofs::tests`, a module
the crate builds only under `cfg(test)` or the `tests` feature, and an integration test
links the crate built without `cfg(test)`. Without `--features tests` the run stops at
"unresolved import `generalized_bulletproofs::tests`". The flag is the whole step; no
vendored file is changed for it.

`generalized-bulletproofs-circuit-abstraction` and `generalized-bulletproofs-ec-gadgets`
have no tests of their own. The first is exercised through `full-chain-membership-proofs`.
The workspace `Cargo.toml` in this directory is Shear's; it lists the crates as members.

Pass counts recorded on 12 Nov 2026 (13 Nov 2026 for PA P2-1), on the pool test host,
release profile:

| Crate | Before the patches | After the patches |
| --- | --- | --- |
| `full-chain-membership-proofs`, upstream tests (`fcmps/src/tests.rs`) | 6 passed, 0 failed | 6 passed, 0 failed |
| `full-chain-membership-proofs`, Shear tests (`fcmps/src/shear_r07.rs`) | 6 written at that point: 2 passed (controls), 4 failed (no patch yet) | 21 passed, 0 failed |
| `full-chain-membership-proofs`, whole crate | 8 passed, 4 failed | 27 passed, 0 failed |
| `generalized-bulletproofs` with `--features tests` | 5 passed, 0 failed (2 unit, 3 integration) | 5 passed, 0 failed (2 unit, 3 integration), also with the PA P2-1 wipes in its prover |
| `generalized-bulletproofs-circuit-abstraction`, `generalized-bulletproofs-ec-gadgets` | no tests | no tests |
| `shear-fs1` (Shear code beside the vendored crates) | not run on the unpatched tree | 74 passed, 0 failed (73 unit, 1 integration). Two of the unit tests are the stored spend (`vectors/spend_r07.txt`): it is verified, and a fresh one is printed in the same rows |

The six upstream tests are `test_single_input`, `test_multiple_inputs`, `test_malleated_proofs`, `prove_benchmark`, `verify_benchmark` and `proof_sizes`.

"Before" for `full-chain-membership-proofs` is the tree with the test module added and with `Circuit::statement` already taking the generators and the row count, but without the pass and without the wipes. "After" is the tree with every patch in this file.

On a repin, "before" is the new upstream tree untouched: its own tests must pass.
"After" is with the patches re-applied and `fcmps/src/shear_r07.rs` added: every test
passes, and the upstream tests give the same counts as before.
