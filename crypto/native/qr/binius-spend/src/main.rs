//! The 2-in 2-out spend statement of docs/qr/QR-DESIGN.md section 5 as a Binius64 circuit, with
//! SHA-384 for every hash. Same relation as `statementHolds` in crypto/qr/tx.js; the inputs are
//! the JSON form of crypto/qr/spend_export.js. The transaction digest is the signed message of
//! the zero-knowledge signature of knowledge, so the proof is bound to the transaction.
//!
//! The same binary carries the Reserve lock shape (ruling Q11, L1; crypto/qr/lock.js): 2 inputs,
//! 16 lock slots of exactly one lock unit or 0, and one change note. An inputs file with
//! `"shape": "lock"` (crypto/qr/spend_export.js, lockCircuitInputs) selects it; the verifier
//! builds that file from the transaction, so the transaction's kind picks the circuit.
//!
//! An inputs file with `"shape": "batch"` (batchCircuitInputs) is a wallet's batch: one spend
//! statement per entry of `spends` (2 to 8), all under one proof bound to the batch digest
//! (crypto/qr/batch.js).
//!
//! An inputs file with `"shape": "claim"` (claimCircuitInputs) is a DINS claim: 26 share slots
//! under an anchor of the claim tree, one nullifier each, one note minted (crypto/qr/dins.js).
//!
//! An inputs file with `"shape": "reserve-withdraw"`, `"reserve-claim"` or `"reserve-vote"`
//! (reserveCircuitInputs) is a private Reserve transaction: one lock leaf in, one note in, one
//! note out, for a claim or a vote the lock's new leaf, and for a vote its ballot tag
//! (crypto/qr/reserve_tx.js).
//!
//! usage: shear-qr-binius-spend prove  <inputs.json> <proof out> <log_inv_rate> sha384
//!        shear-qr-binius-spend verify <inputs.json> <proof>     <log_inv_rate> sha384
//!        shear-qr-binius-spend verify-block <list.json> - <log_inv_rate> sha384
//! `verify` reads only the public half of the inputs file.
//!
//! The proof's own hashes are SHA-384 too (owner ruling C-888; QR-DESIGN section 6): the
//! Merkle trees the proof opens (`Sha384HashSuite`) and the transcript its challenges are
//! drawn from (`HasherChallenger` over SHA-384). The Binius64 pin ships SHA-256 for both. A proof is checked
//! with SHA-384 and nothing else: `verify` and `verify-block` take no other name. `prove` also
//! takes `sha256`, `sha384-tree-sha256-transcript` and `sha256-tree-sha384-transcript`: what
//! such a prover makes is what the tests offer a checker, which refuses it, and what the cost
//! of the move is measured against.
//! `verify-block` checks every proof of a block in one process: the list file is
//! `{"items": [{"inputs": <public inputs file>, "proof": <proof file>}, ...]}`. Each circuit
//! shape and its verifier are built once and serve every proof of that shape, on
//! QUILL_BLOCK_THREADS worker threads (default 1). A refused block names its first bad item.
use std::{
	array, fs,
	sync::{
		Mutex,
		atomic::{AtomicUsize, Ordering},
	},
	time::Instant,
};

use anyhow::{Context, Result, bail};
use binius_circuits::sha512::{State, compress};
use binius_core::word::Word;
use binius_core::constraint_system::{ConstraintSystem, ValueVec};
use binius_frontend::{CircuitBuilder, Wire, WitnessFiller};
use binius_hash::{CompressionFunction, HashSuite, sha256::Sha256HashSuite};
use binius_hash_prover::{ParallelCompressionAdaptor, ParallelDigestAdapter, ParallelHashSuite};
use binius_prover::{OptimalPackedB128, zk_config::ZKProver};
use binius_transcript::{ProverTranscript, VerifierTranscript, fiat_shamir::HasherChallenger};
use binius_utils::{DeserializeBytes, SerializeBytes};
use binius_verifier::zk_config::ZKVerifier;
use digest::{Digest as HashFn, FixedOutputReset, Output, block_api::BlockSizeUser};
use serde_json::Value;
use sha2::{Sha256, Sha384};

/// The verifier and the prover of a constraint system, set up for zero knowledge.
///
/// This and `setup_zk_verifier` are from Binius64, crates/examples/src/lib.rs at the pin
/// (Copyright 2025 Irreducible Inc., Copyright 2026 The Binius Developers; MIT OR Apache-2.0),
/// taken without their tracing spans. They are copied here so that the examples crate is not
/// a dependency of this binary: it holds the example programs, and with them two GPL-3.0
/// crates, an elliptic curve, a web client and its TLS stack, none of which a proof needs.
fn setup_zk<H>(cs: ConstraintSystem, log_inv_rate: usize) -> Result<(ZKVerifier<H>, ZKProver<OptimalPackedB128, H>)>
where
	H: ParallelHashSuite + Clone,
	Output<H::LeafHash>: SerializeBytes + DeserializeBytes,
{
	let verifier = ZKVerifier::<H>::setup(cs, log_inv_rate)?;
	let prover = ZKProver::setup(&verifier)?;
	Ok((verifier, prover))
}

/// The verifier alone (see `setup_zk`).
fn setup_zk_verifier<H>(cs: ConstraintSystem, log_inv_rate: usize) -> Result<ZKVerifier<H>>
where
	H: ParallelHashSuite + Clone,
	Output<H::LeafHash>: SerializeBytes + DeserializeBytes,
{
	Ok(ZKVerifier::<H>::setup(cs, log_inv_rate)?)
}

/// The domain byte of a node of the proof's own Merkle trees (`proofNode` in crypto/qr/suite.js).
const PROOF_NODE_DOMAIN: u8 = 0x29;

/// A node of the proof's Merkle trees: SHA-384(0x29 || left || right), 97 bytes, one SHA-512
/// compression. A leaf is SHA-384 of the leaf's values, a whole number of 16-byte field
/// elements, so a leaf and a node never share a preimage.
#[derive(Debug, Clone, Default)]
struct Sha384Compression;

impl CompressionFunction<Output<Sha384>, 2> for Sha384Compression {
	fn compress(&self, input: [Output<Sha384>; 2]) -> Output<Sha384> {
		let mut h = <Sha384 as HashFn>::new();
		HashFn::update(&mut h, [PROOF_NODE_DOMAIN]);
		HashFn::update(&mut h, &input[0]);
		HashFn::update(&mut h, &input[1]);
		h.finalize()
	}
}

/// SHA-384 leaves and SHA-384 nodes for the trees a proof opens.
#[derive(Debug, Clone, Default)]
struct Sha384HashSuite;

impl HashSuite for Sha384HashSuite {
	type LeafHash = Sha384;
	type Compression = Sha384Compression;
}

impl ParallelHashSuite for Sha384HashSuite {
	type ParLeafHash = ParallelDigestAdapter<Sha384>;
	type ParCompression = ParallelCompressionAdaptor<Sha384Compression>;
}

/// Prove with zero-knowledge on, bound to `message`, with the transcript over the hash `D`.
fn prove_with<H, D>(prover: &ZKProver<OptimalPackedB128, H>, witness: &ValueVec, message: &[u8]) -> Result<Vec<u8>>
where
	H: ParallelHashSuite,
	Output<H::LeafHash>: SerializeBytes + DeserializeBytes,
	D: HashFn + BlockSizeUser + FixedOutputReset + Default,
{
	let mut transcript = ProverTranscript::new(HasherChallenger::<D>::default());
	prover.prove_sig(witness, message, rand::rng(), &mut transcript)?;
	Ok(transcript.finalize())
}

/// Check a proof against the public values and `message`, with the transcript over the hash `D`.
fn check_with<H, D>(verifier: &ZKVerifier<H>, public: &ValueVec, proof: Vec<u8>, message: &[u8]) -> Result<()>
where
	H: ParallelHashSuite,
	Output<H::LeafHash>: SerializeBytes + DeserializeBytes,
	D: HashFn + BlockSizeUser + FixedOutputReset + Default,
{
	let mut transcript = VerifierTranscript::new(HasherChallenger::<D>::default(), proof);
	verifier.verify_sig(public.inout(), message, &mut transcript)?;
	transcript.finalize()?;
	Ok(())
}

/// The owner ruled a 128-bit query target (Q10). The Binius64 pin ships 96; the build takes the
/// patched tree (Cargo.toml), and against any other level this does not compile.
const _: () = assert!(binius_verifier::SECURITY_BITS == 128);

const DEPTH: usize = 40;
/// Lock slots in a Reserve lock transaction.
const LOCK_SLOTS: usize = 16;
/// How many spends one wallet may put under one proof.
/// The SHE asset tag, SHA-384(0x13 || 3 || "SHE") (assetTag in crypto/qr/params.js), as six
/// big-endian words. Every note a transaction touches carries it until tokens exist.
const SHE_ASSET: [u64; 6] = [
	0xfa4995aa89c75974, 0x65d2743d56e56df7, 0x212edad009414078, 0xabd8b6d25e18c417,
	0x2d73277bb3378959, 0xb2cf3381e40ed644,
];
/// Share slots in a DINS claim.
const CLAIM_SLOTS: usize = 26;
const BATCH_MIN: usize = 2;
const BATCH_MAX: usize = 8;
const IV384: [u64; 8] = [
	0xcbbb9d5dc1059ed8, 0x629a292a367cd507, 0x9159015a3070dd17, 0x152fecd8f70e5939,
	0x67332667ffc00b31, 0x8eb44a8768581511, 0xdb0c2e0d64f98fa7, 0x47b5481dbefa4fa4,
];

/// A 48-byte digest as six big-endian words.
type Digest = [Wire; 6];

/// SHA-384(tag || data), where data is whole big-endian words.
fn hash(b: &CircuitBuilder, tag: u8, data: &[Wire]) -> Digest {
	let total_bytes = 1 + 8 * data.len();
	let blocks = (total_bytes + 17).div_ceil(128);
	let mut m = Vec::with_capacity(blocks * 16);
	let mut carry = b.add_constant_64((tag as u64) << 56);
	for &word in data {
		m.push(b.bxor(carry, b.shr(word, 8)));
		carry = b.shl(word, 56);
	}
	m.push(b.bxor(carry, b.add_constant_64(0x80 << 48)));
	let zero = b.add_constant_64(0);
	while m.len() < blocks * 16 - 1 {
		m.push(zero);
	}
	m.push(b.add_constant_64(8 * total_bytes as u64));
	let mut state = State::new(array::from_fn(|i| b.add_constant_64(IV384[i])));
	for block in m.chunks(16) {
		state = compress(b, state, block.try_into().expect("16 words"));
	}
	array::from_fn(|i| state.0[i])
}

/// The eight bytes of a word in the other order (the note value is little-endian in the note).
fn byte_swap(b: &CircuitBuilder, v: Wire) -> Wire {
	let mut parts = Vec::with_capacity(8);
	for i in 0..8u32 {
		let byte = b.band(v, b.add_constant_64(0xff << (8 * i)));
		let (from, to) = (8 * i, 56 - 8 * i);
		parts.push(if to >= from { b.shl(byte, to - from) } else { b.shr(byte, from - to) });
	}
	b.bxor_multi(&parts)
}

/// A commitment under a domain byte. A note (0x05) commits to (value, asset, addr, rho, r); a
/// Reserve lock (0x0f) has no asset tag and commits to (value, addr, rho, r).
fn commit(b: &CircuitBuilder, tag: u8, value: Wire, asset: Option<&Digest>, addr: &Digest, rho: &Digest, r: &[Wire; 4]) -> Digest {
	let mut data = vec![byte_swap(b, value)];
	if let Some(asset) = asset {
		data.extend_from_slice(asset);
	}
	data.extend_from_slice(addr);
	data.extend_from_slice(rho);
	data.extend_from_slice(r);
	hash(b, tag, &data)
}

/// A note commitment whose hidden asset tag is proven to be SHE.
fn note_commit(b: &CircuitBuilder, name: String, value: Wire, asset: &Digest, addr: &Digest, rho: &Digest, r: &[Wire; 4]) -> Digest {
	let she: Digest = array::from_fn(|k| b.add_constant_64(SHE_ASSET[k]));
	b.assert_eq_v(name, *asset, she);
	commit(b, 0x05, value, Some(asset), addr, rho, r)
}

fn two(b: &CircuitBuilder, tag: u8, x: &Digest, y: &Digest) -> Digest {
	hash(b, tag, &[x.as_slice(), y.as_slice()].concat())
}

struct InputWires {
	sk: Digest,
	d: Digest,
	value: Wire,
	asset: Digest,
	rho: Digest,
	r: [Wire; 4],
	index_bits: [Wire; DEPTH],
	siblings: [Digest; DEPTH],
	dummy: Wire,
}

struct OutputWires {
	addr: Digest,
	value: Wire,
	asset: Digest,
	r: [Wire; 4],
}

/// The input side, the same for a spend and a Reserve lock transaction.
struct Ins {
	anchor: Digest,
	nfs: [Digest; 2],
	inputs: [InputWires; 2],
}

struct Spend {
	ins: Ins,
	cms: [Digest; 2],
	rhos: [Digest; 2],
	fee: Wire,
	outputs: [OutputWires; 2],
}

struct SlotWires {
	addr: Digest,
	value: Wire,
	real: Wire,
	r: [Wire; 4],
}

struct Lock {
	ins: Ins,
	lock_cms: [Digest; LOCK_SLOTS],
	change_cm: Digest,
	lock_rhos: [Digest; LOCK_SLOTS],
	change_rho: Digest,
	fee: Wire,
	locked: Wire,
	unit: Wire,
	slots: [SlotWires; LOCK_SLOTS],
	change: OutputWires,
}

/// The lock a Reserve transaction acts on: the opening of its leaf of the lock tree.
struct LockIn {
	sk: Digest,
	d: Digest,
	value: Wire,
	rho: Digest,
	r: [Wire; 4],
	id: Digest,
	unlock: Wire,
	next: Wire,
	index_bits: [Wire; DEPTH],
	siblings: [Digest; DEPTH],
	/// A withdrawal's or a vote's `num - unlock`: shows the lock's unlock epoch is not after the
	/// epoch named.
	delta: Option<Wire>,
	/// A claim's `num - next`: shows the lock's own period is not after the ended period the
	/// claim names.
	gap: Option<Wire>,
	/// A vote's secret flag: set when the lock is of the larger unit.
	big: Option<Wire>,
	/// A vote's secret flag: set when the tag shown is the lock's second tag on the ballot. Only
	/// a lock of the larger unit has one (Owner ruling C-1125).
	second: Option<Wire>,
}

/// What a Reserve transaction does with its lock.
#[derive(Clone, Copy, PartialEq)]
enum Action {
	Withdraw,
	Claim,
	Vote,
}

/// The two lock units, in rho (RESERVE_LOCK_UNITS in crypto/qr/params.js).
const LOCK_UNITS: [u64; 2] = [314_159_265_358, 517_000_000_000];

/// The leaf an action puts back for the same lock: the leaf and the rho of its commitment are
/// public, the commitment's blinding is secret.
struct Renew {
	new_leaf: Digest,
	lock_rho: Digest,
	r: [Wire; 4],
}

struct Reserve {
	lock_anchor: Digest,
	note_anchor: Digest,
	lock_nf: Digest,
	note_nf: Digest,
	cm: Digest,
	rho: Digest,
	fee: Wire,
	num: Wire,
	/// Public for a withdrawal and a claim; a vote does not show its unit.
	unit: Option<Wire>,
	mint: Wire,
	renew: Option<Renew>,
	/// A vote's ballot tag.
	tag: Option<Digest>,
	lock: LockIn,
	note: InputWires,
	out: OutputWires,
}

enum Statement {
	Spend(Spend),
	Lock(Lock),
	Claim(Claim),
	Reserve(Reserve),
}

fn public(b: &CircuitBuilder) -> Digest {
	array::from_fn(|_| b.add_inout())
}

fn secret(b: &CircuitBuilder) -> Digest {
	array::from_fn(|_| b.add_witness())
}

/// The root a leaf opens to along a 40-step path (pathRoot in crypto/qr/tree.js).
fn climb(b: &CircuitBuilder, leaf: Digest, index_bits: &[Wire; DEPTH], siblings: &[Digest; DEPTH]) -> Digest {
	let mut node = leaf;
	for l in 0..DEPTH {
		let s = siblings[l];
		let left: Digest = array::from_fn(|k| b.select(index_bits[l], s[k], node[k]));
		let right: Digest = array::from_fn(|k| b.select(index_bits[l], node[k], s[k]));
		node = two(b, 0x09, &left, &right);
	}
	node
}

struct ClaimSlot {
	cks: Digest,
	s: [Wire; 4],
	amount: Wire,
	index_bits: [Wire; DEPTH],
	siblings: [Digest; DEPTH],
	dummy: Wire,
}

struct Claim {
	anchor: Digest,
	nfs: [Digest; CLAIM_SLOTS],
	cm: Digest,
	rho: Digest,
	fee: Wire,
	slots: [ClaimSlot; CLAIM_SLOTS],
	output: OutputWires,
}

/// The DINS claim statement (claimStatementHolds in crypto/qr/dins.js): each slot opens a
/// credited share under the anchor of the claim tree, or is a dummy of credit 0, and shows its
/// nullifier; the note minted holds the summed credit less the fee.
fn build_claim(b: &CircuitBuilder) -> Claim {
	let anchor = public(b);
	let nfs: [Digest; CLAIM_SLOTS] = array::from_fn(|_| public(b));
	let cm = public(b);
	let rho = public(b);
	let fee = b.add_inout();
	let zero = b.add_constant_64(0);

	let mut sum = zero;
	let slots: [ClaimSlot; CLAIM_SLOTS] = array::from_fn(|i| {
		let w = ClaimSlot {
			cks: secret(b),
			s: array::from_fn(|_| b.add_witness()),
			amount: b.add_witness(),
			index_bits: array::from_fn(|_| b.add_witness()),
			siblings: array::from_fn(|_| secret(b)),
			dummy: b.add_witness(),
		};
		let ck = hash(b, 0x15, &w.cks);
		let share = hash(b, 0x16, &[ck.as_slice(), w.s.as_slice()].concat());
		let leaf = hash(b, 0x17, &[share.as_slice(), &[byte_swap(b, w.amount)]].concat());
		let node = climb(b, leaf, &w.index_bits, &w.siblings);
		let real = b.bnot(w.dummy);
		for k in 0..6 {
			b.assert_eq_cond(format!("membership[{i}][{k}]"), node[k], anchor[k], real);
		}
		b.assert_eq_cond(format!("dummy_value[{i}]"), w.amount, zero, w.dummy);
		let nf = hash(b, 0x18, &[w.cks.as_slice(), w.s.as_slice()].concat());
		b.assert_eq_v(format!("nullifier[{i}]"), nf, nfs[i]);
		// The summed credit stays below 2^64.
		let (next, carry) = b.iadd(sum, w.amount);
		b.assert_false(format!("claim_sum[{i}]"), carry);
		sum = next;
		w
	});

	let output = OutputWires { addr: secret(b), value: b.add_witness(), asset: secret(b), r: array::from_fn(|_| b.add_witness()) };
	let made = note_commit(b, "asset_claim".into(), output.value, &output.asset, &output.addr, &rho, &output.r);
	b.assert_eq_v("output_commit", made, cm);
	// credit = note + fee over the integers.
	let (paid, carry) = b.iadd(output.value, fee);
	b.assert_false("balance_carry", carry);
	b.assert_eq("balance", sum, paid);

	Claim { anchor, nfs, cm, rho, fee, slots, output }
}

/// One input: a note the prover owns under the anchor, or a dummy of value 0, that shows its
/// nullifier (inputHolds in crypto/qr/tx.js). `name` tells the inputs of one statement apart.
fn build_input(b: &CircuitBuilder, anchor: &Digest, nf_public: &Digest, name: &str) -> InputWires {
	let zero = b.add_constant_64(0);
	let w = InputWires {
		sk: secret(b),
		d: secret(b),
		value: b.add_witness(),
		asset: secret(b),
		rho: secret(b),
		r: array::from_fn(|_| b.add_witness()),
		index_bits: array::from_fn(|_| b.add_witness()),
		siblings: array::from_fn(|_| secret(b)),
		dummy: b.add_witness(),
	};
	let nk = hash(b, 0x02, &w.sk);
	let addr = two(b, 0x04, &nk, &w.d);
	let cm = note_commit(b, format!("asset_in[{name}]"), w.value, &w.asset, &addr, &w.rho, &w.r);
	let node = climb(b, cm, &w.index_bits, &w.siblings);
	let real = b.bnot(w.dummy);
	for k in 0..6 {
		b.assert_eq_cond(format!("membership[{name}][{k}]"), node[k], anchor[k], real);
	}
	b.assert_eq_cond(format!("dummy_value[{name}]"), w.value, zero, w.dummy);
	let nf = two(b, 0x06, &nk, &w.rho);
	b.assert_eq_v(format!("nullifier[{name}]"), nf, *nf_public);
	w
}

/// The input side of a spend and of a Reserve lock transaction: two inputs under one anchor
/// (inputsHold in crypto/qr/tx.js).
fn build_inputs(b: &CircuitBuilder) -> Ins {
	let anchor = public(b);
	let nfs = [public(b), public(b)];
	let inputs: [InputWires; 2] = array::from_fn(|i| build_input(b, &anchor, &nfs[i], &i.to_string()));
	Ins { anchor, nfs, inputs }
}

/// The private Reserve statement (reserveStatementHolds in crypto/qr/reserve_tx.js): the prover
/// owns a leaf of the lock tree whose lock is of one of the two units, shows the lock's
/// nullifier, and the note out holds the note in plus what the chain mints, less the fee.
/// A withdrawal: the lock is of the public unit and has unlocked. A claim: the lock is of the
/// public unit, the period the leaf names is in the epoch of the period named and not after it, and the new leaf is the same lock
/// under a fresh commitment, naming the period after. A vote: the lock had unlocked by the epoch
/// named, the epoch its ballot's result takes effect in, so a lock votes from the epoch it was made
/// in (C-1014); the public tag is a tag of the lock for that ballot (its one tag, or for a lock of
/// the larger unit one of its two; C-1125), and the new leaf is the same lock under a fresh
/// commitment with the named epoch as its unlock epoch, so a lock that has voted cannot be
/// withdrawn until that ballot has closed (C-1223 P2); the unit stays secret, and so does which
/// tag it is.
fn build_reserve(b: &CircuitBuilder, action: Action) -> Reserve {
	let lock_anchor = public(b);
	let note_anchor = public(b);
	let lock_nf = public(b);
	let note_nf = public(b);
	let cm = public(b);
	let rho = public(b);
	let fee = b.add_inout();
	let num = b.add_inout();
	let mint = b.add_inout();
	let unit = (action != Action::Vote).then(|| b.add_inout());
	let renew_public = (action != Action::Withdraw).then(|| (public(b), public(b)));
	let tag = (action == Action::Vote).then(|| public(b));

	let k = LockIn {
		sk: secret(b),
		d: secret(b),
		value: b.add_witness(),
		rho: secret(b),
		r: array::from_fn(|_| b.add_witness()),
		id: secret(b),
		unlock: b.add_witness(),
		next: b.add_witness(),
		index_bits: array::from_fn(|_| b.add_witness()),
		siblings: array::from_fn(|_| secret(b)),
		delta: (action != Action::Claim).then(|| b.add_witness()),
		gap: (action == Action::Claim).then(|| b.add_witness()),
		big: (action == Action::Vote).then(|| b.add_witness()),
		second: (action == Action::Vote).then(|| b.add_witness()),
	};
	// The leaf: the lock's commitment under the prover's own owner tag, its id and its terms.
	let nk = hash(b, 0x02, &k.sk);
	let addr = two(b, 0x04, &nk, &k.d);
	let lock_cm = commit(b, 0x0f, k.value, None, &addr, &k.rho, &k.r);
	let terms = [byte_swap(b, k.unlock), byte_swap(b, k.next)];
	let leaf = hash(b, 0x21, &[lock_cm.as_slice(), k.id.as_slice(), terms.as_slice()].concat());
	let node = climb(b, leaf, &k.index_bits, &k.siblings);
	b.assert_eq_v("lock_membership", node, lock_anchor);
	let nf = two(b, 0x22, &nk, &k.rho);
	b.assert_eq_v("lock_nullifier", nf, lock_nf);
	// An unused slot of a lock transaction holds 0 and can do nothing: the lock is of the unit
	// the transaction names, or for a vote of one of the two units, which one staying secret.
	match (unit, k.big) {
		(Some(unit), _) => b.assert_eq("lock_unit", k.value, unit),
		(None, Some(big)) => {
			let (small, large) = (b.add_constant_64(LOCK_UNITS[0]), b.add_constant_64(LOCK_UNITS[1]));
			b.assert_eq("lock_size", k.value, b.select(big, large, small));
		}
		(None, None) => unreachable!("an action shows its unit or proves it is one of the two"),
	}
	if let Some(delta) = k.delta {
		// unlock + delta = num over the integers: the lock unlocked in or before the named epoch.
		let (reached, carry) = b.iadd(k.unlock, delta);
		b.assert_eq("lock_locked", reached, num);
		b.assert_false("lock_locked_carry", carry);
	}
	// The terms the leaf put back names. Its period: the one after for a claim, the same for a
	// vote. Its unlock epoch: the same for a claim; for a vote the epoch named, the one the
	// ballot's result takes effect in (never before the lock's own: unlock + delta = num above).
	let period = match action {
		Action::Withdraw => None,
		Action::Claim => {
			// Each period once, in order: the period claimed is the one the leaf names. The claim
			// does not show it. It names an ended period (the chain checks that); the lock's own
			// period is in the same epoch (16 periods an epoch) and not after it: next + gap = num
			// over the integers.
			b.assert_eq("claim_period_epoch", b.shr(k.next, 4), b.shr(num, 4));
			let (reached, carry) = b.iadd(k.next, k.gap.expect("a claim has a gap"));
			b.assert_eq("claim_period", reached, num);
			b.assert_false("claim_period_after", carry);
			let (after, carry) = b.iadd(k.next, b.add_constant_64(1));
			b.assert_false("claim_period_carry", carry);
			Some((terms[0], byte_swap(b, after)))
		}
		Action::Vote => {
			// A tag of the lock on this epoch's ballot: its owner's spend secret, its id, the epoch.
			// A lock of pi SHE has one tag and one vote. A lock of 5.17 SHE has two of each: its
			// second tag is the same three under a domain of its own. The tag shown is the first,
			// or it is the second and the lock is of the larger unit. Which one is secret, as the
			// unit is: both are worked out and one is picked, so the two cases are one circuit.
			let epoch = [byte_swap(b, num)];
			let data = [k.sk.as_slice(), k.id.as_slice(), epoch.as_slice()].concat();
			let first = hash(b, 0x25, &data);
			let other = hash(b, 0x31, &data);
			let second = k.second.expect("a vote says which tag it shows");
			let big = k.big.expect("a vote says which unit its lock is of");
			b.assert_false("ballot_tag_second", b.band(second, b.bnot(big)));
			let made: Digest = array::from_fn(|i| b.select(second, other[i], first[i]));
			b.assert_eq_v("ballot_tag", made, tag.expect("a vote has a tag"));
			Some((epoch[0], terms[1]))
		}
	};
	let renew = period.map(|(unlock, period)| {
		let (new_leaf, lock_rho) = renew_public.expect("an action that puts the lock back has a new leaf");
		let r: [Wire; 4] = array::from_fn(|_| b.add_witness());
		// Same value, same owner tag, same id; a fresh rho and blinding.
		let renewed = commit(b, 0x0f, k.value, None, &addr, &lock_rho, &r);
		let terms = [unlock, period];
		let made = hash(b, 0x21, &[renewed.as_slice(), k.id.as_slice(), terms.as_slice()].concat());
		b.assert_eq_v("lock_leaf", made, new_leaf);
		Renew { new_leaf, lock_rho, r }
	});

	let note = build_input(b, &note_anchor, &note_nf, "note");
	let out = OutputWires { addr: secret(b), value: b.add_witness(), asset: secret(b), r: array::from_fn(|_| b.add_witness()) };
	let made = note_commit(b, "asset_out".into(), out.value, &out.asset, &out.addr, &rho, &out.r);
	b.assert_eq_v("output_commit", made, cm);
	// note in + minted = note out + fee over the integers: equal low words and equal carries.
	let (sum_in, carry_in) = b.iadd(note.value, mint);
	let (sum_out, carry_out) = b.iadd(out.value, fee);
	b.assert_eq("balance", sum_in, sum_out);
	b.assert_false("balance_carry", b.bxor(carry_in, carry_out));

	Reserve { lock_anchor, note_anchor, lock_nf, note_nf, cm, rho, fee, num, unit, mint, renew, tag, lock: k, note, out }
}

/// inputs = paid + fee over the integers, where `paid` is the sum of two 64-bit terms: equal low
/// words and equal carries.
fn balance(b: &CircuitBuilder, ins: &Ins, paid_a: Wire, paid_b: Wire, fee: Wire) {
	let (sum_in, carry_in) = b.iadd(ins.inputs[0].value, ins.inputs[1].value);
	let (sum_out, carry_out) = b.iadd(paid_a, paid_b);
	let (sum_all, carry_fee) = b.iadd(sum_out, fee);
	b.assert_eq("balance", sum_in, sum_all);
	b.assert_false("balance_carry", b.bxor_multi(&[carry_in, carry_out, carry_fee]));
	b.assert_false("balance_two_carries", b.band(carry_out, carry_fee));
}

fn build(b: &CircuitBuilder) -> Spend {
	let ins = build_inputs(b);
	let cms = [public(b), public(b)];
	let rhos = [public(b), public(b)];
	let fee = b.add_inout();

	let outputs: [OutputWires; 2] = array::from_fn(|i| {
		let w = OutputWires { addr: secret(b), value: b.add_witness(), asset: secret(b), r: array::from_fn(|_| b.add_witness()) };
		let cm = note_commit(b, format!("asset_out[{i}]"), w.value, &w.asset, &w.addr, &rhos[i], &w.r);
		b.assert_eq_v(format!("output_commit[{i}]"), cm, cms[i]);
		w
	});

	// in_0 + in_1 = out_0 + out_1 + fee over the integers.
	balance(b, &ins, outputs[0].value, outputs[1].value, fee);

	Spend { ins, cms, rhos, fee, outputs }
}

/// The Reserve lock statement (lockStatementHolds in crypto/qr/lock.js).
fn build_lock(b: &CircuitBuilder) -> Lock {
	let ins = build_inputs(b);
	let lock_cms: [Digest; LOCK_SLOTS] = array::from_fn(|_| public(b));
	let change_cm = public(b);
	let lock_rhos: [Digest; LOCK_SLOTS] = array::from_fn(|_| public(b));
	let change_rho = public(b);
	let fee = b.add_inout();
	// The public lock count times the unit, and the unit (pi SHE or 5.17 SHE in rho); the verifier
	// computes both from the transaction.
	let locked = b.add_inout();
	let unit = b.add_inout();
	let zero = b.add_constant_64(0);

	let mut sum = zero;
	let slots: [SlotWires; LOCK_SLOTS] = array::from_fn(|j| {
		let w = SlotWires { addr: secret(b), value: b.add_witness(), real: b.add_witness(), r: array::from_fn(|_| b.add_witness()) };
		// A slot holds exactly one unit or nothing.
		b.assert_eq(format!("lock_size[{j}]"), w.value, b.select(w.real, unit, zero));
		let cm = commit(b, 0x0f, w.value, None, &w.addr, &lock_rhos[j], &w.r);
		b.assert_eq_v(format!("lock_commit[{j}]"), cm, lock_cms[j]);
		// 16 values of at most one unit cannot carry out of 64 bits.
		sum = b.iadd(sum, w.value).0;
		w
	});
	b.assert_eq("lock_count", sum, locked);

	let change = OutputWires { addr: secret(b), value: b.add_witness(), asset: secret(b), r: array::from_fn(|_| b.add_witness()) };
	let cm = note_commit(b, "asset_change".into(), change.value, &change.asset, &change.addr, &change_rho, &change.r);
	b.assert_eq_v("output_commit", cm, change_cm);

	// in_0 + in_1 = locked + change + fee over the integers.
	balance(b, &ins, locked, change.value, fee);

	Lock { ins, lock_cms, change_cm, lock_rhos, change_rho, fee, locked, unit, slots, change }
}

// Zero `b` with stores the compiler cannot drop.
fn wipe(b: &mut [u8]) {
	for x in b.iter_mut() {
		// A plain store to memory that is about to be freed is one the compiler may drop.
		unsafe { std::ptr::write_volatile(x, 0) };
	}
	std::sync::atomic::compiler_fence(std::sync::atomic::Ordering::SeqCst);
}

/// Bytes that are zeroed when they go out of scope: the inputs as read, and each field decoded
/// from them. The inputs of a proof name the spend secret, a note's opening and its path.
struct Wiped(Vec<u8>);

impl Drop for Wiped {
	fn drop(&mut self) {
		wipe(&mut self.0);
	}
}

impl std::ops::Deref for Wiped {
	type Target = [u8];
	fn deref(&self) -> &[u8] {
		&self.0
	}
}

// Give `buf` twice the room. A Vec that grows by itself frees its old memory as it is, with
// the bytes still in it; here the old memory is zeroed first. Returns the memory left behind.
fn grow(buf: &mut Vec<u8>) -> Vec<u8> {
	let mut next = Vec::with_capacity(buf.capacity() * 2);
	next.extend_from_slice(buf);
	let mut old = std::mem::replace(buf, next);
	wipe(&mut old);
	old
}

// Read `from` to its end into memory that is zeroed when it goes, and whenever it moves.
fn read_wiped(mut from: impl std::io::Read) -> Result<Wiped> {
	let mut buf = Wiped(Vec::with_capacity(1 << 16));
	loop {
		if buf.0.len() == buf.0.capacity() {
			grow(&mut buf.0);
		}
		let at = buf.0.len();
		let room = buf.0.capacity();
		buf.0.resize(room, 0);
		let n = from.read(&mut buf.0[at..])?;
		buf.0.truncate(at + n);
		if n == 0 {
			return Ok(buf);
		}
	}
}

// Zero every value of the parsed inputs in place: each string's bytes, each number and each
// flag. The names of the fields stay; they are the same in every inputs file.
fn wipe_value(v: &mut Value) {
	match v {
		Value::Array(a) => a.iter_mut().for_each(wipe_value),
		Value::Object(o) => o.values_mut().for_each(wipe_value),
		// Zero bytes are valid UTF-8, so the string stays a string of the same length.
		Value::String(s) => wipe(unsafe { s.as_bytes_mut() }),
		// A number or a flag lies inside the value itself: the whole value is overwritten.
		// Neither owns memory, so nothing is leaked by not dropping it first.
		Value::Number(_) | Value::Bool(_) => unsafe { std::ptr::write_volatile(v, Value::Null) },
		Value::Null => {}
	}
}

// The parsed inputs, zeroed (by the function named) when they go: at the end of main, on an
// early return, and when a panic unwinds through main.
struct Parsed(Value, fn(&mut Value));

impl Drop for Parsed {
	fn drop(&mut self) {
		(self.1)(&mut self.0);
	}
}

fn bytes(v: &Value, len: usize) -> Result<Wiped> {
	let a = v.as_array().context("byte array")?;
	if a.len() != len {
		bail!("byte array length {} is not {len}", a.len());
	}
	let mut out = Wiped(Vec::with_capacity(len));
	for x in a {
		out.0.push(u8::try_from(x.as_u64().context("byte")?)?);
	}
	Ok(out)
}

fn fill_words(w: &mut WitnessFiller<'_>, wires: &[Wire], v: &Value) -> Result<()> {
	for (wire, chunk) in wires.iter().zip(bytes(v, 8 * wires.len())?.chunks(8)) {
		w[*wire] = Word(u64::from_be_bytes(chunk.try_into()?));
	}
	Ok(())
}

fn number(v: &Value) -> Result<u64> {
	Ok(v.as_str().context("u64 as text")?.parse()?)
}

fn flag(v: &Value) -> Result<Word> {
	Ok(Word(if v.as_bool().context("bool")? { u64::MAX } else { 0 }))
}

fn fill_inputs_public(s: &Ins, w: &mut WitnessFiller<'_>, j: &Value) -> Result<()> {
	fill_words(w, &s.anchor, &j["anchor"])?;
	for i in 0..2 {
		fill_words(w, &s.nfs[i], &j["nfs"][i])?;
	}
	Ok(())
}

fn fill_input(x: &InputWires, w: &mut WitnessFiller<'_>, v: &Value) -> Result<()> {
	fill_words(w, &x.sk, &v["sk"])?;
	fill_words(w, &x.d, &v["d"])?;
	w[x.value] = Word(number(&v["value"])?);
	fill_words(w, &x.asset, &v["asset"])?;
	fill_words(w, &x.rho, &v["rho"])?;
	fill_words(w, &x.r, &v["r"])?;
	for l in 0..DEPTH {
		w[x.index_bits[l]] = flag(&v["index_bits"][l])?;
		fill_words(w, &x.siblings[l], &v["siblings"][l])?;
	}
	w[x.dummy] = flag(&v["dummy"])?;
	Ok(())
}

fn fill_inputs_secret(s: &Ins, w: &mut WitnessFiller<'_>, j: &Value) -> Result<()> {
	for i in 0..2 {
		fill_input(&s.inputs[i], w, &j["inputs"][i])?;
	}
	Ok(())
}

fn fill_output(x: &OutputWires, w: &mut WitnessFiller<'_>, v: &Value) -> Result<()> {
	fill_words(w, &x.addr, &v["addr"])?;
	w[x.value] = Word(number(&v["value"])?);
	fill_words(w, &x.asset, &v["asset"])?;
	fill_words(w, &x.r, &v["r"])
}

fn fill_public(s: &Statement, w: &mut WitnessFiller<'_>, j: &Value) -> Result<()> {
	match s {
		Statement::Spend(s) => {
			fill_inputs_public(&s.ins, w, j)?;
			for i in 0..2 {
				fill_words(w, &s.cms[i], &j["cms"][i])?;
				fill_words(w, &s.rhos[i], &j["rhos"][i])?;
			}
			w[s.fee] = Word(number(&j["fee"])?);
		}
		Statement::Lock(s) => {
			fill_inputs_public(&s.ins, w, j)?;
			for i in 0..LOCK_SLOTS {
				fill_words(w, &s.lock_cms[i], &j["lock_cms"][i])?;
				fill_words(w, &s.lock_rhos[i], &j["lock_rhos"][i])?;
			}
			fill_words(w, &s.change_cm, &j["change_cm"])?;
			fill_words(w, &s.change_rho, &j["change_rho"])?;
			w[s.fee] = Word(number(&j["fee"])?);
			w[s.locked] = Word(number(&j["locked"])?);
			w[s.unit] = Word(number(&j["unit"])?);
		}
		Statement::Claim(s) => {
			fill_words(w, &s.anchor, &j["anchor"])?;
			if j["nfs"].as_array().map(Vec::len) != Some(CLAIM_SLOTS) {
				bail!("a claim shows {CLAIM_SLOTS} nullifiers");
			}
			for i in 0..CLAIM_SLOTS {
				fill_words(w, &s.nfs[i], &j["nfs"][i])?;
			}
			fill_words(w, &s.cm, &j["cm"])?;
			fill_words(w, &s.rho, &j["rho"])?;
			w[s.fee] = Word(number(&j["fee"])?);
		}
		Statement::Reserve(s) => {
			fill_words(w, &s.lock_anchor, &j["lock_anchor"])?;
			fill_words(w, &s.note_anchor, &j["note_anchor"])?;
			fill_words(w, &s.lock_nf, &j["lock_nf"])?;
			fill_words(w, &s.note_nf, &j["note_nf"])?;
			fill_words(w, &s.cm, &j["cm"])?;
			fill_words(w, &s.rho, &j["rho"])?;
			w[s.fee] = Word(number(&j["fee"])?);
			w[s.num] = Word(number(&j["num"])?);
			if let Some(unit) = s.unit {
				w[unit] = Word(number(&j["unit"])?);
			}
			if let Some(tag) = &s.tag {
				fill_words(w, tag, &j["tag"])?;
			}
			w[s.mint] = Word(number(&j["mint"])?);
			if let Some(n) = &s.renew {
				fill_words(w, &n.new_leaf, &j["new_leaf"])?;
				fill_words(w, &n.lock_rho, &j["lock_rho"])?;
			}
		}
	}
	Ok(())
}

fn fill_secret(s: &Statement, w: &mut WitnessFiller<'_>, j: &Value) -> Result<()> {
	match s {
		Statement::Spend(s) => {
			fill_inputs_secret(&s.ins, w, j)?;
			for i in 0..2 {
				fill_output(&s.outputs[i], w, &j["outputs"][i])?;
			}
		}
		Statement::Lock(s) => {
			fill_inputs_secret(&s.ins, w, j)?;
			if j["slots"].as_array().map(Vec::len) != Some(LOCK_SLOTS) {
				bail!("a lock witness has {LOCK_SLOTS} slots");
			}
			for i in 0..LOCK_SLOTS {
				let (x, v) = (&s.slots[i], &j["slots"][i]);
				let value = number(&v["value"])?;
				fill_words(w, &x.addr, &v["addr"])?;
				w[x.value] = Word(value);
				w[x.real] = Word(if value == 0 { 0 } else { u64::MAX });
				fill_words(w, &x.r, &v["r"])?;
			}
			fill_output(&s.change, w, &j["change"])?;
		}
		Statement::Claim(s) => {
			if j["slots"].as_array().map(Vec::len) != Some(CLAIM_SLOTS) {
				bail!("a claim witness has {CLAIM_SLOTS} slots");
			}
			for i in 0..CLAIM_SLOTS {
				let (x, v) = (&s.slots[i], &j["slots"][i]);
				fill_words(w, &x.cks, &v["cks"])?;
				fill_words(w, &x.s, &v["s"])?;
				w[x.amount] = Word(number(&v["amount"])?);
				for l in 0..DEPTH {
					w[x.index_bits[l]] = flag(&v["index_bits"][l])?;
					fill_words(w, &x.siblings[l], &v["siblings"][l])?;
				}
				w[x.dummy] = flag(&v["dummy"])?;
			}
			fill_output(&s.output, w, &j["output"])?;
		}
		Statement::Reserve(s) => {
			let (x, v) = (&s.lock, &j["lock"]);
			fill_words(w, &x.sk, &v["sk"])?;
			fill_words(w, &x.d, &v["d"])?;
			w[x.value] = Word(number(&v["value"])?);
			fill_words(w, &x.rho, &v["rho"])?;
			fill_words(w, &x.r, &v["r"])?;
			fill_words(w, &x.id, &v["id"])?;
			let unlock = number(&v["unlock"])?;
			w[x.unlock] = Word(unlock);
			let next = number(&v["next"])?;
			w[x.next] = Word(next);
			for l in 0..DEPTH {
				w[x.index_bits[l]] = flag(&v["index_bits"][l])?;
				fill_words(w, &x.siblings[l], &v["siblings"][l])?;
			}
			if let Some(delta) = x.delta {
				// A lock that has not unlocked has no such difference: the sum then carries.
				w[delta] = Word(number(&j["num"])?.wrapping_sub(unlock));
			}
			if let Some(gap) = x.gap {
				// A period after the one named has no such difference: the sum then carries.
				w[gap] = Word(number(&j["num"])?.wrapping_sub(next));
			}
			if let Some(big) = x.big {
				w[big] = flag(&v["big"])?;
			}
			if let Some(second) = x.second {
				w[second] = flag(&v["second"])?;
			}
			if let Some(n) = &s.renew {
				fill_words(w, &n.r, &j["leaf"]["r"])?;
			}
			fill_input(&s.note, w, &j["note"])?;
			fill_output(&s.out, w, &j["out"])?;
		}
	}
	Ok(())
}

/// The statements of one circuit: one for a spend, a lock or a claim, `count` spends for a batch.
fn statements(b: &CircuitBuilder, shape: &str, count: usize) -> Result<Vec<Statement>> {
	Ok(match shape {
		"spend" => vec![Statement::Spend(build(b))],
		"lock" => vec![Statement::Lock(build_lock(b))],
		"claim" => vec![Statement::Claim(build_claim(b))],
		"reserve-withdraw" => vec![Statement::Reserve(build_reserve(b, Action::Withdraw))],
		"reserve-claim" => vec![Statement::Reserve(build_reserve(b, Action::Claim))],
		"reserve-vote" => vec![Statement::Reserve(build_reserve(b, Action::Vote))],
		"batch" => {
			if !(BATCH_MIN..=BATCH_MAX).contains(&count) {
				bail!("a batch holds {BATCH_MIN} to {BATCH_MAX} spends, not {count}");
			}
			(0..count).map(|_| Statement::Spend(build(b))).collect()
		}
		other => bail!("unknown shape {other}"),
	})
}

/// The shape an inputs file names, and the part of the file that fills each of its statements.
fn parts(j: &Value) -> Result<(&str, Vec<&Value>)> {
	let shape = j["shape"].as_str().unwrap_or("spend");
	let list = match shape {
		"batch" => j["spends"].as_array().context("a batch has a list of spends")?.iter().collect(),
		_ => vec![j],
	};
	Ok((shape, list))
}

/// Check every proof of a block in one process (see the usage note at the top of this file).
fn verify_block(list: &str, log_inv_rate: usize, suite: &str) -> Result<()> {
	if suite != "sha384" {
		bail!("a proof is checked with sha384");
	}
	let total = Instant::now();
	let l: Value = serde_json::from_str(&fs::read_to_string(list)?)?;
	let items = l["items"].as_array().context("a block list has items")?;
	let t = Instant::now();
	let mut loaded: Vec<((String, usize), Value, Vec<u8>)> = Vec::with_capacity(items.len());
	let mut proof_bytes = 0usize;
	for it in items {
		let j: Value = serde_json::from_str(&fs::read_to_string(it["inputs"].as_str().context("an item names its inputs file")?)?)?;
		let proof = fs::read(it["proof"].as_str().context("an item names its proof file")?)?;
		proof_bytes += proof.len();
		let key = {
			let (shape, values) = parts(&j)?;
			(shape.to_string(), values.len())
		};
		loaded.push((key, j, proof));
	}
	let read_ms = t.elapsed().as_millis();
	let workers: usize = std::env::var("QUILL_BLOCK_THREADS").ok().and_then(|v| v.parse().ok()).unwrap_or(1).max(1);
	let mut keys: Vec<(String, usize)> = Vec::new();
	for (k, _, _) in &loaded {
		if !keys.contains(k) {
			keys.push(k.clone());
		}
	}
	let (mut setup_ms, mut verify_ms) = (0u128, 0u128);
	let first_bad: Mutex<Option<usize>> = Mutex::new(None);
	for key in &keys {
		let t = Instant::now();
		let builder = CircuitBuilder::new();
		let sts = statements(&builder, &key.0, key.1)?;
		let circuit = builder.build();
		let verifier = setup_zk_verifier::<Sha384HashSuite>(circuit.constraint_system().clone(), log_inv_rate)?;
		let group_setup = t.elapsed().as_millis();
		setup_ms += group_setup;
		let group: Vec<usize> = (0..loaded.len()).filter(|&i| &loaded[i].0 == key).collect();
		let next = AtomicUsize::new(0);
		let t = Instant::now();
		std::thread::scope(|scope| {
			for _ in 0..workers.min(group.len()) {
				scope.spawn(|| {
					loop {
						let n = next.fetch_add(1, Ordering::Relaxed);
						if n >= group.len() {
							break;
						}
						let i = group[n];
						let (_, j, proof) = &loaded[i];
						let checked = (|| -> Result<()> {
							let (_, values) = parts(j)?;
							let mut filler = circuit.new_witness_filler();
							for (s, v) in sts.iter().zip(values) {
								fill_public(s, &mut filler, v)?;
							}
							let public = filler.into_value_vec();
							check_with::<_, Sha384>(&verifier, &public, proof.clone(), &bytes(&j["digest"], 48)?)
						})();
						if checked.is_err() {
							let mut bad = first_bad.lock().unwrap();
							*bad = Some(bad.map_or(i, |x| x.min(i)));
						}
					}
				});
			}
		});
		let group_verify = t.elapsed().as_millis();
		verify_ms += group_verify;
		println!("block_group shape={} statements={} items={} setup_ms={group_setup} verify_ms={group_verify}", key.0, key.1, group.len());
	}
	if let Some(i) = *first_bad.lock().unwrap() {
		println!("BLOCK_VERIFY_REFUSED item={i}");
		std::process::exit(1);
	}
	println!(
		"BLOCK_VERIFY_OK items={} proof_bytes={proof_bytes} threads={workers} read_ms={read_ms} setup_ms={setup_ms} verify_ms={verify_ms} total_ms={}",
		loaded.len(),
		total.elapsed().as_millis()
	);
	Ok(())
}

// The inputs file of a prove or a verify. `-` names standard input: a wallet hands its inputs
// over a pipe, never a file (they name the spend secret), and by the same name on every
// operating system.
fn read_inputs(path: &str) -> Result<Wiped> {
	if path == "-" {
		return read_wiped(std::io::stdin().lock());
	}
	read_wiped(fs::File::open(path)?)
}

fn main() -> Result<()> {
	let args: Vec<String> = std::env::args().collect();
	if args.len() != 6 {
		bail!("usage: <prove|verify|verify-block|agg> <inputs.json|list.json> <proof|-> <log_inv_rate> <sha384|incircuit|deferred>");
	}
	let log_inv_rate: usize = args[4].parse()?;
	// The number of test queries of each rate is a fixed table (binius64-queries.patch).
	if !(1..=4).contains(&log_inv_rate) {
		bail!("log_inv_rate {log_inv_rate}: no test query count is fixed for this rate");
	}
	if args[1] == "verify-block" {
		return verify_block(&args[2], log_inv_rate, &args[5]);
	}
	// The inputs are held in memory that is zeroed: as read, as parsed, and each field as it is
	// decoded. What the Binius64 prover holds of them (the witness) is its own and is not.
	let text = read_inputs(&args[2])?;
	let j = Parsed(serde_json::from_slice(&text)?, wipe_value);
	drop(text);
	let done = run(&args, log_inv_rate, &j.0);
	drop(j);
	match done? {
		0 => Ok(()),
		code => std::process::exit(code),
	}
}

// One prove, verify or agg over the parsed inputs. Returns the exit code, so that the inputs
// are zeroed before the process ends, whatever the code. A panic in here zeroes them as well
// (Parsed).
fn run(args: &[String], log_inv_rate: usize, j: &Value) -> Result<i32> {
	let message = bytes(&j["digest"], 48)?;

	let t = Instant::now();
	let builder = CircuitBuilder::new();
	// Each statement with the part of the inputs file that fills it.
	let (shape, values) = parts(j)?;
	let spends: Vec<(Statement, &Value)> = statements(&builder, shape, values.len())?.into_iter().zip(values).collect();
	let circuit = builder.build();
	let cs = circuit.constraint_system().clone();
	println!("build_ms={} shape={shape} statements={} and_constraints={}", t.elapsed().as_millis(), spends.len(), cs.and_constraints.len());
	let mut filler = circuit.new_witness_filler();
	for (spend, v) in &spends {
		fill_public(spend, &mut filler, v)?;
	}

	match (args[1].as_str(), args[5].as_str()) {
		("prove", suite) => {
			for (spend, v) in &spends {
				fill_secret(spend, &mut filler, v)?;
			}
			let t = Instant::now();
			if let Err(e) = circuit.populate_wire_witness(&mut filler) {
				println!("WITNESS_REFUSED {e}");
				return Ok(2);
			}
			let witness = filler.into_value_vec();
			println!("witness_ms={}", t.elapsed().as_millis());
			macro_rules! run {
				($h:ty, $d:ty) => {{
					let t = Instant::now();
					let (verifier, prover) = setup_zk::<$h>(cs, log_inv_rate)?;
					println!("setup_ms={}", t.elapsed().as_millis());
					let t = Instant::now();
					let proof = prove_with::<$h, $d>(&prover, &witness, &message)?;
					println!("prove_ms={} proof_bytes={}", t.elapsed().as_millis(), proof.len());
					fs::write(&args[3], &proof)?;
					let t = Instant::now();
					check_with::<$h, $d>(&verifier, &witness, proof, &message)?;
					println!("verify_ms={} (same process)", t.elapsed().as_millis());
				}};
			}
			match suite {
				"sha384" => run!(Sha384HashSuite, Sha384),
				// Not what a checker takes (see the note at the top of this file).
				"sha256" => run!(Sha256HashSuite, Sha256),
				"sha384-tree-sha256-transcript" => run!(Sha384HashSuite, Sha256),
				"sha256-tree-sha384-transcript" => run!(Sha256HashSuite, Sha384),
				other => bail!("unknown hash suite {other}"),
			}
			println!("PROVE_OK zk=on suite={suite} log_inv_rate={log_inv_rate}");
		}
		// Aggregation probe (C-819): prove the spend without zero-knowledge, build the circuit that
		// verifies that proof, and prove that circuit with zero-knowledge on. The last argument
		// picks how the inner wiring claim is settled: incircuit or deferred.
		("agg", discharge) => {
			use binius_frontend::CircuitStat;
			use binius_hash::StdHashSuite;
			use binius_recursion::{Discharge, RecursiveCircuit};
			let e = |x: &dyn std::fmt::Display| anyhow::anyhow!("{x}");
			for (spend, v) in &spends {
				fill_secret(spend, &mut filler, v)?;
			}
			if let Err(x) = circuit.populate_wire_witness(&mut filler) {
				println!("WITNESS_REFUSED {x}");
				return Ok(2);
			}
			let witness = filler.into_value_vec();
			let verifier = binius_verifier::Verifier::<StdHashSuite>::setup(cs, log_inv_rate).map_err(|x| e(&x))?;
			let prover = binius_prover::Prover::<binius_field::arch::OptimalPackedB128, StdHashSuite>::setup(verifier.clone())
				.map_err(|x| e(&x))?;
			let t = Instant::now();
			let mut pt = binius_transcript::ProverTranscript::new(binius_verifier::config::StdChallenger::default());
			prover.prove(&witness, &mut pt).map_err(|x| e(&x))?;
			let inner = pt.finalize();
			println!("inner_prove_ms={} inner_proof_bytes={} inner_zk=off", t.elapsed().as_millis(), inner.len());
			let d = match discharge {
				"incircuit" => Discharge::InCircuit,
				"deferred" => Discharge::Deferred,
				other => bail!("unknown discharge {other}"),
			};
			let t = Instant::now();
			let rc = RecursiveCircuit::build_with(verifier, d).map_err(|x| e(&x))?;
			let stat = CircuitStat::collect(rc.circuit());
			println!(
				"recursive_build_ms={} gates={} and={} bmul={} zero={}",
				t.elapsed().as_millis(),
				stat.n_gates,
				stat.n_and_constraints,
				stat.n_bmul_constraints,
				stat.n_zero_constraints
			);
			let t = Instant::now();
			let outer_witness = rc.witness(witness.inout(), inner).map_err(|x| e(&x))?;
			println!("recursive_witness_ms={}", t.elapsed().as_millis());
			let ocs = rc.circuit().constraint_system().clone();
			// QUILL_OUTER_ZK=0 proves the outer circuit without zero-knowledge: a probe of whether the
			// outer circuit can be proved at all. Such a proof is never a block proof.
			if std::env::var("QUILL_OUTER_ZK").as_deref() == Ok("0") {
				let t = Instant::now();
				let ov = binius_verifier::Verifier::<StdHashSuite>::setup(ocs, log_inv_rate).map_err(|x| e(&x))?;
				let op = binius_prover::Prover::<binius_field::arch::OptimalPackedB128, StdHashSuite>::setup(ov.clone())
					.map_err(|x| e(&x))?;
				println!("outer_setup_ms={} outer_zk=off", t.elapsed().as_millis());
				let t = Instant::now();
				let mut pt = binius_transcript::ProverTranscript::new(binius_verifier::config::StdChallenger::default());
				op.prove(&outer_witness, &mut pt).map_err(|x| e(&x))?;
				let proof = pt.finalize();
				println!("outer_prove_ms={} outer_proof_bytes={} outer_zk=off", t.elapsed().as_millis(), proof.len());
				let t = Instant::now();
				let mut vt = binius_transcript::VerifierTranscript::new(binius_verifier::config::StdChallenger::default(), proof);
				ov.verify(outer_witness.inout(), &mut vt).map_err(|x| e(&x))?;
				vt.finalize().map_err(|x| e(&x))?;
				println!("outer_verify_ms={} (same process)", t.elapsed().as_millis());
				println!("AGG_PROBE_OK outer_zk=off discharge={discharge} log_inv_rate={log_inv_rate}");
				return Ok(0);
			}
			// The outer proof, the one a block would carry, is over SHA-384 like every other. The
			// inner proof is checked by the pin's recursion circuit, which is written for its
			// SHA-256 trees and transcript and takes no other (binius-recursion): an aggregate for
			// the chain needs that circuit over SHA-384 first.
			let t = Instant::now();
			let (ov, op) = setup_zk::<Sha384HashSuite>(ocs, log_inv_rate)?;
			println!("outer_setup_ms={}", t.elapsed().as_millis());
			let t = Instant::now();
			let proof = prove_with::<Sha384HashSuite, Sha384>(&op, &outer_witness, &message)?;
			println!("outer_prove_ms={} outer_proof_bytes={} outer_zk=on", t.elapsed().as_millis(), proof.len());
			fs::write(&args[3], &proof)?;
			let t = Instant::now();
			check_with::<Sha384HashSuite, Sha384>(&ov, &outer_witness, proof, &message)?;
			println!("outer_verify_ms={} (same process)", t.elapsed().as_millis());
			if d == Discharge::Deferred {
				let t = Instant::now();
				rc.check_deferred(outer_witness.inout()).map_err(|x| e(&x))?;
				println!("deferred_check_ms={}", t.elapsed().as_millis());
			}
			println!("AGG_OK discharge={discharge} log_inv_rate={log_inv_rate}");
		}
		("verify", suite) => {
			let public = filler.into_value_vec();
			let proof = fs::read(&args[3])?;
			if suite != "sha384" {
				bail!("a proof is checked with sha384");
			}
			let t = Instant::now();
			let verifier = setup_zk_verifier::<Sha384HashSuite>(cs, log_inv_rate)?;
			println!("verifier_setup_ms={}", t.elapsed().as_millis());
			let t = Instant::now();
			let result = check_with::<_, Sha384>(&verifier, &public, proof, &message);
			println!("verify_ms={}", t.elapsed().as_millis());
			match result {
				Ok(()) => println!("VERIFY_OK"),
				Err(e) => {
					println!("VERIFY_REFUSED {e}");
					return Ok(1);
				}
			}
		}
		_ => bail!("unknown mode"),
	}
	Ok(0)
}

#[cfg(test)]
mod wipe_tests {
	use super::*;

	#[test]
	fn wipe_zeroes_every_byte() {
		let mut b = vec![7u8; 300];
		wipe(&mut b);
		assert!(b.iter().all(|x| *x == 0));
	}

	#[test]
	fn the_inputs_are_read_whole_across_growth() {
		let data: Vec<u8> = (0..300_000u32).map(|i| (i % 251) as u8).collect();
		let got = read_wiped(&data[..]).unwrap();
		assert_eq!(&*got, &data[..]);
		assert_eq!(&*read_wiped(&b""[..]).unwrap(), &b""[..]);
	}

	#[test]
	fn memory_left_behind_by_growth_is_zeroed() {
		let mut buf = Vec::with_capacity(8);
		buf.extend_from_slice(&[1, 2, 3, 4, 5, 6, 7, 8]);
		let old = grow(&mut buf);
		assert_eq!(buf, [1, 2, 3, 4, 5, 6, 7, 8]);
		assert!(buf.capacity() >= 16);
		assert_eq!(old, [0u8; 8], "the bytes the buffer left");
	}

	#[test]
	fn no_value_of_the_parsed_inputs_is_left() {
		let mut j: Value = serde_json::from_str(r#"{"shape":"spend","sk":[1,2,255],"value":"12345","dummy":true,"inputs":[{"r":[9,9],"index_bits":[false,true]}],"none":null}"#).unwrap();
		wipe_value(&mut j);
		let want: Value =
			serde_json::from_str(r#"{"shape":"\u0000\u0000\u0000\u0000\u0000","sk":[null,null,null],"value":"\u0000\u0000\u0000\u0000\u0000","dummy":null,"inputs":[{"r":[null,null],"index_bits":[null,null]}],"none":null}"#).unwrap();
		assert_eq!(j, want);
	}

	#[test]
	fn a_panic_zeroes_the_parsed_inputs() {
		use std::sync::Mutex;
		static SEEN: Mutex<Option<Value>> = Mutex::new(None);
		fn wipe_and_show(v: &mut Value) {
			wipe_value(v);
			*SEEN.lock().unwrap() = Some(v.clone());
		}
		let r = std::panic::catch_unwind(|| {
			let _j = Parsed(serde_json::json!({"sk":[1,2],"value":"77"}), wipe_and_show);
			panic!("a fault in the middle of a proof");
		});
		assert!(r.is_err());
		assert_eq!(SEEN.lock().unwrap().take().unwrap(), serde_json::json!({"sk":[null,null],"value":"\u{0}\u{0}"}));
	}

	#[test]
	fn a_field_decodes_as_before() {
		let j: Value = serde_json::from_str(r#"{"d":[0,1,254,255]}"#).unwrap();
		assert_eq!(&*bytes(&j["d"], 4).unwrap(), &[0u8, 1, 254, 255][..]);
		assert!(bytes(&j["d"], 3).is_err());
		assert!(bytes(&serde_json::json!([256]), 1).is_err());
	}
}
