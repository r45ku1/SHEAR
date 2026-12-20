//! SHA-512 compression over fields of characteristic 2. One trace row proves one compression.
//! SHA-384 is the same compression from a different initial value, cut to six words.
//!
//! Every word is 64 bits, so XOR is field addition and AND of two bits is field multiplication.
//! A round writes only its new `a` and `e`, so `b, c, d` and `f, g, h` are earlier entries of
//! the `a` and `e` chains. See [`Sha512BinaryCols`].

extern crate alloc;

mod air;
mod columns;
mod constants;
mod generation;
mod round;

pub use air::*;
pub use columns::*;
pub use constants::*;
pub use generation::*;
pub use round::*;

/// Stored-carry additions in `T1 = h + S1(e) + Ch + K[t] + W[t]`: the first three of four.
const T1_CARRIES: usize = 3;

/// Stored-carry additions in `W[t] = s1(W[t-2]) + W[t-7] + s0(W[t-15]) + W[t-16]`: two of three.
const SCHEDULE_CARRIES: usize = 2;

/// `x >>> n` on a word stored least significant bit first.
const fn rotr_index(i: usize, n: usize) -> usize {
    (i + n) % 64
}
