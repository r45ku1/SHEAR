use core::borrow::{Borrow, BorrowMut};
use core::mem::size_of;

use crate::{CHAIN_LEN, NUM_COMPRESSION_ROUNDS, SCHEDULE_CARRIES, SCHEDULE_EXTENSIONS, STATE_WORDS, T1_CARRIES};

/// Columns of one SHA-512 compression. Words are 64 bits, least significant bit first.
///
/// `a_chain[0..4] = [H3, H2, H1, H0]` and `e_chain[0..4] = [H7, H6, H5, H4]` hold the input
/// chaining value; entry `t + 4` is the new `a` (or `e`) of round `t`. Round `t` reads
/// `a, b, c, d = a_chain[t + 3], [t + 2], [t + 1], [t]`, and `e, f, g, h` likewise.
/// The message block is `w[0..16]`.
#[repr(C)]
pub struct Sha512BinaryCols<T> {
    pub a_chain: [[T; 64]; CHAIN_LEN],
    pub e_chain: [[T; 64]; CHAIN_LEN],
    /// The message schedule. Words `0..16` are the block.
    pub w: [[T; 64]; NUM_COMPRESSION_ROUNDS],
    /// Carries for the schedule words `w[16..80]`, indexed by `t - 16`.
    pub schedule: [Sha512BinaryScheduleCols<T>; SCHEDULE_EXTENSIONS],
    pub rounds: [Sha512BinaryRoundCols<T>; NUM_COMPRESSION_ROUNDS],
    /// The output chaining value, `H[i] + (a..h)[i] mod 2^64`.
    pub h_out: [[T; 64]; STATE_WORDS],
}

/// `W[t] = s1(W[t-2]) + W[t-7] + s0(W[t-15]) + W[t-16]`: carries into bits `1..64` of the
/// first two additions. The last addition reads its carries off `W[t]`.
#[repr(C)]
pub struct Sha512BinaryScheduleCols<T> {
    pub carries: [[T; 63]; SCHEDULE_CARRIES],
}

/// `T1 = h + S1(e) + Ch(e, f, g) + K[t] + W[t]`, `new e = d + T1`, `new a = T1 + S0(a) + Maj`.
#[repr(C)]
pub struct Sha512BinaryRoundCols<T> {
    pub ch: [T; 64],
    pub maj: [T; 64],
    pub t1_carries: [[T; 63]; T1_CARRIES],
    pub t1: [T; 64],
    /// Carries of `T1 + S0(a)`. Adding `Maj` reads its carries off `new a`.
    pub new_a_carries: [T; 63],
}

/// Number of trace columns.
pub const NUM_SHA512_BINARY_COLS: usize = size_of::<Sha512BinaryCols<u8>>();

impl<T> Borrow<Sha512BinaryCols<T>> for [T] {
    fn borrow(&self) -> &Sha512BinaryCols<T> {
        assert_eq!(self.len(), NUM_SHA512_BINARY_COLS);
        let (prefix, shorts, suffix) = unsafe { self.align_to::<Sha512BinaryCols<T>>() };
        assert!(prefix.is_empty() && suffix.is_empty() && shorts.len() == 1);
        &shorts[0]
    }
}

impl<T> BorrowMut<Sha512BinaryCols<T>> for [T] {
    fn borrow_mut(&mut self) -> &mut Sha512BinaryCols<T> {
        assert_eq!(self.len(), NUM_SHA512_BINARY_COLS);
        let (prefix, shorts, suffix) = unsafe { self.align_to_mut::<Sha512BinaryCols<T>>() };
        assert!(prefix.is_empty() && suffix.is_empty() && shorts.len() == 1);
        &mut shorts[0]
    }
}
