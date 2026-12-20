use std_shims::{vec, vec::Vec};

use ciphersuite::{group::ff::FromUniformBytes, Ciphersuite};

use generalized_bulletproofs::{
  PedersenVectorCommitment, Generators,
  transcript::Commitments,
  arithmetic_circuit_proof::{ArithmeticCircuitStatement, ArithmeticCircuitWitness},
};
pub(crate) use generalized_bulletproofs::arithmetic_circuit_proof::{Variable, LinComb};

use generalized_bulletproofs_circuit_abstraction::Circuit as UnderlyingCircuit;
pub(crate) use generalized_bulletproofs_circuit_abstraction::Transcript;

use crate::*;

/// The curves used with the FCMP.
///
/// Every curve is expected to have a 32-byte encoding for scalars and points. Every curve is
/// expected to only use 255 bits to represent scalars. Other bounds asserted at runtime may exist.
pub trait FcmpCurves {
  /// The curve of the leaf elements.
  ///
  /// The amount of bits used to represent scalars must be less than or equal to 253.
  type OC: Ciphersuite;
  /// The Discrete-Log gadget parameters for the curve of the leaf elements.
  type OcParameters: DiscreteLogParameters;

  /// The curve for the first set of branches.
  type C1: Ciphersuite;
  /// The Discrete-Log gadget parameters for the curve of the first set of branches.
  type C1Parameters: DiscreteLogParameters;

  /// The curve for the second set of branches.
  type C2: Ciphersuite;
  /// The Discrete-Log gadget parameters for the curve of the second set of branches.
  type C2Parameters: DiscreteLogParameters;
}

/// Test-only view of the R07 patch (PA9-01), see SHEAR_PATCHES.md. Never part of a build.
#[cfg(test)]
pub(crate) mod shear_r07_probe {
  use std::{
    cell::{Cell, RefCell},
    vec::Vec,
  };

  use ciphersuite::Ciphersuite;

  use super::UnderlyingCircuit;

  /// What one call of `Circuit::statement` did.
  #[derive(Clone, Copy, PartialEq, Eq, Debug)]
  pub(crate) struct Record {
    /// The amount of vector commitments.
    pub(crate) vector_commitments: usize,
    /// The amount of `g` (bold) generators.
    pub(crate) len: usize,
    /// The amount of zero constraints appended.
    pub(crate) appended: usize,
    /// The amount a second pass over the finished circuit would still append.
    pub(crate) unreferenced_after: usize,
    /// If a second copy of the circuit ends up equal after the pass, multiplications unchanged.
    pub(crate) repeatable: bool,
  }

  std::thread_local! {
    /// Build the statement without the zero constraints, as the code before the patch did.
    pub(crate) static SKIP: Cell<bool> = Cell::new(false);
    /// Record every statement built on this thread into `LOG`. Off unless a test asks.
    pub(crate) static RECORD: Cell<bool> = Cell::new(false);
    /// Every statement built on this thread while `RECORD` was set.
    pub(crate) static LOG: RefCell<Vec<Record>> = RefCell::new(Vec::new());
    /// Fail the next statement built on this thread (PA9-02: what a failed prove leaves).
    pub(crate) static FAIL: Cell<bool> = Cell::new(false);
  }

  /// Record the wipe of a proving temporary: its name, and if the buffer was left cleared
  /// without ever having moved. The log is the one in `generalized-bulletproofs`, built only
  /// with its `tests` feature, so that crate and the circuit abstraction can report to it too.
  pub(crate) fn wiped(name: &'static str, clean: bool) {
    generalized_bulletproofs::tests::shear_r07_probe::wiped(name, clean);
  }

  /// Take the log of wipes on this thread.
  pub(crate) fn take_wipes() -> Vec<(&'static str, bool)> {
    generalized_bulletproofs::tests::shear_r07_probe::take()
  }

  pub(crate) fn record<C: Ciphersuite>(
    before: &UnderlyingCircuit<C>,
    after: &UnderlyingCircuit<C>,
    vector_commitments: usize,
    len: usize,
    appended: usize,
  ) {
    let unreferenced_after =
      after.clone().constrain_unreferenced_vector_terms(vector_commitments, len);
    // The pass is deterministic: a second copy of the circuit ends up equal to the first
    let mut again = before.clone();
    let again_appended = again.constrain_unreferenced_vector_terms(vector_commitments, len);
    let repeatable =
      (again_appended == appended) && (&again == after) && (before.muls() == after.muls());
    LOG.with(|log| {
      log.borrow_mut().push(Record {
        vector_commitments,
        len,
        appended,
        unreferenced_after,
        repeatable,
      });
    });
  }
}

/// A struct representing a circuit.
#[derive(Clone, PartialEq, Eq, Debug)]
pub(crate) struct Circuit<C: Ciphersuite>(pub(crate) UnderlyingCircuit<C>);

impl<C: Ciphersuite> Circuit<C> {
  pub(crate) fn muls(&self) -> usize {
    self.0.muls()
  }

  // Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md: this takes the row count, so `aL` and
  // `aR` are sized once and never move while the circuit is built.
  #[allow(clippy::type_complexity)]
  pub(crate) fn prove(commitments: Vec<PedersenVectorCommitment<C>>, rows: usize) -> Self {
    Self(UnderlyingCircuit::prove_sized(commitments, vec![], rows))
  }

  pub(crate) fn verify() -> Self {
    Self(UnderlyingCircuit::verify())
  }

  pub(crate) fn eval(&self, lincomb: &LinComb<C::F>) -> Option<C::F> {
    self.0.eval(lincomb)
  }

  pub(crate) fn mul(
    &mut self,
    a: Option<LinComb<C::F>>,
    b: Option<LinComb<C::F>>,
    witness: Option<(C::F, C::F)>,
  ) -> (Variable, Variable, Variable) {
    self.0.mul(a, b, witness)
  }

  pub(crate) fn constrain_equal_to_zero(&mut self, lincomb: LinComb<C::F>) {
    self.0.constrain_equal_to_zero(lincomb);
  }
}

impl<C: Ciphersuite> Circuit<C>
where
  C::F: FromUniformBytes<64>,
{
  #[allow(clippy::too_many_arguments)]
  pub(crate) fn first_layer<T: Transcript, Parameters: DiscreteLogParameters>(
    &mut self,
    transcript: &mut T,
    curve: &CurveSpec<C::F>,

    T_table: &GeneratorTable<C::F, Parameters>,
    U_table: &GeneratorTable<C::F, Parameters>,
    V_table: &GeneratorTable<C::F, Parameters>,
    G_table: &GeneratorTable<C::F, Parameters>,

    O_tilde: (C::F, C::F),
    o_blind: PointWithDlog<Parameters>,
    O: (Variable, Variable),

    I_tilde: (C::F, C::F),
    i_blind_u: PointWithDlog<Parameters>,
    I: (Variable, Variable),

    R: (C::F, C::F),
    i_blind_v: PointWithDlog<Parameters>,
    i_blind_blind: PointWithDlog<Parameters>,

    C_tilde: (C::F, C::F),
    c_blind: PointWithDlog<Parameters>,
    C: (Variable, Variable),

    branch: Vec<Vec<Variable>>,
  ) {
    let (challenge, challenged_generators) =
      self.discrete_log_challenge(transcript, curve, &[T_table, U_table, V_table, G_table]);
    let mut challenged_generators = challenged_generators.into_iter();
    let challenged_T = challenged_generators.next().unwrap();
    let challenged_U = challenged_generators.next().unwrap();
    let challenged_V = challenged_generators.next().unwrap();
    let challenged_G = challenged_generators.next().unwrap();

    let O = self.on_curve(curve, O);
    let o_blind = self.discrete_log(curve, o_blind, &challenge, &challenged_T);
    self.incomplete_add_pub(O_tilde, o_blind, O);

    // This cannot simply be removed in order to cheat this proof
    // The discrete logarithms we assert equal are actually asserting the variables we use to refer
    // to the discrete logarithms are equal
    // If a dishonest prover removes this assertion and passes two different sets of variables,
    // they'll generate a different circuit
    // An honest verifier will generate the intended circuit (using a consistent set of variables)
    // and still reject such proofs
    // This check only exists for sanity/safety to ensure an honest verifier doesn't mis-call this
    assert_eq!(
      i_blind_u.dlog, i_blind_v.dlog,
      "first layer passed differing variables for the dlog"
    );

    let I = self.on_curve(curve, I);
    let i_blind_u = self.discrete_log(curve, i_blind_u, &challenge, &challenged_U);
    self.incomplete_add_pub(I_tilde, i_blind_u, I);

    let i_blind_v = self.discrete_log(curve, i_blind_v, &challenge, &challenged_V);
    let i_blind_blind = self.discrete_log(curve, i_blind_blind, &challenge, &challenged_T);
    self.incomplete_add_pub(R, i_blind_v, i_blind_blind);

    let C = self.on_curve(curve, C);
    let c_blind = self.discrete_log(curve, c_blind, &challenge, &challenged_G);
    self.incomplete_add_pub(C_tilde, c_blind, C);

    self.tuple_member_of_list(transcript, vec![O.x(), O.y(), I.x(), I.y(), C.x(), C.y()], branch);
  }

  pub(crate) fn additional_layer_discrete_log_challenge<
    T: Transcript,
    Parameters: DiscreteLogParameters,
  >(
    &self,
    transcript: &mut T,
    curve: &CurveSpec<C::F>,
    H_table: &GeneratorTable<C::F, Parameters>,
  ) -> (DiscreteLogChallenge<C::F, Parameters>, ChallengedGenerator<C::F, Parameters>) {
    let (challenge, mut challenged_generator) =
      self.discrete_log_challenge(transcript, curve, &[H_table]);
    (challenge, challenged_generator.remove(0))
  }

  #[allow(clippy::type_complexity)]
  pub(crate) fn additional_layer<Parameters: DiscreteLogParameters>(
    &mut self,
    curve: &CurveSpec<C::F>,
    discrete_log_challenge: &(
      DiscreteLogChallenge<C::F, Parameters>,
      ChallengedGenerator<C::F, Parameters>,
    ),
    blinded_hash: (C::F, C::F),
    blind: PointWithDlog<Parameters>,
    hash: (Variable, Variable),
    branch: Vec<Variable>,
  ) {
    let (challenge, challenged_generator) = discrete_log_challenge;
    let blind = self.discrete_log(curve, blind, challenge, challenged_generator);
    let hash = self.on_curve(curve, hash);
    self.incomplete_add_pub(blinded_hash, blind, hash);
    self.member_of_list(
      &LinComb::from(hash.x()),
      branch.into_iter().map(Into::into).collect::<Vec<_>>(),
    );
  }

  // Shear patch (R07, PA9-01), see SHEAR_PATCHES.md.
  //
  // This takes the full generators and the row count, and reduces them itself, so the proof
  // dimension is known here. Before the statement is built, every term of every vector
  // commitment which no constraint references is constrained to zero. Every statement the
  // prover and the verifier build, on either curve, is built by this function.
  #[allow(clippy::type_complexity)]
  pub(crate) fn statement(
    mut self,
    generators: &Generators<C>,
    rows: usize,
    commitments: Commitments<C>,
  ) -> Result<(ArithmeticCircuitStatement<'_, C>, Option<ArithmeticCircuitWitness<C>>), FcmpError>
  {
    #[cfg(test)]
    if shear_r07_probe::FAIL.with(|fail| fail.replace(false)) {
      Err(FcmpError::NotEnoughGenerators)?;
    }

    let generators = generators.reduce(rows).ok_or(FcmpError::NotEnoughGenerators)?;
    // `reduce` rounds the row count up to a power of two. That is the amount of `g` (bold)
    // generators in `generators`, and so the length of every vector commitment.
    let len = rows.next_power_of_two();
    let vector_commitments = commitments.C().len();

    // The switch only exists in this crate's own tests
    #[cfg(test)]
    let skip = shear_r07_probe::SKIP.with(core::cell::Cell::get);
    #[cfg(not(test))]
    let skip = false;

    if !skip {
      #[cfg(test)]
      let before = shear_r07_probe::RECORD.with(core::cell::Cell::get).then(|| self.0.clone());
      let _appended = self.0.constrain_unreferenced_vector_terms(vector_commitments, len);
      #[cfg(test)]
      if let Some(before) = before {
        shear_r07_probe::record(&before, &self.0, vector_commitments, len, _appended);
      }
    }

    Ok(self.0.statement(generators, commitments)?)
  }
}
