#![cfg_attr(docsrs, feature(doc_cfg))]
#![doc = include_str!("../README.md")]
#![cfg_attr(not(feature = "std"), no_std)]
#![deny(missing_docs)]
#![allow(non_snake_case)]

use std_shims::{vec, vec::Vec};

use zeroize::{Zeroize, ZeroizeOnDrop};

use ciphersuite::{
  group::ff::{Field as _, FromUniformBytes},
  Ciphersuite,
};

use generalized_bulletproofs::{
  PedersenCommitment, PedersenVectorCommitment, ProofGenerators,
  transcript::{Transcript as ProverTranscript, VerifierTranscript, Commitments},
  arithmetic_circuit_proof::{
    AcStatementError, ArithmeticCircuitStatement, ArithmeticCircuitWitness,
  },
};
pub use generalized_bulletproofs::arithmetic_circuit_proof::{Variable, LinComb};

mod gadgets;

/// A trait for the transcript, whether proving for verifying, as necessary for sampling
/// challenges.
pub trait Transcript {
  /// Sample a challenge from the transacript.
  ///
  /// It is the caller's responsibility to have properly transcripted all variables prior to
  /// sampling this challenge.
  fn challenge<C: Ciphersuite>(&mut self) -> C::F
  where
    C::F: FromUniformBytes<64>;

  /// Sample a challenge as a byte array.
  ///
  /// It is the caller's responsibility to have properly transcripted all variables prior to
  /// sampling this challenge.
  fn challenge_bytes(&mut self) -> [u8; 64];
}
impl Transcript for ProverTranscript {
  fn challenge<C: Ciphersuite>(&mut self) -> C::F
  where
    C::F: FromUniformBytes<64>,
  {
    self.challenge::<C>()
  }
  fn challenge_bytes(&mut self) -> [u8; 64] {
    self.challenge_bytes()
  }
}
impl Transcript for VerifierTranscript<'_> {
  fn challenge<C: Ciphersuite>(&mut self) -> C::F
  where
    C::F: FromUniformBytes<64>,
  {
    self.challenge::<C>()
  }
  fn challenge_bytes(&mut self) -> [u8; 64] {
    self.challenge_bytes()
  }
}

/// The witness for the satisfaction of this circuit.
// Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md. `aL` and `aR` never leave an unwiped copy
// behind: `Circuit::prove_sized` sizes them once, and if either still has to grow, the buffer
// it outgrows is wiped. The `Drop` is written out, where upstream derived it, so that tests
// can see it.
#[derive(Clone, PartialEq, Eq, Debug, Zeroize)]
struct ProverData<C: Ciphersuite> {
  aL: Vec<C::F>,
  aR: Vec<C::F>,
  C: Vec<PedersenVectorCommitment<C>>,
  V: Vec<PedersenCommitment<C>>,
  // The capacity `aL` and `aR` were made with by `prove_sized`, or 0. Not a secret.
  #[zeroize(skip)]
  sized: usize,
}

impl<C: Ciphersuite> ProverData<C> {
  // If `aL` and `aR` are still the buffers `prove_sized` made
  #[cfg(feature = "tests")]
  fn never_moved(&self) -> bool {
    (self.sized != 0) && (self.aL.capacity() == self.sized) && (self.aR.capacity() == self.sized)
  }
}

impl<C: Ciphersuite> Drop for ProverData<C> {
  fn drop(&mut self) {
    // If the witness was handed to the statement, `Circuit::statement` reported it
    #[cfg(feature = "tests")]
    let (held, never_moved) = (self.aL.capacity() != 0, self.never_moved());
    self.zeroize();
    #[cfg(feature = "tests")]
    if held && (self.sized != 0) {
      generalized_bulletproofs::tests::shear_r07_probe::wiped(
        "circuit witness",
        never_moved && self.aL.is_empty() && self.aR.is_empty(),
      );
    }
  }
}
impl<C: Ciphersuite> ZeroizeOnDrop for ProverData<C> {}

/// Push onto a list of witness values. If the list is full, it is copied into a list of twice
/// the size and the outgrown buffer is wiped, where `Vec::push` would free it as it is.
fn push_wiping<F: Zeroize + Copy>(list: &mut Vec<F>, value: F) {
  if list.len() == list.capacity() {
    let mut grown = Vec::with_capacity((2 * list.capacity()).max(4));
    grown.extend_from_slice(list);
    list.zeroize();
    #[cfg(feature = "tests")]
    generalized_bulletproofs::tests::shear_r07_probe::wiped(
      "circuit witness grown",
      list.is_empty(),
    );
    *list = grown;
  }
  list.push(value);
}

/// A struct representing a circuit.
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Circuit<C: Ciphersuite> {
  muls: usize,
  // A series of linear combinations which must evaluate to 0.
  constraints: Vec<LinComb<C::F>>,
  prover: Option<ProverData<C>>,
}

impl<C: Ciphersuite> Circuit<C> {
  /// Returns the amount of multiplications used by this circuit.
  pub fn muls(&self) -> usize {
    self.muls
  }

  /// Create an instance to prove satisfaction of a circuit with.
  #[allow(clippy::type_complexity)]
  pub fn prove(
    vector_commitments: Vec<PedersenVectorCommitment<C>>,
    commitments: Vec<PedersenCommitment<C>>,
  ) -> Self {
    Self {
      muls: 0,
      constraints: vec![],
      prover: Some(ProverData {
        aL: vec![],
        aR: vec![],
        C: vector_commitments,
        V: commitments,
        sized: 0,
      }),
    }
  }

  /// Create an instance to prove satisfaction of a circuit with, which will use at most `muls`
  /// multiplications.
  ///
  /// Shear patch (R07, PA P2-1). This is not part of upstream monero-oxide. It is recorded in
  /// `SHEAR_PATCHES.md` at the root of the vendored tree and must be re-applied on every repin.
  ///
  /// `aL` and `aR` are sized for `muls` multiplications here, so they do not move while the
  /// circuit is built. More multiplications than `muls` are still accepted.
  #[allow(clippy::type_complexity)]
  pub fn prove_sized(
    vector_commitments: Vec<PedersenVectorCommitment<C>>,
    commitments: Vec<PedersenCommitment<C>>,
    muls: usize,
  ) -> Self {
    let aL = Vec::with_capacity(muls);
    let aR = Vec::with_capacity(muls);
    let sized = aL.capacity();
    Self {
      muls: 0,
      constraints: vec![],
      prover: Some(ProverData { aL, aR, C: vector_commitments, V: commitments, sized }),
    }
  }

  /// Create an instance to verify a proof with.
  pub fn verify() -> Self {
    Self { muls: 0, constraints: vec![], prover: None }
  }

  /// Evaluate a linear combination.
  ///
  /// Yields WL aL + WR aR + WO aO + WCG CG + WV V + c.
  ///
  /// May panic if the linear combination references non-existent terms.
  ///
  /// Returns None if not a prover.
  pub fn eval(&self, lincomb: &LinComb<C::F>) -> Option<C::F> {
    self.prover.as_ref().map(|prover| {
      let mut res = lincomb.c();
      for (index, weight) in lincomb.WL() {
        res += prover.aL[*index] * weight;
      }
      for (index, weight) in lincomb.WR() {
        res += prover.aR[*index] * weight;
      }
      for (index, weight) in lincomb.WO() {
        res += prover.aL[*index] * prover.aR[*index] * weight;
      }
      for (i, C) in prover.C.iter().enumerate() {
        for (j, weight) in lincomb.WCG().get(&i).into_iter().flat_map(|values| values.iter()) {
          res += C.g_values[*j] * weight;
        }
      }
      for (index, weight) in lincomb.WV() {
        res += prover.V[*index].value * weight;
      }
      res
    })
  }

  /// Multiply two values, optionally constrained, returning the constrainable left/right/out
  /// terms.
  ///
  /// May panic if any linear combinations reference non-existent terms or if the witness isn't
  /// provided when proving/is provided when verifying.
  #[allow(clippy::many_single_char_names)]
  pub fn mul(
    &mut self,
    a: Option<LinComb<C::F>>,
    b: Option<LinComb<C::F>>,
    witness: Option<(C::F, C::F)>,
  ) -> (Variable, Variable, Variable) {
    let l = Variable::aL(self.muls);
    let r = Variable::aR(self.muls);
    let o = Variable::aO(self.muls);
    self.muls += 1;

    debug_assert_eq!(self.prover.is_some(), witness.is_some());
    if let Some(witness) = witness {
      let prover = self.prover.as_mut().unwrap();
      // Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md
      push_wiping(&mut prover.aL, witness.0);
      push_wiping(&mut prover.aR, witness.1);
    }

    if let Some(a) = a {
      self.constrain_equal_to_zero(a.term(-C::F::ONE, l));
    }
    if let Some(b) = b {
      self.constrain_equal_to_zero(b.term(-C::F::ONE, r));
    }

    (l, r, o)
  }

  /// Constrain a linear combination to be equal to 0.
  ///
  /// May panic if the linear combination references non-existent terms.
  pub fn constrain_equal_to_zero(&mut self, lincomb: LinComb<C::F>) {
    self.constraints.push(lincomb);
  }

  /// Constrain to zero every term of every vector commitment which no constraint references.
  ///
  /// Shear patch (R07, PA9-01). This is not part of upstream monero-oxide. It is recorded in
  /// `SHEAR_PATCHES.md` at the root of the vendored tree and must be re-applied on every repin.
  ///
  /// A proof only binds the terms of a vector commitment which a constraint references. A prover
  /// may otherwise place any value on any other `g` (bold) generator of the commitment. For each
  /// vector commitment `i` in `0 .. vector_commitments` and each index `j` in `0 .. len`, this
  /// checks whether a constraint already present has a non-zero weight for
  /// `Variable::CG { commitment: i, index: j }`. A constraint's weight for a term is the sum of
  /// every weight it lists for that term, the same sum the proof uses. For each term with no such
  /// constraint, this appends the constraint that the term equals zero.
  ///
  /// `len` MUST be the amount of `g` (bold) generators the statement is built with. This MUST be
  /// called after every other constraint was added, by the prover and by the verifier alike. The
  /// result only depends on the constraints present, so both build the same statement. Calling
  /// this a second time appends nothing.
  ///
  /// This does not constrain terms on the `h` (bold) generators. No constraint can.
  ///
  /// Returns the amount of constraints appended.
  pub fn constrain_unreferenced_vector_terms(
    &mut self,
    vector_commitments: usize,
    len: usize,
  ) -> usize {
    let mut referenced = vec![vec![false; len]; vector_commitments];
    {
      // The summed weight per index, for one constraint and one commitment at a time
      let mut sums = vec![C::F::ZERO; len];
      for constraint in &self.constraints {
        for (i, weights) in constraint.WCG() {
          // Terms outside of the statement are rejected when the statement is built
          let Some(marks) = referenced.get_mut(*i) else { continue };
          for (j, weight) in weights {
            if let Some(sum) = sums.get_mut(*j) {
              *sum += weight;
            }
          }
          for (j, _) in weights {
            if let Some(sum) = sums.get_mut(*j) {
              if !bool::from(sum.is_zero()) {
                marks[*j] = true;
              }
              *sum = C::F::ZERO;
            }
          }
        }
      }
    }

    let mut appended = 0;
    for (i, referenced) in referenced.iter().enumerate() {
      for (j, referenced) in referenced.iter().enumerate() {
        if !*referenced {
          self
            .constraints
            .push(LinComb::empty().term(C::F::ONE, Variable::CG { commitment: i, index: j }));
          appended += 1;
        }
      }
    }
    appended
  }
}

impl<C: Ciphersuite> Circuit<C>
where
  C::F: FromUniformBytes<64>,
{
  /// Obtain the statement for this circuit.
  ///
  /// If configured as the prover, the witness to use is also returned if one was successfully
  /// constructed.
  #[allow(clippy::type_complexity)]
  pub fn statement(
    self,
    generators: ProofGenerators<'_, C>,
    commitments: Commitments<C>,
  ) -> Result<
    (ArithmeticCircuitStatement<'_, C>, Option<ArithmeticCircuitWitness<C>>),
    AcStatementError,
  > {
    let statement = ArithmeticCircuitStatement::new(generators, self.constraints, commitments)?;

    let witness = self.prover.and_then(|mut prover| {
      // We can't deconstruct the witness as it implements Drop (per ZeroizeOnDrop)
      // Accordingly, we take the values within it and move forward with those
      // Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md. From here the witness is
      // `ArithmeticCircuitWitness`, which wipes itself when dropped. Tests are told if the two
      // lists are still the ones `prove_sized` made.
      #[cfg(feature = "tests")]
      if prover.sized != 0 {
        generalized_bulletproofs::tests::shear_r07_probe::wiped(
          "circuit witness",
          prover.never_moved(),
        );
      }
      let mut aL = vec![];
      core::mem::swap(&mut prover.aL, &mut aL);
      let mut aR = vec![];
      core::mem::swap(&mut prover.aR, &mut aR);
      let mut C = vec![];
      core::mem::swap(&mut prover.C, &mut C);
      let mut V = vec![];
      core::mem::swap(&mut prover.V, &mut V);
      ArithmeticCircuitWitness::new(aL, aR, C, V)
    });

    Ok((statement, witness))
  }
}
