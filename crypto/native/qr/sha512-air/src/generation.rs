use alloc::vec;
use alloc::vec::Vec;
use core::array;
use core::borrow::BorrowMut;

use p3_air::utils::u64_to_bits_le;
use p3_field::Field;
use p3_matrix::dense::RowMajorMatrix;
use p3_maybe_rayon::prelude::*;

use crate::columns::{NUM_SHA512_BINARY_COLS, Sha512BinaryCols};
use crate::{BLOCK_WORDS, CHAIN_LEN, INPUT_WORDS, NUM_COMPRESSION_ROUNDS, SHA512_K, STATE_WORDS};

fn assert_char2<F: Field>() {
    assert_eq!(F::TWO, F::ZERO, "the binary SHA-512 AIR requires a field of characteristic 2");
}

/// A trace with one row per compression. Each input is the 16 block words, then the 8
/// chaining-value words.
///
/// # Panics
/// If the field does not have characteristic 2 or the number of inputs is not a power of two.
pub fn generate_binary_trace_rows<F: Field>(
    inputs: Vec<[u64; INPUT_WORDS]>,
    extra_capacity_bits: usize,
) -> RowMajorMatrix<F> {
    assert_char2::<F>();
    let num_rows = inputs.len();
    assert!(num_rows.is_power_of_two(), "pad the inputs to a power of two");

    let trace_length = num_rows * NUM_SHA512_BINARY_COLS;
    let mut long_trace = F::zero_vec(trace_length << extra_capacity_bits);
    long_trace.truncate(trace_length);
    let mut trace = RowMajorMatrix::new(long_trace, NUM_SHA512_BINARY_COLS);
    let (prefix, rows, suffix) = unsafe { trace.values.align_to_mut::<Sha512BinaryCols<F>>() };
    assert!(prefix.is_empty() && suffix.is_empty());
    assert_eq!(rows.len(), num_rows);
    rows.par_iter_mut().zip(inputs).for_each(|(row, input)| generate_trace_row(row, &input));
    trace
}

/// The same trace packed into one `u64` per 64 rows: physical row `p` holds logical rows
/// `64 * p .. 64 * p + 63`, bit zero first. Absent rows are zero.
///
/// # Panics
/// If the field does not have characteristic 2, or the number of inputs is zero or not a power of two.
#[allow(clippy::needless_pass_by_value)]
pub fn generate_binary_trace_packed<F: Field>(inputs: Vec<[u64; INPUT_WORDS]>) -> RowMajorMatrix<u64> {
    assert_char2::<F>();
    let num_rows = inputs.len();
    assert!(num_rows > 0 && num_rows.is_power_of_two(), "pad the inputs to a power of two");

    let num_blocks = num_rows.div_ceil(64);
    let mut words = vec![0u64; num_blocks * NUM_SHA512_BINARY_COLS];
    inputs
        .par_chunks(64)
        .zip(words.par_chunks_exact_mut(NUM_SHA512_BINARY_COLS))
        .for_each(|(inputs, block)| generate_block(block, inputs));
    RowMajorMatrix::new(words, NUM_SHA512_BINARY_COLS)
}

type Planes = [u64; 64];

/// Fill one packed block: one compression per lane, zero in every absent lane.
fn generate_block(block: &mut [u64], inputs: &[[u64; INPUT_WORDS]]) {
    // planes[word][bit] has lane `l` set when bit `bit` of input word `word` of lane `l` is set.
    let planes: Vec<Planes> = (0..INPUT_WORDS)
        .map(|word| {
            let mut rows = [0u64; 64];
            for (row, input) in rows.iter_mut().zip(inputs) {
                *row = input[word];
            }
            transpose_bits(&mut rows);
            rows
        })
        .collect();

    let cols: &mut Sha512BinaryCols<u64> = block.borrow_mut();
    cols.w[..BLOCK_WORDS].copy_from_slice(&planes[..BLOCK_WORDS]);
    for i in 0..4 {
        cols.a_chain[i] = planes[BLOCK_WORDS + 3 - i];
        cols.e_chain[i] = planes[BLOCK_WORDS + 7 - i];
    }

    for (i, schedule) in cols.schedule.iter_mut().enumerate() {
        let t = BLOCK_WORDS + i;
        cols.w[t] = add_with_carries_planes(
            &[
                &small_sigma_planes(&cols.w[t - 2], [19, 61], 6),
                &cols.w[t - 7],
                &small_sigma_planes(&cols.w[t - 15], [1, 8], 7),
                &cols.w[t - 16],
            ],
            &mut schedule.carries,
        );
    }

    // Constants are masked to the active lanes so that an absent lane stays all zero.
    let lanes = u64::MAX >> (64 - inputs.len());
    let mut unused = [0; 63];
    for (t, round) in cols.rounds.iter_mut().enumerate() {
        let (a, b, c, d) = (&cols.a_chain[t + 3], &cols.a_chain[t + 2], &cols.a_chain[t + 1], &cols.a_chain[t]);
        let (e, f, g, h) = (&cols.e_chain[t + 3], &cols.e_chain[t + 2], &cols.e_chain[t + 1], &cols.e_chain[t]);
        round.ch = array::from_fn(|bit| g[bit] ^ (e[bit] & (f[bit] ^ g[bit])));
        round.maj = array::from_fn(|bit| (a[bit] & b[bit]) ^ (a[bit] & c[bit]) ^ (b[bit] & c[bit]));
        let constant: Planes = array::from_fn(|bit| if (SHA512_K[t] >> bit) & 1 != 0 { lanes } else { 0 });
        round.t1 = add_with_carries_planes(
            &[h, &big_sigma_planes(e, [14, 18, 41]), &round.ch, &constant, &cols.w[t]],
            &mut round.t1_carries,
        );
        // The stored carry is that of T1 + S0(a); Maj is added last. The order is part of the witness.
        let new_a = add_with_carries_planes(
            &[&round.t1, &big_sigma_planes(a, [28, 34, 39]), &round.maj],
            core::slice::from_mut(&mut round.new_a_carries),
        );
        let new_e = add_planes(d, &round.t1, &mut unused);
        cols.a_chain[t + 4] = new_a;
        cols.e_chain[t + 4] = new_e;
    }
    for i in 0..STATE_WORDS {
        let chain = if i < 4 { &cols.a_chain } else { &cols.e_chain };
        cols.h_out[i] = add_planes(&chain[3 - i % 4], &chain[NUM_COMPRESSION_ROUNDS + 3 - i % 4], &mut unused);
    }
}

/// Transpose a 64 x 64 bit matrix: bit `j` of row `i` becomes bit `i` of row `j`.
fn transpose_bits(rows: &mut [u64; 64]) {
    let mut width = 32;
    let mut mask = 0x0000_0000_ffff_ffff_u64;
    while width != 0 {
        for base in (0..64).step_by(2 * width) {
            for row in base..base + width {
                let swap = ((rows[row] >> width) ^ rows[row + width]) & mask;
                rows[row] ^= swap << width;
                rows[row + width] ^= swap;
            }
        }
        width >>= 1;
        mask ^= mask << width;
    }
}

/// Add two words on bit planes, writing the carries into bits 1 through 63.
fn add_planes(x: &Planes, y: &Planes, carries: &mut [u64; 63]) -> Planes {
    let mut sum = [0; 64];
    let mut carry = 0;
    for bit in 0..63 {
        let half = x[bit] ^ y[bit];
        sum[bit] = half ^ carry;
        carry = (x[bit] & y[bit]) | (carry & half);
        carries[bit] = carry;
    }
    sum[63] = x[63] ^ y[63] ^ carry;
    sum
}

/// Add words in constraint order, storing the carries of every addition except the last.
fn add_with_carries_planes(words: &[&Planes], carries: &mut [[u64; 63]]) -> Planes {
    debug_assert_eq!(words.len(), carries.len() + 2);
    let mut partial = *words[0];
    for (word, carry) in words[1..].iter().zip(carries.iter_mut()) {
        partial = add_planes(&partial, word, carry);
    }
    add_planes(&partial, words[words.len() - 1], &mut [0; 63])
}

fn big_sigma_planes(word: &Planes, r: [usize; 3]) -> Planes {
    array::from_fn(|bit| word[(bit + r[0]) % 64] ^ word[(bit + r[1]) % 64] ^ word[(bit + r[2]) % 64])
}

fn small_sigma_planes(word: &Planes, r: [usize; 2], shift: usize) -> Planes {
    array::from_fn(|bit| {
        word[(bit + r[0]) % 64] ^ word[(bit + r[1]) % 64] ^ word.get(bit + shift).copied().unwrap_or(0)
    })
}

/// Fill one row with the witness of a single compression.
fn generate_trace_row<F: Field>(row: &mut Sha512BinaryCols<F>, input: &[u64; INPUT_WORDS]) {
    let h_in: [u64; STATE_WORDS] = array::from_fn(|i| input[BLOCK_WORDS + i]);

    let mut w = [0u64; NUM_COMPRESSION_ROUNDS];
    w[..BLOCK_WORDS].copy_from_slice(&input[..BLOCK_WORDS]);
    for (i, cols) in row.schedule.iter_mut().enumerate() {
        let t = BLOCK_WORDS + i;
        let (w_t, carries) =
            add_with_carries(&[small_sigma1(w[t - 2]), w[t - 7], small_sigma0(w[t - 15]), w[t - 16]]);
        w[t] = w_t;
        cols.carries = carries;
    }
    for (cells, word) in row.w.iter_mut().zip(w) {
        *cells = u64_to_bits_le(word);
    }

    let mut a_chain = [0u64; CHAIN_LEN];
    let mut e_chain = [0u64; CHAIN_LEN];
    a_chain[..4].copy_from_slice(&[h_in[3], h_in[2], h_in[1], h_in[0]]);
    e_chain[..4].copy_from_slice(&[h_in[7], h_in[6], h_in[5], h_in[4]]);

    for (t, cols) in row.rounds.iter_mut().enumerate() {
        let (a, b, c, d) = (a_chain[t + 3], a_chain[t + 2], a_chain[t + 1], a_chain[t]);
        let (e, f, g, h) = (e_chain[t + 3], e_chain[t + 2], e_chain[t + 1], e_chain[t]);
        let ch = (e & f) ^ (!e & g);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let (t1, t1_carries) = add_with_carries(&[h, big_sigma1(e), ch, SHA512_K[t], w[t]]);
        let (new_a, [new_a_carries]) = add_with_carries(&[t1, big_sigma0(a), maj]);
        cols.ch = u64_to_bits_le(ch);
        cols.maj = u64_to_bits_le(maj);
        cols.t1_carries = t1_carries;
        cols.t1 = u64_to_bits_le(t1);
        cols.new_a_carries = new_a_carries;
        a_chain[t + 4] = new_a;
        e_chain[t + 4] = d.wrapping_add(t1);
    }
    for (cells, word) in row.a_chain.iter_mut().zip(a_chain) {
        *cells = u64_to_bits_le(word);
    }
    for (cells, word) in row.e_chain.iter_mut().zip(e_chain) {
        *cells = u64_to_bits_le(word);
    }
    for (i, cells) in row.h_out.iter_mut().enumerate() {
        let chain = if i < 4 { &a_chain } else { &e_chain };
        *cells = u64_to_bits_le(h_in[i].wrapping_add(chain[NUM_COMPRESSION_ROUNDS + 3 - i % 4]));
    }
}

/// Add the words in order, returning the sum and the carries of every addition but the last.
fn add_with_carries<F: Field, const N: usize>(words: &[u64]) -> (u64, [[F; 63]; N]) {
    assert_eq!(words.len(), N + 2);
    let mut partial = words[0];
    let carries = array::from_fn(|j| {
        let sum = partial.wrapping_add(words[j + 1]);
        let carries = sum ^ partial ^ words[j + 1];
        partial = sum;
        array::from_fn(|i| F::from_bool((carries >> (i + 1)) & 1 == 1))
    });
    (partial.wrapping_add(words[N + 1]), carries)
}

impl<F: Field> Sha512BinaryCols<F> {
    /// The output chaining value of this row.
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

pub(crate) const fn big_sigma0(x: u64) -> u64 {
    x.rotate_right(28) ^ x.rotate_right(34) ^ x.rotate_right(39)
}

pub(crate) const fn big_sigma1(x: u64) -> u64 {
    x.rotate_right(14) ^ x.rotate_right(18) ^ x.rotate_right(41)
}

pub(crate) const fn small_sigma0(x: u64) -> u64 {
    x.rotate_right(1) ^ x.rotate_right(8) ^ (x >> 7)
}

pub(crate) const fn small_sigma1(x: u64) -> u64 {
    x.rotate_right(19) ^ x.rotate_right(61) ^ (x >> 6)
}
