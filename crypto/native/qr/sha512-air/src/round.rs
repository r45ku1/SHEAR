//! The narrow layout: one SHA-512 round per row, 80 rows per compression.
//!
//! Proof size in the binary-field prover follows the column count, so the compression is spread
//! over rows. A row holds the working state before its round, a 16-word window of the message
//! schedule, the chaining value carried from round 0, and the witnesses of one round. Rows are
//! linked by next-row constraints that are switched off after round 79. After the last
//! compression every row is idle, and idle is absorbing.

use alloc::vec;
use alloc::vec::Vec;
use core::array;
use core::borrow::{Borrow, BorrowMut};
use core::mem::size_of;

use p3_air::{Air, AirBuilder, BaseAir, WindowAccess};
use p3_field::{Field, PrimeCharacteristicRing};
use p3_matrix::dense::RowMajorMatrix;

use crate::air::{Word, add_many, maj, xor3_rot, xor3_shift};
use crate::generation::{big_sigma0, big_sigma1, small_sigma0, small_sigma1};
use crate::{BLOCK_WORDS, INPUT_WORDS, NUM_COMPRESSION_ROUNDS, SHA512_K, STATE_WORDS};

/// Rows of one compression: one per round.
pub const ROWS_PER_COMPRESSION: usize = NUM_COMPRESSION_ROUNDS;

/// Columns of one round row. Words are 64 bits, least significant bit first.
#[repr(C)]
pub struct Sha512RoundCols<T> {
    /// `flags[t]` is 1 on the row of round `t`.
    pub flags: [T; NUM_COMPRESSION_ROUNDS],
    /// 1 on a row after the last compression.
    pub idle: T,
    /// The working state `a, b, c, d, e, f, g, h` before this round.
    pub state: [[T; 64]; STATE_WORDS],
    /// The schedule window: `w[i]` is `W[t + i]`.
    pub w: [[T; 64]; BLOCK_WORDS],
    /// The chaining value this compression started from, `H0..H7`.
    pub h_in: [[T; 64]; STATE_WORDS],
    // Columns above are read on the next row too. Columns below are not.
    /// Carries of the first two additions of `W[t + 16]`.
    pub sched_carries: [[T; 63]; 2],
    /// `W[t + 16] = s1(W[t + 14]) + W[t + 9] + s0(W[t + 1]) + W[t]`.
    pub w_new: [T; 64],
    pub ch: [T; 64],
    pub maj: [T; 64],
    pub t1_carries: [[T; 63]; 3],
    pub t1: [T; 64],
    pub new_a_carries: [T; 63],
    pub new_a: [T; 64],
    pub new_e: [T; 64],
    /// `H[i] +` working variable `i` after this round. The compression output on the round 79 row.
    pub h_out: [[T; 64]; STATE_WORDS],
}

/// Number of columns of the narrow layout.
pub const NUM_SHA512_ROUND_COLS: usize = size_of::<Sha512RoundCols<u8>>();

/// The leading columns that constraints read on the next row: flags, idle, state, window, `h_in`.
pub const NUM_SHA512_ROUND_NEXT_COLS: usize = NUM_COMPRESSION_ROUNDS + 1 + 64 * (STATE_WORDS + BLOCK_WORDS + STATE_WORDS);

impl<T> Borrow<Sha512RoundCols<T>> for [T] {
    fn borrow(&self) -> &Sha512RoundCols<T> {
        assert_eq!(self.len(), NUM_SHA512_ROUND_COLS);
        let (prefix, shorts, suffix) = unsafe { self.align_to::<Sha512RoundCols<T>>() };
        assert!(prefix.is_empty() && suffix.is_empty() && shorts.len() == 1);
        &shorts[0]
    }
}

impl<T> BorrowMut<Sha512RoundCols<T>> for [T] {
    fn borrow_mut(&mut self) -> &mut Sha512RoundCols<T> {
        assert_eq!(self.len(), NUM_SHA512_ROUND_COLS);
        let (prefix, shorts, suffix) = unsafe { self.align_to_mut::<Sha512RoundCols<T>>() };
        assert!(prefix.is_empty() && suffix.is_empty() && shorts.len() == 1);
        &mut shorts[0]
    }
}

impl<F: Field> Sha512RoundCols<F> {
    /// The value of `h_out` on this row.
    ///
    /// # Panics
    /// If a cell read is not a bit.
    pub fn compression_output(&self) -> [u64; STATE_WORDS] {
        self.h_out.each_ref().map(|bits| {
            bits.iter().enumerate().fold(0, |word, (i, &bit)| {
                assert!(bit == F::ZERO || bit == F::ONE, "cell is not a bit");
                word | (u64::from(bit == F::ONE) << i)
            })
        })
    }
}

const FLAG_CONSTRAINTS: usize = (NUM_COMPRESSION_ROUNDS + 1) + (NUM_COMPRESSION_ROUNDS + 1) + 1;
const ROUND_CONSTRAINTS: usize = 64 + 64 + (3 * 63 + 64) + 64 + (63 + 64) + (2 * 63 + 64) + STATE_WORDS * 64;
const LINK_CONSTRAINTS: usize = 64 * (STATE_WORDS + BLOCK_WORDS + STATE_WORDS) + 64 * STATE_WORDS;
const BOOLEAN_CONSTRAINTS: usize = 64 * (STATE_WORDS + BLOCK_WORDS + STATE_WORDS);

/// SHA-512 compressions over a field of characteristic 2, one round per row.
///
/// The trace is a run of whole compressions from row 0, then idle rows to the end. The last row
/// must be idle. [`Self::default`] constrains the state, window and carried chaining value to be
/// bits on every row; [`Self::assuming_boolean_trace`] leaves that to a commitment of bits.
#[derive(Debug)]
pub struct Sha512RoundAir {
    constrain_booleanity: bool,
}

impl Default for Sha512RoundAir {
    fn default() -> Self {
        Self { constrain_booleanity: true }
    }
}

impl Sha512RoundAir {
    /// Skip the booleanity constraints. Sound only under a commitment to the trace's bits.
    pub const fn assuming_boolean_trace() -> Self {
        Self { constrain_booleanity: false }
    }
}

impl<F> BaseAir<F> for Sha512RoundAir {
    fn width(&self) -> usize {
        NUM_SHA512_ROUND_COLS
    }

    fn main_next_row_columns(&self) -> Vec<usize> {
        // Every column is named, though constraints read only the leading
        // NUM_SHA512_ROUND_NEXT_COLS on the next row. The bit-committed prover opens a complete
        // next-row view in one batch; a partial list costs one reduction per column
        // (measured: 11.9 MB against the complete view's size for 102 compressions).
        (0..NUM_SHA512_ROUND_COLS).collect()
    }

    fn assumes_boolean_trace(&self) -> bool {
        !self.constrain_booleanity
    }

    fn num_constraints(&self) -> Option<usize> {
        let booleanity = if self.constrain_booleanity { BOOLEAN_CONSTRAINTS } else { 0 };
        Some(FLAG_CONSTRAINTS + booleanity + ROUND_CONSTRAINTS + LINK_CONSTRAINTS)
    }

    fn max_constraint_degree(&self) -> Option<usize> {
        // Degree 2 in the trace, times the transition selector on one flag rule. The prover
        // counts the selector and refuses a hint of 2.
        Some(3)
    }
}

impl<AB: AirBuilder> Air<AB> for Sha512RoundAir {
    fn eval(&self, builder: &mut AB) {
        assert_eq!(
            <AB::F as PrimeCharacteristicRing>::PrimeSubfield::TWO,
            <AB::F as PrimeCharacteristicRing>::PrimeSubfield::ZERO,
            "the binary SHA-512 AIR requires a field of characteristic 2"
        );

        let main = builder.main();
        let local: &Sha512RoundCols<AB::Var> = main.current_slice().borrow();
        // Only the leading NUM_SHA512_ROUND_NEXT_COLS columns of the next row may be read.
        let next: &Sha512RoundCols<AB::Var> = main.next_slice().borrow();

        let flags = &local.flags;
        let idle = local.idle;

        // The first row is round 0.
        builder.when_first_row().assert_one(flags[0]);
        for flag in &flags[1..] {
            builder.when_first_row().assert_zero(*flag);
        }
        builder.when_first_row().assert_zero(idle);

        // Round t < 79 is followed by round t + 1. Round 79 is followed by round 0 or an idle
        // row. An idle row is followed by an idle row.
        for t in 0..NUM_COMPRESSION_ROUNDS - 1 {
            builder.when_transition().assert_zero(next.flags[t + 1].into() + flags[t].into());
        }
        builder
            .when_transition()
            .assert_zero(next.flags[0].into() + next.idle.into() + flags[NUM_COMPRESSION_ROUNDS - 1].into() + idle.into());
        builder.when_transition().assert_zero(next.flags[0].into() * idle.into());
        // With the two rules above this keeps every row one-hot over the flags and idle.
        builder.assert_zero(flags[0].into() * idle.into());

        if self.constrain_booleanity {
            for word in local.state.iter().chain(&local.w).chain(&local.h_in) {
                builder.assert_bools(*word);
            }
        }

        let word = |cells: &[AB::Var; 64]| -> Word<AB::Expr> { cells.map(Into::into) };
        let [a, b, c, d, e, f, g, h] = local.state.each_ref().map(word);
        let w: Vec<Word<AB::Expr>> = local.w.iter().map(word).collect();
        let ch = word(&local.ch);
        let maj_word = word(&local.maj);
        let t1 = word(&local.t1);
        let new_a = word(&local.new_a);
        let new_e = word(&local.new_e);
        let w_new = word(&local.w_new);

        // The round constant is selected by the flags, so it is zero on an idle row.
        let k: Word<AB::Expr> = array::from_fn(|bit| {
            SHA512_K
                .iter()
                .zip(flags)
                .filter(|(k, _)| (**k >> bit) & 1 == 1)
                .map(|(_, &flag)| flag.into())
                .sum()
        });

        // One round, on every row. An all-zero idle row satisfies it.
        for i in 0..64 {
            builder.assert_zero(e[i].clone() * (f[i].clone() + g[i].clone()) + g[i].clone() + ch[i].clone());
        }
        for i in 0..64 {
            builder.assert_zero(maj::<AB>(a[i].clone(), b[i].clone(), c[i].clone()) + maj_word[i].clone());
        }
        add_many(
            builder,
            &[h.clone(), xor3_rot(&e, [14, 18, 41]), ch, k, w[0].clone()],
            &local.t1_carries,
            &t1,
        );
        add_many(builder, &[d.clone(), t1.clone()], &[], &new_e);
        add_many(builder, &[t1, xor3_rot(&a, [28, 34, 39]), maj_word], &[local.new_a_carries], &new_a);
        add_many(
            builder,
            &[xor3_shift(&w[14], [19, 61], 6), w[9].clone(), xor3_shift(&w[1], [1, 8], 7), w[0].clone()],
            &local.sched_carries,
            &w_new,
        );

        // The state after this round, and the output it would give.
        let after = [new_a, a, b, c, new_e, e, f, g];
        for (i, out) in local.h_out.iter().enumerate() {
            add_many(builder, &[word(&local.h_in[i]), after[i].clone()], &[], &word(out));
        }

        // Links to the next row, switched off after round 79 and on idle rows.
        let not_last: AB::Expr = flags[..NUM_COMPRESSION_ROUNDS - 1].iter().map(|&flag| flag.into()).sum();
        for (next_word, value) in next.state.iter().zip(&after) {
            for i in 0..64 {
                builder.assert_zero(not_last.clone() * (next_word[i].into() + value[i].clone()));
            }
        }
        for (i, next_word) in next.w.iter().enumerate() {
            let value = if i + 1 < BLOCK_WORDS { &w[i + 1] } else { &w_new };
            for bit in 0..64 {
                builder.assert_zero(not_last.clone() * (next_word[bit].into() + value[bit].clone()));
            }
        }
        for (next_word, value) in next.h_in.iter().zip(&local.h_in) {
            for i in 0..64 {
                builder.assert_zero(not_last.clone() * (next_word[i].into() + value[i].into()));
            }
        }

        // On round 0 the working state is the chaining value.
        for (state_word, h_word) in local.state.iter().zip(&local.h_in) {
            for i in 0..64 {
                builder.assert_zero(flags[0].into() * (state_word[i].into() + h_word[i].into()));
            }
        }
    }
}

fn put(cells: &mut [u8; 64], word: u64) {
    for (i, cell) in cells.iter_mut().enumerate() {
        *cell = ((word >> i) & 1) as u8;
    }
}

fn put_carries(cells: &mut [u8; 63], x: u64, y: u64) -> u64 {
    let sum = x.wrapping_add(y);
    let carries = sum ^ x ^ y;
    for (i, cell) in cells.iter_mut().enumerate() {
        *cell = ((carries >> (i + 1)) & 1) as u8;
    }
    sum
}

/// The trace as one byte per cell, row-major: `inputs.len()` compressions, then idle rows.
///
/// # Panics
/// If the compressions do not fit in `2^log_rows` rows with an idle last row.
fn generate_round_trace_bits(inputs: &[[u64; INPUT_WORDS]], log_rows: usize) -> Vec<u8> {
    let rows = 1usize << log_rows;
    assert!(
        inputs.len() * ROWS_PER_COMPRESSION < rows,
        "{} compressions do not fit in {rows} rows with an idle last row",
        inputs.len()
    );
    let mut bits = vec![0u8; rows * NUM_SHA512_ROUND_COLS];
    let (prefix, trace, suffix) = unsafe { bits.align_to_mut::<Sha512RoundCols<u8>>() };
    assert!(prefix.is_empty() && suffix.is_empty() && trace.len() == rows);

    for (j, input) in inputs.iter().enumerate() {
        let h_in: [u64; STATE_WORDS] = array::from_fn(|i| input[BLOCK_WORDS + i]);
        // Sixteen words past the last round, so every row has a full window and a next word.
        let mut w = [0u64; NUM_COMPRESSION_ROUNDS + BLOCK_WORDS];
        w[..BLOCK_WORDS].copy_from_slice(&input[..BLOCK_WORDS]);
        let mut state = h_in;
        for t in 0..NUM_COMPRESSION_ROUNDS {
            let row = &mut trace[j * ROWS_PER_COMPRESSION + t];
            row.flags[t] = 1;
            for i in 0..STATE_WORDS {
                put(&mut row.state[i], state[i]);
                put(&mut row.h_in[i], h_in[i]);
            }
            for i in 0..BLOCK_WORDS {
                put(&mut row.w[i], w[t + i]);
            }

            // W[t + 16], added in constraint order.
            let partial = put_carries(&mut row.sched_carries[0], small_sigma1(w[t + 14]), w[t + 9]);
            let partial = put_carries(&mut row.sched_carries[1], partial, small_sigma0(w[t + 1]));
            w[t + BLOCK_WORDS] = partial.wrapping_add(w[t]);
            put(&mut row.w_new, w[t + BLOCK_WORDS]);

            let [a, b, c, d, e, f, g, h] = state;
            let ch = (e & f) ^ (!e & g);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let partial = put_carries(&mut row.t1_carries[0], h, big_sigma1(e));
            let partial = put_carries(&mut row.t1_carries[1], partial, ch);
            let partial = put_carries(&mut row.t1_carries[2], partial, SHA512_K[t]);
            let t1 = partial.wrapping_add(w[t]);
            let partial = put_carries(&mut row.new_a_carries, t1, big_sigma0(a));
            let new_a = partial.wrapping_add(maj);
            let new_e = d.wrapping_add(t1);
            put(&mut row.ch, ch);
            put(&mut row.maj, maj);
            put(&mut row.t1, t1);
            put(&mut row.new_a, new_a);
            put(&mut row.new_e, new_e);

            state = [new_a, a, b, c, new_e, e, f, g];
            for i in 0..STATE_WORDS {
                put(&mut row.h_out[i], h_in[i].wrapping_add(state[i]));
            }
        }
    }
    for row in &mut trace[inputs.len() * ROWS_PER_COMPRESSION..] {
        row.idle = 1;
    }
    bits
}

/// The narrow trace over a field of characteristic 2: `inputs.len()` compressions, then idle rows.
/// Each input is the 16 block words, then the 8 chaining-value words.
///
/// # Panics
/// If the field does not have characteristic 2, or the compressions do not fit in `2^log_rows`
/// rows with an idle last row.
pub fn generate_round_trace_rows<F: Field>(inputs: &[[u64; INPUT_WORDS]], log_rows: usize) -> RowMajorMatrix<F> {
    assert_eq!(F::TWO, F::ZERO, "the binary SHA-512 AIR requires a field of characteristic 2");
    let bits = generate_round_trace_bits(inputs, log_rows);
    RowMajorMatrix::new(bits.into_iter().map(|bit| F::from_bool(bit != 0)).collect(), NUM_SHA512_ROUND_COLS)
}

/// The same trace packed into one `u64` per 64 rows: physical row `p` holds logical rows
/// `64 * p .. 64 * p + 63`, bit zero first.
///
/// # Panics
/// As [`generate_round_trace_rows`], and if `log_rows < 6`.
pub fn generate_round_trace_packed<F: Field>(inputs: &[[u64; INPUT_WORDS]], log_rows: usize) -> RowMajorMatrix<u64> {
    assert_eq!(F::TWO, F::ZERO, "the binary SHA-512 AIR requires a field of characteristic 2");
    assert!(log_rows >= 6, "a packed trace holds whole 64-row words");
    let bits = generate_round_trace_bits(inputs, log_rows);
    let mut words = vec![0u64; (bits.len() / NUM_SHA512_ROUND_COLS / 64) * NUM_SHA512_ROUND_COLS];
    for (row, cells) in bits.chunks_exact(NUM_SHA512_ROUND_COLS).enumerate() {
        let block = &mut words[(row / 64) * NUM_SHA512_ROUND_COLS..][..NUM_SHA512_ROUND_COLS];
        for (word, &cell) in block.iter_mut().zip(cells) {
            *word |= u64::from(cell) << (row % 64);
        }
    }
    RowMajorMatrix::new(words, NUM_SHA512_ROUND_COLS)
}
