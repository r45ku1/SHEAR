use std_shims::{vec, vec::Vec};

use zeroize::Zeroize;

use ciphersuite::Ciphersuite;

use ec_divisors::DivisorCurve;

use crate::*;

mod blinds;
pub use blinds::*;

/// The path information for a specific leaf in the tree.
///
/// The caller MUST pad the non-leaf branches to the expected layer lengths.
#[derive(Clone)]
pub struct Path<C: FcmpCurves>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  /// The output being proven for.
  pub output: Output<<C::OC as Ciphersuite>::G>,
  /// The leaves along this path.
  pub leaves: Vec<Output<<C::OC as Ciphersuite>::G>>,
  /// The branches on this path proven for with the second curve.
  pub curve_2_layers: Vec<Vec<<C::C2 as Ciphersuite>::F>>,
  /// The branches on this path proven for with the first curve.
  pub curve_1_layers: Vec<Vec<<C::C1 as Ciphersuite>::F>>,
}

/// The branches, except for the root branch.
///
/// We do a multi-input proof where all inputs share a root. Accordingly, we don't need to
/// represent the root for each input. We just need to represent the root for all inputs.
#[derive(Clone)]
pub(crate) struct BranchesWithoutRootBranch<C: FcmpCurves>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  // This is None if the leaves directly feed into the root
  pub(crate) leaves: Option<Vec<Output<<C::OC as Ciphersuite>::G>>>,
  pub(crate) curve_2_layers: Vec<Vec<<C::C2 as Ciphersuite>::F>>,
  pub(crate) curve_1_layers: Vec<Vec<<C::C1 as Ciphersuite>::F>>,
}

/// The root branch.
#[derive(Clone)]
pub(crate) enum RootBranch<C: FcmpCurves>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  Leaves(Vec<Output<<C::OC as Ciphersuite>::G>>),
  C1(Vec<<C::C1 as Ciphersuite>::F>),
  C2(Vec<<C::C2 as Ciphersuite>::F>),
}

/// The branches for a multi-input FCMP proof.
#[derive(Clone)]
pub struct Branches<C: FcmpCurves>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  #[allow(clippy::type_complexity)]
  per_input: Vec<(Output<<C::OC as Ciphersuite>::G>, BranchesWithoutRootBranch<C>)>,
  root: RootBranch<C>,
}

/// The proof data for a specific input.
#[derive(Clone)]
pub(crate) struct InputProofData<C: FcmpCurves>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  /// The output.
  output: Output<<C::OC as Ciphersuite>::G>,
  /// The output blinds.
  output_blinds: OutputBlinds<<C::OC as Ciphersuite>::G>,
  /// The input.
  pub(crate) input: Input<<<C::OC as Ciphersuite>::G as DivisorCurve>::FieldElement>,
  /// The non-root branches for this output in the tree.
  pub(crate) branches: BranchesWithoutRootBranch<C>,
}

/// The blinded branches for a multi-input FCMP proof.
pub struct BranchesWithBlinds<C: FcmpCurves>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  pub(crate) per_input: Vec<InputProofData<C>>,
  pub(crate) root: RootBranch<C>,
  pub(crate) branches_1_blinds: Vec<BranchBlind<<C::C1 as Ciphersuite>::G>>,
  pub(crate) branches_2_blinds: Vec<BranchBlind<<C::C2 as Ciphersuite>::G>>,
}

impl<C: FcmpCurves> Branches<C>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  /// Create a new set of Branches from a set of paths.
  ///
  /// Returns None if the paths don't belong to the same tree.
  // Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md. The paths say which outputs are proven
  // for. Their branches are taken out of the list in place, and whatever the result did not
  // take is wiped before the list is dropped, on success and on `None`. Upstream moved each
  // path out of the list, which left a copy of each output in it, and grew the result by
  // pushes.
  pub fn new(mut paths: Vec<Path<C>>) -> Option<Self> {
    let res = Self::from_paths(&mut paths);
    #[cfg(test)]
    let mut clean = true;
    for path in &mut paths {
      #[cfg(test)]
      let output = path.output;
      path.output.zeroize();
      path.leaves.zeroize();
      wipe_layers(&mut path.curve_1_layers);
      wipe_layers(&mut path.curve_2_layers);
      #[cfg(test)]
      {
        clean &= (path.output != output) && path.leaves.is_empty();
        clean &= path.curve_1_layers.iter().all(Vec::is_empty);
        clean &= path.curve_2_layers.iter().all(Vec::is_empty);
      }
    }
    // The result was sized once: it has no room to spare
    #[cfg(test)]
    {
      clean &= res.as_ref().map_or(true, |res| res.per_input.capacity() == res.per_input.len());
      crate::shear_r07_probe::wiped("prover paths", clean);
    }
    res
  }

  fn from_paths(paths: &mut [Path<C>]) -> Option<Self> {
    let amount = paths.len();
    let (first, paths) = paths.split_first_mut()?;
    let expected_1_layers = first.curve_1_layers.len();
    let expected_2_layers = first.curve_2_layers.len();
    // The leaves produce a branch which is a point on C1
    // Those produce a branch which is a point on C2
    // Those produce a branch which is a point on C1
    // ..
    // Accordingly, after the leaves, we have a branch proved for over C2, meaning the amount of C1
    // branches should always be equal to or one less than the amount of C2 branches
    if expected_2_layers.checked_sub(expected_1_layers)?.saturating_sub(1) != 0 {
      None?;
    }
    // The root is a point on the curve most recently proved with
    // If we only have leaves (so these are empty), C1
    // Else, since curve_2_layers is populated before curve_1_layers, curve_1_layers was last
    let root_is_leaves = first.curve_1_layers.is_empty() && first.curve_2_layers.is_empty();
    let root_is_c1 = expected_2_layers == expected_1_layers;
    let root = if root_is_leaves {
      let mut leaves = vec![];
      core::mem::swap(&mut leaves, &mut first.leaves);
      RootBranch::Leaves(leaves)
    } else if root_is_c1 {
      RootBranch::C1(first.curve_1_layers.pop().unwrap())
    } else {
      RootBranch::C2(first.curve_2_layers.pop().unwrap())
    };

    // Sized once. If a later path is refused, dropping this wipes what it holds.
    let mut res = Branches { per_input: Vec::with_capacity(amount), root };
    let root = &res.root;
    let per_input = &mut res.per_input;
    per_input.push((
      first.output,
      BranchesWithoutRootBranch {
        leaves: (!root_is_leaves).then(|| core::mem::take(&mut first.leaves)),
        curve_1_layers: core::mem::take(&mut first.curve_1_layers),
        curve_2_layers: core::mem::take(&mut first.curve_2_layers),
      },
    ));

    for path in paths {
      // Check the path length is consistent
      if (path.curve_1_layers.len() != expected_1_layers) ||
        (path.curve_2_layers.len() != expected_2_layers)
      {
        None?;
      }

      // Check the root is consistent
      match root {
        RootBranch::Leaves(leaves) => {
          if leaves != &path.leaves {
            None?;
          }
        }
        RootBranch::C1(branch) => {
          if branch != &path.curve_1_layers.pop().unwrap() {
            None?;
          }
        }
        RootBranch::C2(branch) => {
          if branch != &path.curve_2_layers.pop().unwrap() {
            None?;
          }
        }
      }

      per_input.push((
        path.output,
        BranchesWithoutRootBranch {
          leaves: (!root_is_leaves).then(|| core::mem::take(&mut path.leaves)),
          curve_1_layers: core::mem::take(&mut path.curve_1_layers),
          curve_2_layers: core::mem::take(&mut path.curve_2_layers),
        },
      ));
    }

    Some(res)
  }

  /// The amount of branch blinds needed on the first curve.
  pub fn necessary_c1_blinds(&self) -> usize {
    self.per_input.len() *
      (usize::from(u8::from(self.per_input[0].1.leaves.is_some())) +
        self.per_input[0].1.curve_1_layers.len())
  }

  /// The amount of branch blinds needed on the second curve.
  pub fn necessary_c2_blinds(&self) -> usize {
    self.per_input.len() * self.per_input[0].1.curve_2_layers.len()
  }

  /// Blind these branches with the specified blinds.
  // Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md. The result is sized once. The outputs
  // are copied and the blinds cloned into it, the branches are taken in place, and then the
  // list of blinds is wiped; the outputs left behind are wiped when `self` is dropped at the
  // end. Upstream moved the elements out through a `Result`, which grows the result, and
  // dropped the two lists as the moves left them. Nothing is moved out of a list, so each
  // wipe can be seen by a test. The input tuples are made first, so nothing has been taken
  // when one is refused.
  pub fn blind(
    mut self,
    mut output_blinds: Vec<OutputBlinds<<C::OC as Ciphersuite>::G>>,
    branches_1_blinds: Vec<BranchBlind<<C::C1 as Ciphersuite>::G>>,
    branches_2_blinds: Vec<BranchBlind<<C::C2 as Ciphersuite>::G>>,
  ) -> Result<BranchesWithBlinds<C>, FcmpError> {
    if (output_blinds.len() != self.per_input.len()) ||
      (branches_1_blinds.len() != self.necessary_c1_blinds()) ||
      (branches_2_blinds.len() != self.necessary_c2_blinds())
    {
      Err(FcmpError::IncorrectBlindQuantity)?;
    }

    // The input tuples are public
    let mut inputs = Vec::with_capacity(output_blinds.len());
    for ((output, _), output_blinds) in self.per_input.iter().zip(&output_blinds) {
      inputs.push(output_blinds.blind(output)?);
    }

    let root = core::mem::replace(&mut self.root, RootBranch::Leaves(vec![]));
    let mut res = BranchesWithBlinds {
      per_input: Vec::with_capacity(self.per_input.len()),
      root,
      branches_1_blinds,
      branches_2_blinds,
    };
    for (((output, branches), blinds), input) in
      self.per_input.iter_mut().zip(&output_blinds).zip(inputs)
    {
      res.per_input.push(InputProofData {
        output: *output,
        output_blinds: blinds.clone(),
        input,
        branches: BranchesWithoutRootBranch {
          leaves: branches.leaves.take(),
          curve_1_layers: core::mem::take(&mut branches.curve_1_layers),
          curve_2_layers: core::mem::take(&mut branches.curve_2_layers),
        },
      });
    }
    // The blinds this was given, now that the result holds its own copies
    output_blinds.zeroize();
    #[cfg(test)]
    crate::shear_r07_probe::wiped(
      "blind lists",
      output_blinds.is_empty() && (res.per_input.capacity() == res.per_input.len()),
    );
    // `self` still holds a copy of each output. Its `Drop` wipes them.
    Ok(res)
  }
}

fn wipe_layers<F: Zeroize>(layers: &mut [Vec<F>]) {
  for layer in layers {
    layer.zeroize();
  }
}

// Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md. The outputs proven for and their paths are
// wiped when the branches are dropped, used or not.
impl<C: FcmpCurves> Drop for Branches<C>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  fn drop(&mut self) {
    #[cfg(test)]
    let mut clean = true;
    for (output, branches) in &mut self.per_input {
      #[cfg(test)]
      let before = *output;
      output.zeroize();
      if let Some(leaves) = &mut branches.leaves {
        leaves.zeroize();
      }
      wipe_layers(&mut branches.curve_1_layers);
      wipe_layers(&mut branches.curve_2_layers);
      #[cfg(test)]
      {
        clean &= (*output != before) && branches.leaves.iter().all(Vec::is_empty);
        clean &= branches.curve_1_layers.iter().all(Vec::is_empty);
        clean &= branches.curve_2_layers.iter().all(Vec::is_empty);
      }
    }
    #[cfg(test)]
    crate::shear_r07_probe::wiped("branches", clean);
  }
}

// Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md. The prover consumes this. The outputs proven
// for and their paths are wiped when it is dropped: when the prove returns and when it fails.
// The blinds wipe themselves.
impl<C: FcmpCurves> Drop for BranchesWithBlinds<C>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  fn drop(&mut self) {
    #[cfg(test)]
    let mut clean = true;
    #[cfg(test)]
    let mut outputs_clean = true;
    for input in &mut self.per_input {
      #[cfg(test)]
      let before = input.output;
      input.output.zeroize();
      #[cfg(test)]
      {
        outputs_clean &= input.output != before;
      }
      if let Some(leaves) = &mut input.branches.leaves {
        leaves.zeroize();
        #[cfg(test)]
        {
          clean &= leaves.is_empty();
        }
      }
      wipe_layers(&mut input.branches.curve_1_layers);
      wipe_layers(&mut input.branches.curve_2_layers);
      #[cfg(test)]
      {
        clean &= input.branches.curve_1_layers.iter().all(Vec::is_empty);
        clean &= input.branches.curve_2_layers.iter().all(Vec::is_empty);
      }
    }
    #[cfg(test)]
    {
      crate::shear_r07_probe::wiped("prover input", clean);
      crate::shear_r07_probe::wiped("prover outputs", outputs_clean);
    }
  }
}

pub(crate) struct TranscriptedBranchesPerInput {
  pub(crate) c1: Vec<Vec<Variable>>,
  pub(crate) c2: Vec<Vec<Variable>>,
}

pub(crate) struct TranscriptedBranches {
  pub(crate) per_input: Vec<TranscriptedBranchesPerInput>,
  pub(crate) root: Vec<Variable>,
}

pub(crate) struct TranscriptedBlinds<C: FcmpCurves>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  pub(crate) c1: Vec<PointWithDlog<C::C2Parameters>>,
  pub(crate) c2: Vec<PointWithDlog<C::C1Parameters>>,
}

impl<C: FcmpCurves> BranchesWithBlinds<C>
where
  <C::OC as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
  <C::C1 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C2 as Ciphersuite>::F>,
  <C::C2 as Ciphersuite>::G: DivisorCurve<FieldElement = <C::C1 as Ciphersuite>::F>,
{
  // This function executes in variable-time as it pads the path. Paths which aren't full (paths
  // along the latest edge of the tree) will need padding and have that difference in performance.
  pub(crate) fn transcript_branches(
    &self,
    c1_tape: &mut VectorCommitmentTape<<C::C1 as Ciphersuite>::F>,
    c2_tape: &mut VectorCommitmentTape<<C::C2 as Ciphersuite>::F>,
  ) -> TranscriptedBranches {
    let flatten_leaves = |leaves: &[Output<<C::OC as Ciphersuite>::G>]| {
      // Flatten the leaves for the branch
      // Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md: sized once, so it never moves. The
      // tape wipes it.
      let mut flattened_leaves = Vec::with_capacity(6 * leaves.len().max(LAYER_ONE_LEN));
      for leaf in leaves {
        // leaf is of type Output which checks its members to not be the identity
        let O = <C::OC as Ciphersuite>::G::to_xy(leaf.O).unwrap();
        let I = <C::OC as Ciphersuite>::G::to_xy(leaf.I).unwrap();
        let C = <C::OC as Ciphersuite>::G::to_xy(leaf.C).unwrap();
        flattened_leaves.extend(&[O.0, O.1, I.0, I.1, C.0, C.1]);
      }
      while flattened_leaves.len() < (6 * LAYER_ONE_LEN) {
        flattened_leaves.push(<C::C1 as Ciphersuite>::F::ZERO);
      }
      flattened_leaves
    };

    let mut per_input = vec![];
    for input in &self.per_input {
      let mut c1 = vec![];
      let mut c2 = vec![];
      if let Some(leaves) = &input.branches.leaves {
        let flattened_leaves = flatten_leaves(leaves);
        c1.push(c1_tape.append_branch(6 * LAYER_ONE_LEN, Some(flattened_leaves)));
      }
      // Shear patch (R07, PA P2-1), see SHEAR_PATCHES.md: one padded copy of each branch, sized
      // once so it never moves, which the tape wipes. Upstream padded a clone by pushes and
      // handed over a second clone, and dropped the first as it was.
      for branch in &input.branches.curve_1_layers {
        let len = branch.len().max(LAYER_ONE_LEN);
        let mut padded = Vec::with_capacity(len);
        padded.extend_from_slice(branch);
        padded.resize(len, <C::C1 as Ciphersuite>::F::ZERO);
        c1.push(c1_tape.append_branch(LAYER_ONE_LEN, Some(padded)));
      }
      for branch in &input.branches.curve_2_layers {
        let len = branch.len().max(LAYER_TWO_LEN);
        let mut padded = Vec::with_capacity(len);
        padded.extend_from_slice(branch);
        padded.resize(len, <C::C2 as Ciphersuite>::F::ZERO);
        c2.push(c2_tape.append_branch(LAYER_TWO_LEN, Some(padded)));
      }
      per_input.push(TranscriptedBranchesPerInput { c1, c2 });
    }

    let root = match &self.root {
      RootBranch::Leaves(leaves) => {
        let flattened_leaves = flatten_leaves(leaves);
        c1_tape.append_branch(flattened_leaves.len(), Some(flattened_leaves))
      }
      RootBranch::C1(branch) => c1_tape.append_branch(branch.len(), Some(branch.clone())),
      RootBranch::C2(branch) => c2_tape.append_branch(branch.len(), Some(branch.clone())),
    };

    TranscriptedBranches { per_input, root }
  }

  pub(crate) fn transcript_inputs(
    &self,
    c1_tape: &mut VectorCommitmentTape<<C::C1 as Ciphersuite>::F>,
  ) -> Vec<TranscriptedInput<C>> {
    let mut res = vec![];
    for input in &self.per_input {
      // Accumulate the opening for the leaves
      let append_claimed_point =
        |c1_tape: &mut VectorCommitmentTape<<C::C1 as Ciphersuite>::F>,
         dlog: &[u64],
         scalar_mul_and_divisor: ScalarMulAndDivisor<<C::OC as Ciphersuite>::G>,
         padding| {
          c1_tape.append_claimed_point::<C::OcParameters>(
            Some(dlog),
            Some(scalar_mul_and_divisor.divisor.clone()),
            Some((scalar_mul_and_divisor.x, scalar_mul_and_divisor.y)),
            Some(padding),
          )
        };

      // Since this is presumed over Ed25519, which has a 253-bit discrete logarithm, we have two
      // items avilable in padding. We use this padding for all the other points we must commit to
      // For o_blind, we use the padding for O
      let (o_blind_claim, O) = {
        let (x, y) = <C::OC as Ciphersuite>::G::to_xy(input.output.O).unwrap();

        append_claimed_point(
          c1_tape,
          input.output_blinds.o_blind.0.scalar.decomposition(),
          input.output_blinds.o_blind.0.scalar_mul_and_divisor.clone(),
          vec![x, y],
        )
      };
      let O = (O[0], O[1]);

      // For i_blind_u, we use the padding for I
      let (i_blind_u_claim, I) = {
        let (x, y) = <C::OC as Ciphersuite>::G::to_xy(input.output.I).unwrap();
        append_claimed_point(
          c1_tape,
          input.output_blinds.i_blind.scalar.decomposition(),
          input.output_blinds.i_blind.u.clone(),
          vec![x, y],
        )
      };
      let I = (I[0], I[1]);

      // Commit to the divisor for `i_blind V`, which doesn't commit to the point `i_blind V`
      // (and that still has to be done)
      let (i_blind_v_divisor, _extra) = c1_tape.append_divisor(
        Some(input.output_blinds.i_blind.v.divisor.clone()),
        // Since we're the prover, we need to use this slot, yet we don't actually put anything here
        Some(<C::C1 as Ciphersuite>::F::ZERO),
      );

      // For i_blind_blind, we use the padding for (i_blind V)
      let (i_blind_blind_claim, i_blind_V) = {
        let (x, y) = (input.output_blinds.i_blind.v.x, input.output_blinds.i_blind.v.y);
        append_claimed_point(
          c1_tape,
          input.output_blinds.i_blind_blind.0.scalar.decomposition(),
          input.output_blinds.i_blind_blind.0.scalar_mul_and_divisor.clone(),
          vec![x, y],
        )
      };

      let i_blind_v_claim = PointWithDlog {
        // This has the same discrete log, i_blind, as i_blind_u
        dlog: i_blind_u_claim.dlog.clone(),
        divisor: i_blind_v_divisor,
        point: (i_blind_V[0], i_blind_V[1]),
      };

      // For c_blind, we use the padding for C
      let (c_blind_claim, C) = {
        let (x, y) = <C::OC as Ciphersuite>::G::to_xy(input.output.C).unwrap();
        append_claimed_point(
          c1_tape,
          input.output_blinds.c_blind.0.scalar.decomposition(),
          input.output_blinds.c_blind.0.scalar_mul_and_divisor.clone(),
          vec![x, y],
        )
      };
      let C = (C[0], C[1]);

      // We now have committed to O, I, C, and all interpolated points

      res.push(TranscriptedInput {
        O,
        I,
        C,
        o_blind_claim,
        i_blind_u_claim,
        i_blind_v_claim,
        i_blind_blind_claim,
        c_blind_claim,
      });
    }
    res
  }

  pub(crate) fn transcript_blinds(
    &self,
    c1_tape: &mut VectorCommitmentTape<<C::C1 as Ciphersuite>::F>,
    c2_tape: &mut VectorCommitmentTape<<C::C2 as Ciphersuite>::F>,
  ) -> TranscriptedBlinds<C> {
    // The first circuit's tape opens the blinds from the second curve
    let mut c1 = vec![];
    for blind in &self.branches_2_blinds {
      c1.push(
        c1_tape
          .append_claimed_point::<C::C2Parameters>(
            Some(blind.0.scalar.decomposition()),
            Some(blind.0.scalar_mul_and_divisor.divisor.clone()),
            Some((blind.0.scalar_mul_and_divisor.x, blind.0.scalar_mul_and_divisor.y)),
            Some(vec![]),
          )
          .0,
      );
    }

    // The second circuit's tape opens the blinds from the first curve
    let mut c2 = vec![];
    for blind in &self.branches_1_blinds {
      c2.push(
        c2_tape
          .append_claimed_point::<C::C1Parameters>(
            Some(blind.0.scalar.decomposition()),
            Some(blind.0.scalar_mul_and_divisor.divisor.clone()),
            Some((blind.0.scalar_mul_and_divisor.x, blind.0.scalar_mul_and_divisor.y)),
            Some(vec![]),
          )
          .0,
      );
    }

    TranscriptedBlinds { c1, c2 }
  }
}
