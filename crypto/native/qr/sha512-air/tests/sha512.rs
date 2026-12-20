//! The SHA-512 circuit against FIPS 180-4 answers and an independent compression, and its
//! constraints against honest and tampered traces.
use core::borrow::{Borrow, BorrowMut};

use p3_air::{BaseAir, check_all_constraints, check_constraints};
use p3_binary_field::{BinaryField128, Gf2};
use p3_field::{Field, PrimeCharacteristicRing};
use p3_matrix::Matrix;
use rand::rngs::SmallRng;
use rand::{RngExt, SeedableRng};
use shear_sha512_air::{
    INPUT_WORDS, NUM_SHA512_BINARY_COLS, SHA384_IV, SHA512_IV, SHA512_K, Sha512BinaryAir,
    Sha512BinaryCols, generate_binary_trace_packed, generate_binary_trace_rows,
};

type F = BinaryField128;
type RowEdit = fn(&mut Sha512BinaryCols<F>);

/// SHA-512 compression written straight from FIPS 180-4 section 6.4, on whole words.
fn reference_compress(input: &[u64; INPUT_WORDS]) -> [u64; 8] {
    let mut w = [0u64; 80];
    w[..16].copy_from_slice(&input[..16]);
    for t in 16..80 {
        let s0 = w[t - 15].rotate_right(1) ^ w[t - 15].rotate_right(8) ^ (w[t - 15] >> 7);
        let s1 = w[t - 2].rotate_right(19) ^ w[t - 2].rotate_right(61) ^ (w[t - 2] >> 6);
        w[t] = w[t - 16].wrapping_add(s0).wrapping_add(w[t - 7]).wrapping_add(s1);
    }
    let h: [u64; 8] = core::array::from_fn(|i| input[16 + i]);
    let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
    for t in 0..80 {
        let big1 = e.rotate_right(14) ^ e.rotate_right(18) ^ e.rotate_right(41);
        let ch = (e & f) ^ (!e & g);
        let t1 = hh.wrapping_add(big1).wrapping_add(ch).wrapping_add(SHA512_K[t]).wrapping_add(w[t]);
        let big0 = a.rotate_right(28) ^ a.rotate_right(34) ^ a.rotate_right(39);
        let t2 = big0.wrapping_add((a & b) ^ (a & c) ^ (b & c));
        (hh, g, f, e, d, c, b, a) = (g, f, e, d.wrapping_add(t1), c, b, a, t1.wrapping_add(t2));
    }
    let out = [a, b, c, d, e, f, g, hh];
    core::array::from_fn(|i| h[i].wrapping_add(out[i]))
}

/// The single padded block of a message of at most 111 bytes, with the given initial value.
fn single_block_input(message: &[u8], iv: &[u64; 8]) -> [u64; INPUT_WORDS] {
    assert!(message.len() <= 111);
    let mut bytes = [0u8; 128];
    bytes[..message.len()].copy_from_slice(message);
    bytes[message.len()] = 0x80;
    bytes[112..].copy_from_slice(&(message.len() as u128 * 8).to_be_bytes());
    core::array::from_fn(|i| {
        if i < 16 {
            u64::from_be_bytes(bytes[8 * i..8 * i + 8].try_into().unwrap())
        } else {
            iv[i - 16]
        }
    })
}

fn hex(state: &[u64]) -> String {
    state.iter().map(|w| format!("{w:016x}")).collect()
}

/// Generate a trace for `inputs`, check its constraints, and return the output of every row.
fn trace_outputs(inputs: &[[u64; INPUT_WORDS]]) -> Vec<[u64; 8]> {
    let air = Sha512BinaryAir::default();
    let trace = generate_binary_trace_rows::<F>(inputs.to_vec(), 0);
    check_constraints(&air, &trace, &[]);
    (0..trace.height())
        .map(|r| {
            let row = trace.row_slice(r).unwrap();
            let row: &Sha512BinaryCols<F> = (*row).borrow();
            row.compression_output()
        })
        .collect()
}

fn random_inputs(n: usize, seed: u64) -> Vec<[u64; INPUT_WORDS]> {
    let mut rng = SmallRng::seed_from_u64(seed);
    (0..n).map(|_| rng.random()).collect()
}

/// Constraint failures of a random two-row trace after `mutate` edits row 1.
fn failures_after_edit(mutate: impl FnOnce(&mut Sha512BinaryCols<F>)) -> usize {
    let air = Sha512BinaryAir::default();
    let mut trace = generate_binary_trace_rows::<F>(random_inputs(2, 7), 0);
    mutate(trace.row_mut(1).borrow_mut());
    let failures = check_all_constraints(&air, &trace, &[], None).failures;
    assert!(failures.iter().all(|failure| failure.row == 1));
    failures.len()
}

#[test]
fn fips_180_known_answers_for_sha512_and_sha384() {
    let inputs = [
        single_block_input(b"abc", &SHA512_IV),
        single_block_input(b"abc", &SHA384_IV),
    ];
    let out = trace_outputs(&inputs);
    assert_eq!(
        hex(&out[0]),
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a\
         2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
    );
    assert_eq!(
        hex(&out[1][..6]),
        "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed\
         8086072ba1e7cc2358baeca134c825a7"
    );
}

#[test]
fn random_and_boundary_inputs_match_the_reference_compression() {
    let mut inputs = random_inputs(5, 1);
    inputs.push([0; INPUT_WORDS]);
    inputs.push([u64::MAX; INPUT_WORDS]);
    inputs.push(core::array::from_fn(|i| 1u64 << (5 * i % 64)));
    let out = trace_outputs(&inputs);
    for (input, got) in inputs.iter().zip(out) {
        assert_eq!(got, reference_compress(input));
    }
}

#[test]
fn width_and_hints() {
    let air = Sha512BinaryAir::default();
    assert_eq!(NUM_SHA512_BINARY_COLS, 59_968);
    assert_eq!(<Sha512BinaryAir as BaseAir<F>>::width(&air), 59_968);
    assert!(<Sha512BinaryAir as BaseAir<F>>::main_next_row_columns(&air).is_empty());
    assert_eq!(<Sha512BinaryAir as BaseAir<F>>::max_constraint_degree(&air), Some(2));
    assert_eq!(<Sha512BinaryAir as BaseAir<F>>::num_constraints(&air), Some(58_432 + 1_536));
    let lean = Sha512BinaryAir::assuming_boolean_trace();
    assert_eq!(<Sha512BinaryAir as BaseAir<F>>::num_constraints(&lean), Some(58_432));
    assert!(<Sha512BinaryAir as BaseAir<F>>::assumes_boolean_trace(&lean));
}

#[test]
fn packed_trace_matches_every_dense_column() {
    for height in [1usize, 2, 64, 128] {
        let inputs = random_inputs(height, height as u64);
        let dense = generate_binary_trace_rows::<F>(inputs.clone(), 0);
        let packed = generate_binary_trace_packed::<Gf2>(inputs);
        assert_eq!(packed.width(), NUM_SHA512_BINARY_COLS);
        assert_eq!(packed.height(), height.div_ceil(64));
        for row in 0..height {
            for column in 0..NUM_SHA512_BINARY_COLS {
                let bit = (packed.values[(row / 64) * NUM_SHA512_BINARY_COLS + column] >> (row % 64)) & 1;
                assert_eq!(
                    F::from_bool(bit != 0),
                    dense.values[row * NUM_SHA512_BINARY_COLS + column],
                    "height {height}, row {row}, column {column}"
                );
            }
        }
        if height < 64 {
            assert!(packed.values.iter().all(|word| word >> height == 0));
        }
    }
}

#[test]
fn an_untouched_trace_has_no_failures() {
    assert_eq!(failures_after_edit(|_| {}), 0);
}

#[test]
fn rejects_one_flipped_bit_in_every_kind_of_column() {
    let flips: [(&str, RowEdit); 14] = [
        ("ch", |row| row.rounds[5].ch[9] += F::ONE),
        ("ch top bit", |row| row.rounds[79].ch[63] += F::ONE),
        ("maj", |row| row.rounds[40].maj[63] += F::ONE),
        ("t1 carry", |row| row.rounds[17].t1_carries[2][62] += F::ONE),
        ("t1", |row| row.rounds[79].t1[0] += F::ONE),
        ("new a carry", |row| row.rounds[31].new_a_carries[13] += F::ONE),
        ("schedule carry", |row| row.schedule[63].carries[1][5] += F::ONE),
        ("a chain, first round", |row| row.a_chain[4][0] += F::ONE),
        ("a chain, last round", |row| row.a_chain[83][63] += F::ONE),
        ("e chain", |row| row.e_chain[44][33] += F::ONE),
        ("chaining value in", |row| row.e_chain[0][63] += F::ONE),
        ("schedule word", |row| row.w[16][40] += F::ONE),
        ("message word", |row| row.w[15][63] += F::ONE),
        ("output", |row| row.h_out[7][63] += F::ONE),
    ];
    for (name, flip) in flips {
        assert!(failures_after_edit(flip) > 0, "{name}");
    }
}

#[test]
fn rejects_a_cell_that_is_not_a_bit() {
    let x = F::GENERATOR;
    assert!(x != F::ZERO && x != F::ONE);
    assert!(failures_after_edit(|row| row.w[3][7] = x) > 0);
    assert!(failures_after_edit(|row| row.a_chain[2][0] = x) > 0);
    // A witness cell is pinned by the constraint that defines it, at the top bit too.
    assert!(failures_after_edit(|row| row.rounds[9].t1_carries[0][62] = x) > 0);
    assert!(failures_after_edit(|row| row.rounds[50].maj[63] = x) > 0);
}

#[test]
#[should_panic(expected = "characteristic 2")]
fn generator_rejects_odd_characteristic() {
    generate_binary_trace_rows::<p3_baby_bear::BabyBear>(random_inputs(1, 3), 0);
}
