use alloc::vec;
use alloc::vec::Vec;
use core::array;
use core::borrow::Borrow;

use p3_air::utils::u64_to_bits_le;
use p3_air::{Air, AirBuilder, BaseAir, WindowAccess};
use p3_field::{Field, PrimeCharacteristicRing};
use p3_matrix::dense::RowMajorMatrix;
use rand::rngs::SmallRng;
use rand::{RngExt, SeedableRng};

use crate::columns::{NUM_SHA512_BINARY_COLS, Sha512BinaryCols};
use crate::generation::generate_binary_trace_packed;
use crate::{
    BLOCK_WORDS, INPUT_WORDS, NUM_COMPRESSION_ROUNDS, SCHEDULE_CARRIES, SCHEDULE_EXTENSIONS, SHA512_K,
    STATE_WORDS, T1_CARRIES, rotr_index,
};

/// Number of input bits: the chaining value and the message block.
pub const NUM_INPUT_BITS: usize = (STATE_WORDS + BLOCK_WORDS) * 64;

/// Constraints of one addition that stores its carries: bit 0, then bits `1..63`.
const STORED_CARRY_ADD: usize = 63;

/// Constraints of one addition that reads its carries off the sum.
const SUM_CARRY_ADD: usize = 64;

const CONSTRAINTS_PER_SCHEDULE_WORD: usize = SCHEDULE_CARRIES * STORED_CARRY_ADD + SUM_CARRY_ADD;

/// `Ch`, `Maj`, `T1`, `new e = d + T1` and `new a = T1 + S0 + Maj`.
const CONSTRAINTS_PER_ROUND: usize =
    64 + 64 + (T1_CARRIES * STORED_CARRY_ADD + SUM_CARRY_ADD) + SUM_CARRY_ADD + (STORED_CARRY_ADD + SUM_CARRY_ADD);

/// Constraints excluding input booleanity.
pub const NUM_HASH_CONSTRAINTS: usize = SCHEDULE_EXTENSIONS * CONSTRAINTS_PER_SCHEDULE_WORD
    + NUM_COMPRESSION_ROUNDS * CONSTRAINTS_PER_ROUND
    + STATE_WORDS * SUM_CARRY_ADD;

/// The SHA-512 compression function over a field of characteristic 2.
///
/// One row proves one compression. No next row is read and every constraint has degree at most 2.
/// [`Self::default`] constrains the input bits to be boolean; [`Self::assuming_boolean_trace`]
/// leaves that to a commitment whose cells are single bits. Every other column is then forced to
/// a bit by the constraint that defines it.
#[derive(Debug)]
pub struct Sha512BinaryAir {
    constrain_booleanity: bool,
}

impl Default for Sha512BinaryAir {
    fn default() -> Self {
        Self { constrain_booleanity: true }
    }
}

impl Sha512BinaryAir {
    /// Skip the input booleanity constraints. Sound only under a commitment to the trace's bits.
    pub const fn assuming_boolean_trace() -> Self {
        Self { constrain_booleanity: false }
    }

    /// A packed trace over `num_hashes` fixed-seed random inputs, for measurements only.
    pub fn generate_random_trace_packed<F: Field>(&self, num_hashes: usize) -> RowMajorMatrix<u64> {
        let mut rng = SmallRng::seed_from_u64(1);
        let inputs = (0..num_hashes).map(|_| rng.random::<[u64; INPUT_WORDS]>()).collect();
        generate_binary_trace_packed::<F>(inputs)
    }
}

impl<F> BaseAir<F> for Sha512BinaryAir {
    fn width(&self) -> usize {
        NUM_SHA512_BINARY_COLS
    }

    fn main_next_row_columns(&self) -> Vec<usize> {
        vec![]
    }

    fn assumes_boolean_trace(&self) -> bool {
        !self.constrain_booleanity
    }

    fn num_constraints(&self) -> Option<usize> {
        let booleanity = if self.constrain_booleanity { NUM_INPUT_BITS } else { 0 };
        Some(booleanity + NUM_HASH_CONSTRAINTS)
    }

    fn max_constraint_degree(&self) -> Option<usize> {
        Some(2)
    }
}

pub(crate) type Word<E> = [E; 64];

impl<AB: AirBuilder> Air<AB> for Sha512BinaryAir {
    fn eval(&self, builder: &mut AB) {
        // XOR is written as a field sum, which is XOR only in characteristic 2.
        assert_eq!(
            <AB::F as PrimeCharacteristicRing>::PrimeSubfield::TWO,
            <AB::F as PrimeCharacteristicRing>::PrimeSubfield::ZERO,
            "the binary SHA-512 AIR requires a field of characteristic 2"
        );

        let main = builder.main();
        let local: &Sha512BinaryCols<AB::Var> = main.current_slice().borrow();

        if self.constrain_booleanity {
            for word in local.a_chain[..4].iter().chain(&local.e_chain[..4]).chain(&local.w[..BLOCK_WORDS]) {
                builder.assert_bools(*word);
            }
        }

        let exprs = |words: &[[AB::Var; 64]]| -> Vec<Word<AB::Expr>> {
            words.iter().map(|word| word.map(Into::into)).collect()
        };
        let a_chain = exprs(&local.a_chain);
        let e_chain = exprs(&local.e_chain);
        let w = exprs(&local.w);

        // W[t] = s1(W[t-2]) + W[t-7] + s0(W[t-15]) + W[t-16].
        for (i, cols) in local.schedule.iter().enumerate() {
            let t = BLOCK_WORDS + i;
            add_many(
                builder,
                &[
                    xor3_shift(&w[t - 2], [19, 61], 6),
                    w[t - 7].clone(),
                    xor3_shift(&w[t - 15], [1, 8], 7),
                    w[t - 16].clone(),
                ],
                &cols.carries,
                &w[t],
            );
        }

        for (t, cols) in local.rounds.iter().enumerate() {
            let (a, b, c, d) = (&a_chain[t + 3], &a_chain[t + 2], &a_chain[t + 1], &a_chain[t]);
            let (e, f, g, h) = (&e_chain[t + 3], &e_chain[t + 2], &e_chain[t + 1], &e_chain[t]);
            let ch: Word<AB::Expr> = cols.ch.map(Into::into);
            let maj_word: Word<AB::Expr> = cols.maj.map(Into::into);
            let t1: Word<AB::Expr> = cols.t1.map(Into::into);

            // Ch(e, f, g) = e * (f + g) + g.
            for i in 0..64 {
                builder.assert_zero(e[i].clone() * (f[i].clone() + g[i].clone()) + g[i].clone() + ch[i].clone());
            }
            for i in 0..64 {
                builder.assert_zero(maj::<AB>(a[i].clone(), b[i].clone(), c[i].clone()) + maj_word[i].clone());
            }

            // T1 = h + S1(e) + Ch + K[t] + W[t].
            add_many(
                builder,
                &[h.clone(), xor3_rot(e, [14, 18, 41]), ch, u64_to_bits_le(SHA512_K[t]), w[t].clone()],
                &cols.t1_carries,
                &t1,
            );

            // new e = d + T1.
            add_many(builder, &[d.clone(), t1.clone()], &[], &e_chain[t + 4]);

            // new a = T1 + S0(a) + Maj.
            add_many(
                builder,
                &[t1, xor3_rot(a, [28, 34, 39]), maj_word],
                &[cols.new_a_carries],
                &a_chain[t + 4],
            );
        }

        // H'[i] = H[i] + final working variable i.
        for (i, out) in local.h_out.iter().enumerate() {
            let chain = if i < 4 { &a_chain } else { &e_chain };
            let (h_in, last) = (&chain[3 - i % 4], &chain[NUM_COMPRESSION_ROUNDS + 3 - i % 4]);
            add_many(builder, &[h_in.clone(), last.clone()], &[], &out.map(Into::into));
        }
    }
}

/// `(x >>> r0) ^ (x >>> r1) ^ (x >>> r2)`.
pub(crate) fn xor3_rot<E: Clone + core::ops::Add<Output = E>>(x: &Word<E>, [r0, r1, r2]: [usize; 3]) -> Word<E> {
    array::from_fn(|i| {
        x[rotr_index(i, r0)].clone() + x[rotr_index(i, r1)].clone() + x[rotr_index(i, r2)].clone()
    })
}

/// `(x >>> r0) ^ (x >>> r1) ^ (x >> s)`.
pub(crate) fn xor3_shift<E: Clone + core::ops::Add<Output = E>>(x: &Word<E>, [r0, r1]: [usize; 2], s: usize) -> Word<E> {
    array::from_fn(|i| {
        let rotated = x[rotr_index(i, r0)].clone() + x[rotr_index(i, r1)].clone();
        if i + s < 64 { rotated + x[i + s].clone() } else { rotated }
    })
}

/// The majority of three bits, `(x + z) * (y + z) + z` in characteristic 2.
pub(crate) fn maj<AB: AirBuilder>(x: AB::Expr, y: AB::Expr, z: AB::Expr) -> AB::Expr {
    (x + z.clone()) * (y + z.clone()) + z
}

/// Constrain `sum = words[0] + words[1] + ... mod 2^64`.
///
/// `carries[j]` holds the carries into bits `1..64` of the addition of `words[j + 1]` to the
/// partial sum of `words[0..=j]`. The last addition stores none: its carry into bit `i` is
/// `sum_i + x_i + y_i`, which must be zero at bit 0 and above that the majority of the previous
/// bit's operands and carry. Operands and `sum` must be linear in the trace.
pub(crate) fn add_many<AB: AirBuilder, const N: usize>(
    builder: &mut AB,
    words: &[Word<AB::Expr>],
    carries: &[[AB::Var; 63]; N],
    sum: &Word<AB::Expr>,
) {
    assert_eq!(words.len(), N + 2, "one stored-carry addition per middle word");

    let mut partial = words[0].clone();
    for (word, carries) in words[1..=N].iter().zip(carries) {
        builder.assert_zero(partial[0].clone() * word[0].clone() + carries[0]);
        for i in 1..63 {
            builder.assert_zero(maj::<AB>(partial[i].clone(), word[i].clone(), carries[i - 1].into()) + carries[i]);
        }
        partial = array::from_fn(|i| {
            if i == 0 {
                partial[0].clone() + word[0].clone()
            } else {
                partial[i].clone() + word[i].clone() + carries[i - 1]
            }
        });
    }

    let last = &words[N + 1];
    let carry: Word<AB::Expr> = array::from_fn(|i| sum[i].clone() + partial[i].clone() + last[i].clone());
    builder.assert_zero(carry[0].clone());
    for i in 0..63 {
        builder.assert_zero(maj::<AB>(partial[i].clone(), last[i].clone(), carry[i].clone()) + carry[i + 1].clone());
    }
}
