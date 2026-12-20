use rand_core::RngCore;

use ciphersuite::{group::Group as _, Ciphersuite};

use crate::{GeneratorsError, Generators};

#[cfg(test)]
mod inner_product;

/// Insecurely generate a set of generators for testing purposes.
///
/// This MUST NOT be considered a secure way to generate generators and MUST solely be considered
/// for testing purposes.
pub fn insecure_test_generators<R: RngCore, C: Ciphersuite>(
  rng: &mut R,
  n: usize,
) -> Result<Generators<C>, GeneratorsError> {
  let g = C::G::random(&mut *rng);
  let h = C::G::random(&mut *rng);
  let mut bold = || {
    let mut res = Vec::with_capacity(n.next_power_of_two());
    for _ in 0 .. n {
      res.push(C::G::random(&mut *rng));
    }
    res
  };
  Generators::new(g, h, bold(), bold())
}

/// Shear test probe (R07, PA9-02), see `SHEAR_PATCHES.md`. Not part of upstream monero-oxide.
///
/// A log, per thread, of the wipes of proving temporaries: the name of the buffer, and if it was
/// left cleared without ever having moved. It holds names and flags, never a value. This module is
/// only built for tests (`cfg(test)` or the `tests` feature), never in a normal build.
pub mod shear_r07_probe {
  use std::{cell::RefCell, vec::Vec};

  std::thread_local! {
    static WIPES: RefCell<Vec<(&'static str, bool)>> = RefCell::new(Vec::new());
  }

  /// Record that the named buffer was wiped, and if it was left clean.
  pub fn wiped(name: &'static str, clean: bool) {
    // A wipe may run while the thread is being torn down, when the log is already gone
    let _ = WIPES.try_with(|wipes| wipes.borrow_mut().push((name, clean)));
  }

  /// Take the log of this thread, leaving it empty.
  pub fn take() -> Vec<(&'static str, bool)> {
    WIPES.with(|wipes| core::mem::take(&mut *wipes.borrow_mut()))
  }
}
