//! Shear tests for the R07 patch (PA9-01). This file is not part of upstream monero-oxide.
//! See `SHEAR_PATCHES.md` at the root of the vendored tree.
//!
//! The statement here is small on purpose: one vector commitment over four generators, and
//! constraints which each fix one coordinate to a value. It is an arithmetic-statement test, not
//! an attack on a chain.

use rand_core::OsRng;

use ciphersuite::{group::ff::Field, Ciphersuite};
use helioselene::Selene;

use generalized_bulletproofs::{
  Generators, PedersenVectorCommitment,
  transcript::{Transcript as ProverTranscript, VerifierTranscript},
  tests::insecure_test_generators,
};
use generalized_bulletproofs_circuit_abstraction::Circuit as UnderlyingCircuit;

use crate::{Circuit, Variable, LinComb};

type F = <Selene as Ciphersuite>::F;

const ROWS: usize = 4;

/// Who builds the proof.
enum Prover {
  /// The circuit abstraction on its own, so only the listed constraints.
  Underlying,
  /// The FCMP circuit wrapper, so the same statement the verifier builds.
  Wrapper,
}

fn lincombs(constraints: &[(usize, F)]) -> Vec<LinComb<F>> {
  constraints
    .iter()
    .map(|(index, value)| {
      LinComb::empty()
        .term(F::ONE, Variable::CG { commitment: 0, index: *index })
        .constant(-*value)
    })
    .collect()
}

/// Commit to `g_values`, prove that each `(index, value)` in `constraints` holds, and say if the
/// verifier, which always goes through the FCMP circuit wrapper, accepts.
fn accepted(prover: Prover, g_values: Vec<F>, constraints: &[(usize, F)]) -> bool {
  let generators = insecure_test_generators::<_, Selene>(&mut OsRng, ROWS).unwrap();

  let opening = PedersenVectorCommitment::<Selene> { g_values, mask: F::random(&mut OsRng) };
  let commitment = opening.commit(generators.g_bold_slice(), generators.h()).unwrap();

  let mut transcript = ProverTranscript::new([0; 32]);
  let commitments = transcript.write_commitments::<Selene>(vec![commitment], vec![]);
  let proved = match prover {
    Prover::Underlying => {
      let mut circuit = UnderlyingCircuit::<Selene>::prove(vec![opening], vec![]);
      for lincomb in lincombs(constraints) {
        circuit.constrain_equal_to_zero(lincomb);
      }
      let (statement, witness) =
        circuit.statement(generators.reduce(ROWS).unwrap(), commitments).unwrap();
      statement.prove(&mut OsRng, &mut transcript, witness.unwrap())
    }
    Prover::Wrapper => {
      let mut circuit = Circuit::<Selene>::prove(vec![opening], ROWS);
      for lincomb in lincombs(constraints) {
        circuit.constrain_equal_to_zero(lincomb);
      }
      let (statement, witness) = circuit.statement(&generators, ROWS, commitments).unwrap();
      statement.prove(&mut OsRng, &mut transcript, witness.unwrap())
    }
  };
  // A debug build checks the witness against the statement and refuses to prove. A release build
  // writes the proof, and the verifier below decides.
  if proved.is_err() {
    return false;
  }
  let proof = transcript.complete();

  let mut transcript = VerifierTranscript::new([0; 32], &proof);
  let commitments = transcript.read_commitments::<Selene>(1, 0).unwrap();
  let mut circuit = Circuit::<Selene>::verify();
  for lincomb in lincombs(constraints) {
    circuit.constrain_equal_to_zero(lincomb);
  }
  let (statement, _witness) = circuit.statement(&generators, ROWS, commitments).unwrap();
  let mut verifier = Generators::<Selene>::batch_verifier();
  if statement.verify(&mut OsRng, &mut verifier, &mut transcript).is_err() {
    return false;
  }
  generators.verify(verifier)
}

// The constraint names coordinate 0 only. The prover puts a value on coordinate 1.

#[test]
fn nonzero_unreferenced_coordinate_from_the_underlying_prover_is_rejected() {
  let v0 = F::random(&mut OsRng);
  assert!(!accepted(Prover::Underlying, vec![v0, F::from(7u64)], &[(0, v0)]));
}

#[test]
fn nonzero_unreferenced_coordinate_from_a_prover_with_the_same_statement_is_rejected() {
  let v0 = F::random(&mut OsRng);
  assert!(!accepted(Prover::Wrapper, vec![v0, F::from(7u64)], &[(0, v0)]));
}

#[test]
fn nonzero_last_coordinate_is_rejected() {
  let v0 = F::random(&mut OsRng);
  let g_values = vec![v0, F::ZERO, F::ZERO, F::ONE];
  assert!(!accepted(Prover::Wrapper, g_values, &[(0, v0)]));
}

// The patch changes the statement, so a proof for the statement without the zero constraints
// stops verifying, even when every unreferenced coordinate is zero.
#[test]
fn proof_for_the_statement_without_the_zero_constraints_is_rejected() {
  let v0 = F::random(&mut OsRng);
  assert!(!accepted(Prover::Underlying, vec![v0], &[(0, v0)]));
  assert!(!accepted(Prover::Underlying, vec![v0, F::ZERO, F::ZERO, F::ZERO], &[(0, v0)]));
}

// Controls. These hold before and after the patch.

#[test]
fn zero_tail_verifies() {
  let v0 = F::random(&mut OsRng);
  assert!(accepted(Prover::Wrapper, vec![v0, F::ZERO, F::ZERO, F::ZERO], &[(0, v0)]));
  // Values past the end of a short vector are zero. The prover does not pad.
  assert!(accepted(Prover::Wrapper, vec![v0], &[(0, v0)]));
}

#[test]
fn referenced_coordinate_is_governed_by_its_own_constraint() {
  let v0 = F::random(&mut OsRng);
  let v1 = F::random(&mut OsRng);
  assert!(accepted(Prover::Wrapper, vec![v0, v1], &[(0, v0), (1, v1)]));
  assert!(!accepted(Prover::Wrapper, vec![v0, v1 + F::ONE], &[(0, v0), (1, v1)]));
  let all = [F::from(3u64), F::from(4u64), F::from(5u64), F::from(6u64)];
  let constraints = [(0, all[0]), (1, all[1]), (2, all[2]), (3, all[3])];
  assert!(accepted(Prover::Wrapper, all.to_vec(), &constraints));
}

// The pass itself, on the circuit abstraction.

fn cg(commitment: usize, index: usize) -> Variable {
  Variable::CG { commitment, index }
}

fn zero_constraint(commitment: usize, index: usize) -> LinComb<F> {
  LinComb::empty().term(F::ONE, cg(commitment, index))
}

#[test]
fn the_pass_appends_one_zero_constraint_per_unreferenced_term_in_order() {
  let mut circuit = UnderlyingCircuit::<Selene>::verify();
  circuit.constrain_equal_to_zero(LinComb::empty().term(F::from(5u64), cg(0, 1)));
  circuit.constrain_equal_to_zero(
    LinComb::empty().term(F::ONE, cg(1, 3)).term(F::ONE, Variable::aL(0)).constant(F::ONE),
  );
  let mut expected = circuit.clone();
  for (commitment, index) in [(0, 0), (0, 2), (0, 3), (1, 0), (1, 1), (1, 2)] {
    expected.constrain_equal_to_zero(zero_constraint(commitment, index));
  }

  let mut twin = circuit.clone();
  assert_eq!(circuit.constrain_unreferenced_vector_terms(2, 4), 6);
  assert_eq!(circuit, expected);
  // The same circuit gives the same statement, and a second pass appends nothing
  assert_eq!(twin.constrain_unreferenced_vector_terms(2, 4), 6);
  assert_eq!(twin, circuit);
  assert_eq!(circuit.constrain_unreferenced_vector_terms(2, 4), 0);
  assert_eq!(circuit, expected);
}

#[test]
fn the_pass_covers_every_term_of_an_empty_circuit() {
  let mut circuit = UnderlyingCircuit::<Selene>::verify();
  assert_eq!(circuit.constrain_unreferenced_vector_terms(3, 8), 24);
  assert_eq!(circuit.constrain_unreferenced_vector_terms(3, 8), 0);
  let mut none = UnderlyingCircuit::<Selene>::verify();
  assert_eq!(none.constrain_unreferenced_vector_terms(0, 8), 0);
  assert_eq!(none, UnderlyingCircuit::<Selene>::verify());
}

#[test]
fn a_zero_weight_is_not_a_reference() {
  let weight = F::from(9u64);

  // A listed weight of zero
  let mut circuit = UnderlyingCircuit::<Selene>::verify();
  circuit.constrain_equal_to_zero(LinComb::empty().term(F::ZERO, cg(0, 2)).term(F::ONE, cg(0, 0)));
  assert_eq!(circuit.constrain_unreferenced_vector_terms(1, 4), 3);

  // Weights for one term which sum to zero within one constraint
  let mut circuit = UnderlyingCircuit::<Selene>::verify();
  circuit.constrain_equal_to_zero(
    LinComb::empty().term(weight, cg(0, 2)).term(-weight, cg(0, 2)).term(F::ONE, cg(0, 0)),
  );
  let mut expected = circuit.clone();
  for index in [1, 2, 3] {
    expected.constrain_equal_to_zero(zero_constraint(0, index));
  }
  assert_eq!(circuit.constrain_unreferenced_vector_terms(1, 4), 3);
  assert_eq!(circuit, expected);

  // Weights for one term which do not sum to zero
  let mut circuit = UnderlyingCircuit::<Selene>::verify();
  circuit.constrain_equal_to_zero(
    LinComb::empty().term(weight, cg(0, 2)).term(weight, cg(0, 2)).term(F::ONE, cg(0, 0)),
  );
  assert_eq!(circuit.constrain_unreferenced_vector_terms(1, 4), 2);

  // Weights which cancel across two constraints still reference the term in each
  let mut circuit = UnderlyingCircuit::<Selene>::verify();
  circuit.constrain_equal_to_zero(LinComb::empty().term(weight, cg(0, 2)));
  circuit.constrain_equal_to_zero(LinComb::empty().term(-weight, cg(0, 2)));
  assert_eq!(circuit.constrain_unreferenced_vector_terms(1, 4), 3);
}

#[test]
fn terms_outside_of_the_statement_are_left_to_the_statement() {
  let mut circuit = UnderlyingCircuit::<Selene>::verify();
  circuit.constrain_equal_to_zero(LinComb::empty().term(F::ONE, cg(5, 0)));
  circuit.constrain_equal_to_zero(LinComb::empty().term(F::ONE, cg(0, 9)));
  assert_eq!(circuit.constrain_unreferenced_vector_terms(1, 4), 4);
}

#[test]
fn too_few_generators_is_still_an_error() {
  let generators = insecure_test_generators::<_, Selene>(&mut OsRng, ROWS).unwrap();
  let mut transcript = VerifierTranscript::new([0; 32], &[]);
  let commitments = transcript.read_commitments::<Selene>(0, 0).unwrap();
  let res = Circuit::<Selene>::verify().statement(&generators, 2 * ROWS, commitments);
  assert!(matches!(res, Err(crate::FcmpError::NotEnoughGenerators)));
}

// The membership proof itself.

mod fcmp {
  use std::io::Write as _;

  use rand_core::OsRng;

  use generic_array::typenum::U;

  use multiexp::multiexp_vartime;
  use ciphersuite::{
    group::{
      ff::{Field, PrimeField},
      Group,
    },
    Ciphersuite,
  };
  use dalek_ff_group::Ed25519;
  use helioselene::{Selene, Helios};
  use ec_divisors::{DivisorCurve, ScalarDecomposition};
  use generalized_bulletproofs::{Generators, tests::insecure_test_generators};

  use crate::{
    *,
    shear_r07_probe::{Record, SKIP, RECORD, LOG, FAIL, take_wipes},
  };

  const LAYERS: usize = 7;

  type EdG = <Ed25519 as Ciphersuite>::G;
  type EdF = <Ed25519 as Ciphersuite>::F;
  type SeleneG = <Selene as Ciphersuite>::G;
  type HeliosG = <Helios as Ciphersuite>::G;

  struct EdBits;
  impl DiscreteLogParameter for EdBits {
    #[allow(clippy::as_conversions)]
    type ScalarBits = U<{ <EdF as PrimeField>::NUM_BITS as usize }>;
  }
  struct SeleneBits;
  impl DiscreteLogParameter for SeleneBits {
    #[allow(clippy::as_conversions)]
    type ScalarBits = U<{ <<Selene as Ciphersuite>::F as PrimeField>::NUM_BITS as usize }>;
  }
  struct HeliosBits;
  impl DiscreteLogParameter for HeliosBits {
    #[allow(clippy::as_conversions)]
    type ScalarBits = U<{ <<Helios as Ciphersuite>::F as PrimeField>::NUM_BITS as usize }>;
  }

  #[derive(Clone)]
  struct Curves;
  impl FcmpCurves for Curves {
    type OC = Ed25519;
    type OcParameters = EdBits;
    type C1 = Selene;
    type C1Parameters = SeleneBits;
    type C2 = Helios;
    type C2Parameters = HeliosBits;
  }

  struct Setup {
    points: [EdG; 4],
    params: FcmpParams<Curves>,
  }

  fn setup(input_limit: usize) -> Setup {
    let points = [(); 4].map(|()| EdG::random(&mut OsRng));
    let params = FcmpParams::<Curves>::new(
      insecure_test_generators::<_, Selene>(&mut OsRng, 2 * input_limit * 256).unwrap(),
      insecure_test_generators::<_, Helios>(&mut OsRng, 2 * input_limit * 128).unwrap(),
      SeleneG::random(&mut OsRng),
      HeliosG::random(&mut OsRng),
      points[0],
      points[1],
      points[2],
      points[3],
    );
    Setup { points, params }
  }

  fn leaf_scalars(leaves: &[Output<EdG>]) -> Vec<<Selene as Ciphersuite>::F> {
    let mut res = vec![];
    for leaf in leaves {
      let O = EdG::to_xy(leaf.O).unwrap();
      let I = EdG::to_xy(leaf.I).unwrap();
      let C = EdG::to_xy(leaf.C).unwrap();
      res.extend([O.0, O.1, I.0, I.1, C.0, C.1]);
    }
    res
  }

  fn hash<C: Ciphersuite>(generators: &Generators<C>, init: C::G, children: &[C::F]) -> C::G {
    let terms =
      children.iter().copied().zip(generators.g_bold_slice().iter().copied()).collect::<Vec<_>>();
    init + multiexp_vartime(&terms)
  }

  /// `inputs` full-width paths of `LAYERS` layers, one per leaf of the same first chunk.
  fn paths(
    params: &FcmpParams<Curves>,
    inputs: usize,
  ) -> (Vec<Path<Curves>>, TreeRoot<Selene, Helios>) {
    let mut leaves = vec![];
    while leaves.len() < LAYER_ONE_LEN {
      leaves.push(
        Output::new(EdG::random(&mut OsRng), EdG::random(&mut OsRng), EdG::random(&mut OsRng))
          .unwrap(),
      );
    }

    let mut selene_hash =
      Some(hash(&params.curve_1_generators, params.curve_1_hash_init, &leaf_scalars(&leaves)));
    let mut helios_hash = None;
    let mut curve_2_layers = vec![];
    let mut curve_1_layers = vec![];
    while (1 + curve_1_layers.len() + curve_2_layers.len()) < LAYERS {
      if let Some(child) = selene_hash.take() {
        let mut layer = vec![SeleneG::to_xy(child).unwrap().0];
        while layer.len() < LAYER_TWO_LEN {
          layer.push(<Helios as Ciphersuite>::F::random(&mut OsRng));
        }
        helios_hash = Some(hash(&params.curve_2_generators, params.curve_2_hash_init, &layer));
        curve_2_layers.push(layer);
      } else {
        let mut layer = vec![HeliosG::to_xy(helios_hash.take().unwrap()).unwrap().0];
        while layer.len() < LAYER_ONE_LEN {
          layer.push(<Selene as Ciphersuite>::F::random(&mut OsRng));
        }
        selene_hash = Some(hash(&params.curve_1_generators, params.curve_1_hash_init, &layer));
        curve_1_layers.push(layer);
      }
    }
    let root = match (selene_hash, helios_hash) {
      (Some(root), None) => TreeRoot::C1(root),
      (None, Some(root)) => TreeRoot::C2(root),
      _ => unreachable!(),
    };

    let paths = (0 .. inputs)
      .map(|i| Path {
        output: leaves[i],
        leaves: leaves.clone(),
        curve_2_layers: curve_2_layers.clone(),
        curve_1_layers: curve_1_layers.clone(),
      })
      .collect();
    (paths, root)
  }

  #[allow(clippy::type_complexity)]
  fn blinded(
    setup: &Setup,
    paths: Vec<Path<Curves>>,
  ) -> (Vec<Input<<Selene as Ciphersuite>::F>>, BranchesWithBlinds<Curves>) {
    let [G, T, U, V] = setup.points;
    let scalar = || ScalarDecomposition::new(EdF::random(&mut OsRng)).unwrap();
    let mut output_blinds = vec![];
    let mut inputs = vec![];
    for path in &paths {
      let blinds = OutputBlinds::new(
        OBlind::new(T, scalar()),
        IBlind::new(U, V, scalar()),
        IBlindBlind::new(T, scalar()),
        CBlind::new(G, scalar()),
      );
      inputs.push(blinds.blind(&path.output).unwrap());
      output_blinds.push(blinds);
    }
    let branches = Branches::new(paths).unwrap();
    let mut branches_1_blinds = vec![];
    for _ in 0 .. branches.necessary_c1_blinds() {
      branches_1_blinds.push(BranchBlind::<SeleneG>::new(
        setup.params.curve_1_generators.h(),
        ScalarDecomposition::new(<Selene as Ciphersuite>::F::random(&mut OsRng)).unwrap(),
      ));
    }
    let mut branches_2_blinds = vec![];
    for _ in 0 .. branches.necessary_c2_blinds() {
      branches_2_blinds.push(BranchBlind::<HeliosG>::new(
        setup.params.curve_2_generators.h(),
        ScalarDecomposition::new(<Helios as Ciphersuite>::F::random(&mut OsRng)).unwrap(),
      ));
    }
    (inputs, branches.blind(output_blinds, branches_1_blinds, branches_2_blinds).unwrap())
  }

  fn verifies(
    setup: &Setup,
    proof: &Fcmp<Curves>,
    root: TreeRoot<Selene, Helios>,
    inputs: &[Input<<Selene as Ciphersuite>::F>],
  ) -> bool {
    let mut verifier_1 = Generators::batch_verifier();
    let mut verifier_2 = Generators::batch_verifier();
    if proof
      .verify(&mut OsRng, &mut verifier_1, &mut verifier_2, &setup.params, root, LAYERS, inputs)
      .is_err()
    {
      return false;
    }
    setup.params.curve_1_generators.verify(verifier_1) &&
      setup.params.curve_2_generators.verify(verifier_2)
  }

  fn take_log() -> Vec<Record> {
    LOG.with(|log| core::mem::take(&mut *log.borrow_mut()))
  }

  fn without_the_pass<T>(f: impl FnOnce() -> T) -> T {
    SKIP.with(|skip| skip.set(true));
    let res = f();
    SKIP.with(|skip| skip.set(false));
    res
  }

  fn recorded<T>(f: impl FnOnce() -> T) -> (T, Vec<Record>) {
    take_log();
    RECORD.with(|record| record.set(true));
    let res = f();
    RECORD.with(|record| record.set(false));
    (res, take_log())
  }

  fn median(times: &mut [u128]) -> u128 {
    times.sort_unstable();
    times[times.len() / 2]
  }

  // For every input count consensus allows, at seven layers: after the pass no term of any vector
  // commitment on either curve is left without a constraint, the prover and the verifier build
  // the same statements, the honest proof verifies, and its length is unchanged.
  #[test]
  fn every_g_coordinate_is_constrained_for_1_to_8_inputs() {
    let setup = setup(8);
    for inputs in 1 ..= 8usize {
      let (paths, root) = paths(&setup.params, inputs);
      let (input_tuples, blinded) = blinded(&setup, paths);

      let (proof, prover_log) =
        recorded(|| Fcmp::prove(&mut OsRng, &setup.params, blinded).unwrap());

      let mut buf = vec![];
      proof.write(&mut buf).unwrap();
      assert_eq!(buf.len(), Fcmp::<Curves>::proof_size(inputs, LAYERS));

      let (verified, verifier_log) = recorded(|| verifies(&setup, &proof, root, &input_tuples));
      assert!(verified);
      assert_eq!(prover_log, verifier_log, "prover and verifier built different statements");

      let (c1_len, c2_len) = Fcmp::<Curves>::ipa_rows(inputs, LAYERS);
      assert_eq!(verifier_log.len(), 2);
      assert_eq!(verifier_log[0].len, c1_len);
      assert_eq!(verifier_log[1].len, c2_len);
      for record in &verifier_log {
        assert_eq!(record.unreferenced_after, 0, "{inputs} inputs: {record:?}");
        assert!(record.repeatable, "{inputs} inputs: {record:?}");
        assert!(record.appended < (record.vector_commitments * record.len));
      }

      // Written to stderr directly so the test harness does not swallow the line
      writeln!(
        std::io::stderr(),
        "R07-COUNT inputs={inputs} proof_len={} c1: commitments={} len={} appended={} c2: \
         commitments={} len={} appended={}",
        buf.len(),
        verifier_log[0].vector_commitments,
        verifier_log[0].len,
        verifier_log[0].appended,
        verifier_log[1].vector_commitments,
        verifier_log[1].len,
        verifier_log[1].appended,
      )
      .unwrap();
    }
  }

  // Prints the prove and verify times with the pass and without it (the statement before the
  // patch), in one process and in turn. Nothing is recorded while a time is taken.
  #[test]
  fn times_with_and_without_the_pass() {
    let setup = setup(8);
    for inputs in [1usize, 2, 4, 8] {
      let (paths, root) = paths(&setup.params, inputs);
      let (mut new_prove, mut old_prove) = (vec![], vec![]);
      let (mut new_verify, mut old_verify) = (vec![], vec![]);
      for _ in 0 .. 3 {
        let (new_inputs, new_blinded) = blinded(&setup, paths.clone());
        let start = std::time::Instant::now();
        let new_proof = Fcmp::prove(&mut OsRng, &setup.params, new_blinded).unwrap();
        new_prove.push(start.elapsed().as_micros());

        let (old_inputs, old_blinded) = blinded(&setup, paths.clone());
        let start = std::time::Instant::now();
        let old_proof =
          without_the_pass(|| Fcmp::prove(&mut OsRng, &setup.params, old_blinded)).unwrap();
        old_prove.push(start.elapsed().as_micros());

        for _ in 0 .. 7 {
          let start = std::time::Instant::now();
          let ok = verifies(&setup, &new_proof, root, &new_inputs);
          new_verify.push(start.elapsed().as_micros());
          assert!(ok);

          let start = std::time::Instant::now();
          let ok = without_the_pass(|| verifies(&setup, &old_proof, root, &old_inputs));
          old_verify.push(start.elapsed().as_micros());
          assert!(ok);
        }
      }
      writeln!(
        std::io::stderr(),
        "R07-AB inputs={inputs} prove_us: without={} with={} verify_us: without={} with={} \
         (medians of 3 proves and 21 verifies)",
        median(&mut old_prove),
        median(&mut new_prove),
        median(&mut old_verify),
        median(&mut new_verify),
      )
      .unwrap();
    }
  }

  // PA9-02 and PA P2-1. The heap buffers named below, which hold witness values, blinds or
  // masks while a proof is made, are each sized once and wiped: when the prove returns, and
  // when it fails at the first statement. This is not a claim about all memory. Values in
  // stack frames, inside `multiexp`, and the temporaries `ec-divisors` uses while a blind is
  // made are not wiped; `SHEAR_PATCHES.md` lists what is and is not.
  #[test]
  fn proving_temporaries_are_wiped_on_return_and_on_error() {
    let setup = setup(2);
    let inputs = 2;
    for fail in [false, true] {
      let (paths, _root) = paths(&setup.params, inputs);
      // The log covers `Branches::new` and `Branches::blind` as well as the prove
      take_wipes();
      let (_input_tuples, blinded) = blinded(&setup, paths);
      let blinds = blinded.branches_1_blinds.len() + blinded.branches_2_blinds.len();
      assert_eq!(blinds, inputs * 6);

      FAIL.with(|flag| flag.set(fail));
      let res = Fcmp::prove(&mut OsRng, &setup.params, blinded);
      assert_eq!(res.is_err(), fail);
      let wipes = take_wipes();
      let count = |name: &str| wipes.iter().filter(|(wiped, _)| *wiped == name).count();

      // One term list per vector commitment: 22 on the first curve and 18 on the second
      assert_eq!(count("tape.commit"), 22 + 18, "fail={fail}");
      // One list of commitment blinds per curve
      assert_eq!(count("commitment blinds"), 2, "fail={fail}");
      // Every blind handed to the prover: five points per input (o, i on U, i on V, i's blind,
      // c) and one per branch blind. Copies made while transcripting them are wiped too.
      assert!(count("blind point") >= (inputs * 5) + blinds, "fail={fail}: {}", count("blind point"));

      // PA P2-1. The other buffers on the prove path which hold witness values or blinds. The
      // amounts follow the layout `Fcmp::proof_size` uses.
      let (c1_len, c2_len) = Fcmp::<Curves>::ipa_rows(inputs, LAYERS);
      let c1_branches = (inputs * (LAYERS / 2)) + (LAYERS % 2);
      let c2_branches = (inputs * ((LAYERS / 2) - (1 - (LAYERS % 2)))) + (1 - (LAYERS % 2));
      // Claimed points (a discrete log and a divisor, two words each) on each curve
      let c1_points = (inputs * 4) + (inputs * ((LAYERS - 1) / 2));
      let c2_points = inputs * (LAYERS / 2);
      // Every word written to a vector commitment: whole branch commitments, then two words per
      // discrete log and per divisor. Each input has one divisor without a discrete log.
      let words = (c1_branches * (c1_len / 128)) +
        (c2_branches * (c2_len / 128)) +
        (4 * (c1_points + c2_points)) +
        (2 * inputs);
      // The statement of the first curve fails when `fail`, so nothing in
      // `generalized-bulletproofs` ran
      let proofs = if fail { 0 } else { 2 };
      let expected = [
        // Each word is copied into a commitment sized once, which never moves
        ("tape.append", words),
        // The padded copy of each branch
        ("tape.branch", c1_branches + c2_branches),
        // The two words of each discrete log, with the coordinates carried in its padding
        ("tape.dlog", c1_points + c2_points),
        // The two words of each divisor
        ("tape.divisor", c1_points + c2_points + inputs),
        // The outputs and the paths handed to the prover
        ("prover input", 1),
        // `aL` and `aR` of each circuit, sized once
        ("circuit witness", 2),
        // In the arithmetic circuit proof: the coefficients of the `l`, `r` and `t`
        // polynomials, the masks of the `t` commitments, and `alpha`, `beta`, `rho`
        ("gbp l", proofs),
        ("gbp r", proofs),
        ("gbp t", proofs),
        ("gbp tau", 3 * proofs),
        ("gbp alpha beta rho", proofs),
        // PA round 2, P3-1. The wipes which reported to no test.
        // The coordinates of O, I, `i_blind V` and C carried in the padding of a discrete log
        ("tape.padding", c1_points + c2_points),
        // The paths `Branches::new` was given, once it has taken their branches
        ("prover paths", 1),
        // The list of output blinds `Branches::blind` was given
        ("blind lists", 1),
        // The `Branches` that `blind` consumed
        ("branches", 1),
        // The prover's copy of the root's blind
        ("root blind", 1),
        // PA round 3, R3-1. The outputs proven for, in the prover's input: `prover input`
        // above only says that the leaves and the layers were left empty
        ("prover outputs", 1),
      ];
      let mut missing = expected
        .iter()
        .filter(|(name, amount)| count(name) != *amount)
        .map(|(name, amount)| format!("{name}: {} of {amount} wiped", count(name)))
        .collect::<Vec<_>>();
      // Every report says its buffer was left clean. A wipe which is dropped while its report
      // stays is named here.
      let mut unclean =
        wipes.iter().filter(|(_, clean)| !*clean).map(|(name, _)| *name).collect::<Vec<_>>();
      unclean.sort_unstable();
      unclean.dedup();
      missing.extend(unclean.into_iter().map(|name| format!("{name}: not clean")));
      assert!(missing.is_empty(), "fail={fail}: unwiped or moved buffers: {missing:#?}");
    }
  }

  // PA round 3, R3-2. `Branches::new` refuses paths which do not share a root. On that exit the
  // refused path and those after it still hold their leaves and their layers, and all of it
  // is wiped: the paths, and the `Branches` which was being made. On success the leaves and
  // layers have been taken out of the paths, so only this case shows those wipes.
  #[test]
  fn refused_paths_are_wiped() {
    let setup = setup(2);
    let (mut paths, _root) = paths(&setup.params, 2);
    // Seven layers: the root is the last branch on the first curve
    paths[1].curve_1_layers.last_mut().unwrap()[1] += <Selene as Ciphersuite>::F::ONE;
    take_wipes();
    assert!(Branches::new(paths).is_none());
    assert_eq!(take_wipes(), vec![("branches", true), ("prover paths", true)]);
  }

  // PA round 3. With two inputs a list which grows from empty ends with no room to spare, as
  // one made at its size does, so two inputs do not show that the results of `Branches::new`
  // and `Branches::blind` are sized once. Three do: a grown list has room for a fourth.
  #[test]
  fn the_results_for_three_inputs_are_sized_once_and_the_lists_wiped() {
    let setup = setup(2);
    let (paths, _root) = paths(&setup.params, 3);
    take_wipes();
    let (_input_tuples, blinded) = blinded(&setup, paths);
    assert_eq!(blinded.per_input.len(), 3);
    let wipes = take_wipes();
    for name in ["prover paths", "blind lists", "branches"] {
      let reports = wipes.iter().filter(|(wiped, _)| *wiped == name).collect::<Vec<_>>();
      assert_eq!(reports, vec![&(name, true)], "{name}");
    }
  }

  // PA round 2, P3-1. A path along the edge of the tree has short branches, which the prover
  // pads. Each padded copy is made at its full length, so it never moves, and is wiped once
  // it is on the tape. The paths of the other tests are full, where padding does nothing.
  #[test]
  fn short_branches_are_padded_in_one_sized_copy_and_wiped() {
    let setup = setup(1);
    let (mut paths, _root) = paths(&setup.params, 1);
    for path in &mut paths {
      path.leaves.truncate(30);
      path.curve_1_layers[0].truncate(30);
      path.curve_2_layers[0].truncate(10);
    }
    let (_input_tuples, blinded) = blinded(&setup, paths);
    let (c1_len, c2_len) = Fcmp::<Curves>::ipa_rows(1, LAYERS);
    let mut c1_tape = crate::tape::VectorCommitmentTape::<<Selene as Ciphersuite>::F> {
      commitment_len: c1_len,
      current_j_offset: 0,
      commitments: vec![],
      branch_lengths: vec![],
    };
    let mut c2_tape = crate::tape::VectorCommitmentTape::<<Helios as Ciphersuite>::F> {
      commitment_len: c2_len,
      current_j_offset: 0,
      commitments: vec![],
      branch_lengths: vec![],
    };
    take_wipes();
    blinded.transcript_branches(&mut c1_tape, &mut c2_tape);
    let wipes = take_wipes();
    let branches = wipes.iter().filter(|(name, _)| *name == "tape.branch").collect::<Vec<_>>();
    // Six branches below the root, and the root
    assert_eq!(branches.len(), LAYERS);
    assert!(wipes.iter().all(|(_, clean)| *clean), "{branches:?}");
  }

  // PA round 2, P3-1. Paths which are never blinded: `Branches::new` wipes the list it was
  // given, and the `Branches` it made wipes itself when dropped.
  #[test]
  fn unused_branches_are_wiped_when_dropped() {
    let setup = setup(2);
    let (paths, _root) = paths(&setup.params, 2);
    take_wipes();
    drop(Branches::new(paths).unwrap());
    assert_eq!(take_wipes(), vec![("prover paths", true), ("branches", true)]);
  }

  // PA round 2, P3-1. A circuit which uses more multiplications than it was sized for: each of
  // `aL` and `aR` outgrows its buffer once, and the outgrown buffer is wiped.
  #[test]
  fn an_outgrown_witness_list_is_wiped() {
    use generalized_bulletproofs_circuit_abstraction::Circuit as UnderlyingCircuit;
    type F = <Selene as Ciphersuite>::F;

    take_wipes();
    let mut circuit = UnderlyingCircuit::<Selene>::prove_sized(vec![], vec![], 1);
    for i in 1 ..= 3u64 {
      circuit.mul(None, None, Some((F::from(i), F::from(i + 1))));
    }
    let grown = take_wipes();
    assert_eq!(grown, vec![("circuit witness grown", true), ("circuit witness grown", true)]);
    drop(circuit);
    // They did move, which the circuit says when it is dropped
    assert_eq!(take_wipes(), vec![("circuit witness", false)]);
  }

  // PA round 2, P3-1. A witness whose `aL` and `aR` differ in length is refused, and both
  // lists are wiped on that exit.
  #[test]
  fn a_refused_witness_is_wiped() {
    use generalized_bulletproofs::arithmetic_circuit_proof::ArithmeticCircuitWitness;
    type F = <Selene as Ciphersuite>::F;

    take_wipes();
    let refused =
      ArithmeticCircuitWitness::<Selene>::new(vec![F::ONE; 2], vec![F::ONE], vec![], vec![]);
    assert!(refused.is_none());
    assert_eq!(take_wipes(), vec![("gbp witness refused", true)]);
  }

  // The patch changes which proofs are accepted: an honest proof for the statement as it was
  // built before the patch does not verify after it, and the other way around.
  #[test]
  fn a_proof_for_the_statement_before_the_patch_does_not_verify() {
    let setup = setup(2);
    for inputs in [1usize, 2] {
      let (paths, root) = paths(&setup.params, inputs);

      let (input_tuples, old_blinded) = blinded(&setup, paths.clone());
      let old_proof =
        without_the_pass(|| Fcmp::prove(&mut OsRng, &setup.params, old_blinded)).unwrap();
      assert!(take_log().is_empty());
      // It is the proof the code before the patch made and accepted
      assert!(without_the_pass(|| verifies(&setup, &old_proof, root, &input_tuples)));
      assert!(!verifies(&setup, &old_proof, root, &input_tuples));

      let (input_tuples, new_blinded) = blinded(&setup, paths);
      let new_proof = Fcmp::prove(&mut OsRng, &setup.params, new_blinded).unwrap();
      assert!(verifies(&setup, &new_proof, root, &input_tuples));
      assert!(!without_the_pass(|| verifies(&setup, &new_proof, root, &input_tuples)));
      take_log();
    }
  }
}
