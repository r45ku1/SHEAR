//! The narrow SHA-512 circuit: one round per row, 80 rows per compression, rows linked by
//! next-row constraints. Checked against FIPS 180-4 answers, the wide circuit, and tampering.
use core::borrow::{Borrow, BorrowMut};

use p3_air::{
    AirLayout, BaseAir, check_all_constraints, check_constraints, get_max_constraint_degree, get_symbolic_constraints,
};
use p3_binary_field::{BinaryField128, Gf2};
use p3_field::{Field, PrimeCharacteristicRing};
use p3_matrix::Matrix;
use p3_matrix::dense::RowMajorMatrix;
use rand::rngs::SmallRng;
use rand::{RngExt, SeedableRng};
use shear_sha512_air::{
    INPUT_WORDS, NUM_SHA512_ROUND_COLS, NUM_SHA512_ROUND_NEXT_COLS, ROWS_PER_COMPRESSION, SHA384_IV, SHA512_IV,
    Sha512BinaryCols, Sha512RoundAir, Sha512RoundCols, generate_binary_trace_rows, generate_round_trace_packed,
    generate_round_trace_rows,
};

type F = BinaryField128;
type RowEdit = fn(&mut Sha512RoundCols<F>);

fn random_inputs(n: usize, seed: u64) -> Vec<[u64; INPUT_WORDS]> {
    let mut rng = SmallRng::seed_from_u64(seed);
    (0..n).map(|_| rng.random()).collect()
}

fn single_block_input(message: &[u8], iv: &[u64; 8]) -> [u64; INPUT_WORDS] {
    assert!(message.len() <= 111);
    let mut bytes = [0u8; 128];
    bytes[..message.len()].copy_from_slice(message);
    bytes[message.len()] = 0x80;
    bytes[112..].copy_from_slice(&(message.len() as u128 * 8).to_be_bytes());
    core::array::from_fn(|i| {
        if i < 16 { u64::from_be_bytes(bytes[8 * i..8 * i + 8].try_into().unwrap()) } else { iv[i - 16] }
    })
}

fn hex(state: &[u64]) -> String {
    state.iter().map(|w| format!("{w:016x}")).collect()
}

/// The output of compression `j`, read from its last round row.
fn output(trace: &RowMajorMatrix<F>, j: usize) -> [u64; 8] {
    let row = trace.row_slice(ROWS_PER_COMPRESSION * j + ROWS_PER_COMPRESSION - 1).unwrap();
    let row: &Sha512RoundCols<F> = (*row).borrow();
    row.compression_output()
}

/// Constraint failures of a three-compression, 256-row trace after `mutate` edits row `r`.
fn failures_after_edit(r: usize, mutate: impl FnOnce(&mut Sha512RoundCols<F>)) -> usize {
    let air = Sha512RoundAir::default();
    let mut trace = generate_round_trace_rows::<F>(&random_inputs(3, 11), 8);
    mutate(trace.row_mut(r).borrow_mut());
    check_all_constraints(&air, &trace, &[], None).failures.len()
}

#[test]
fn fips_180_known_answers_from_the_last_round_row() {
    let inputs = [single_block_input(b"abc", &SHA512_IV), single_block_input(b"abc", &SHA384_IV)];
    let trace = generate_round_trace_rows::<F>(&inputs, 8);
    assert_eq!(trace.height(), 256);
    check_constraints(&Sha512RoundAir::default(), &trace, &[]);
    assert_eq!(
        hex(&output(&trace, 0)),
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a\
         2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
    );
    assert_eq!(
        hex(&output(&trace, 1)[..6]),
        "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed\
         8086072ba1e7cc2358baeca134c825a7"
    );
}

#[test]
fn outputs_match_the_wide_circuit_and_every_shape_satisfies_the_constraints() {
    // (compressions, log rows): one with idle rows after it, a full 256, and 6 in 512.
    for (n, log_rows) in [(1, 7), (3, 8), (6, 9)] {
        let inputs = random_inputs(n, 100 + n as u64);
        let trace = generate_round_trace_rows::<F>(&inputs, log_rows);
        check_constraints(&Sha512RoundAir::default(), &trace, &[]);
        check_constraints(&Sha512RoundAir::assuming_boolean_trace(), &trace, &[]);
        let mut padded = inputs.clone();
        padded.resize(n.next_power_of_two(), [0; INPUT_WORDS]);
        let wide = generate_binary_trace_rows::<F>(padded, 0);
        for j in 0..n {
            let row = wide.row_slice(j).unwrap();
            let row: &Sha512BinaryCols<F> = (*row).borrow();
            assert_eq!(output(&trace, j), row.compression_output(), "compression {j} of {n}");
        }
    }
}

#[test]
#[should_panic(expected = "do not fit")]
fn refuses_more_compressions_than_fit_with_an_idle_last_row() {
    generate_round_trace_rows::<F>(&random_inputs(2, 1), 7);
}

#[test]
fn width_degree_and_constraint_count_match_symbolic_evaluation() {
    assert_eq!(NUM_SHA512_ROUND_COLS, 3_403);
    assert_eq!(NUM_SHA512_ROUND_NEXT_COLS, 2_129);
    let layout = AirLayout { main_width: NUM_SHA512_ROUND_COLS, ..Default::default() };
    for (air, count) in [
        (Sha512RoundAir::default(), 3_997 + 2_048),
        (Sha512RoundAir::assuming_boolean_trace(), 3_997),
    ] {
        assert_eq!(<Sha512RoundAir as BaseAir<F>>::width(&air), 3_403);
        assert_eq!(
            <Sha512RoundAir as BaseAir<F>>::main_next_row_columns(&air),
            (0..3_403).collect::<Vec<_>>(),
            "a complete next-row view: the prover batches it, a partial one costs a reduction per column"
        );
        let constraints = get_symbolic_constraints::<F, _>(&air, layout);
        assert_eq!(constraints.len(), count);
        assert_eq!(<Sha512RoundAir as BaseAir<F>>::num_constraints(&air), Some(count));
        let degree = get_max_constraint_degree::<F, _>(&air, layout, 1 << 8);
        // Degree 2 in the trace cells. The prover also counts the row selector on the idle
        // rule, so the hint is 3; a hint of 2 is refused when proving (measured).
        assert_eq!(degree, 2);
        assert_eq!(<Sha512RoundAir as BaseAir<F>>::max_constraint_degree(&air), Some(3));
    }
}

#[test]
fn packed_trace_matches_every_dense_column() {
    let inputs = random_inputs(3, 5);
    let dense = generate_round_trace_rows::<F>(&inputs, 8);
    let packed = generate_round_trace_packed::<Gf2>(&inputs, 8);
    assert_eq!(packed.width(), NUM_SHA512_ROUND_COLS);
    assert_eq!(packed.height(), 4);
    for row in 0..256 {
        for column in 0..NUM_SHA512_ROUND_COLS {
            let bit = (packed.values[(row / 64) * NUM_SHA512_ROUND_COLS + column] >> (row % 64)) & 1;
            assert_eq!(F::from_bool(bit != 0), dense.values[row * NUM_SHA512_ROUND_COLS + column]);
        }
    }
}

#[test]
fn an_untouched_trace_has_no_failures() {
    assert_eq!(failures_after_edit(100, |_| {}), 0);
}

#[test]
fn rejects_one_flipped_bit_in_every_kind_of_column() {
    // Row 100 is round 20 of the second compression.
    let flips: [(&str, RowEdit); 15] = [
        ("state a", |row| row.state[0][0] += F::ONE),
        ("state h", |row| row.state[7][63] += F::ONE),
        ("schedule window, current word", |row| row.w[0][5] += F::ONE),
        ("schedule window, last word", |row| row.w[15][63] += F::ONE),
        ("carried chaining value", |row| row.h_in[3][17] += F::ONE),
        ("schedule carry", |row| row.sched_carries[1][62] += F::ONE),
        ("new schedule word", |row| row.w_new[63] += F::ONE),
        ("ch", |row| row.ch[9] += F::ONE),
        ("maj", |row| row.maj[63] += F::ONE),
        ("t1 carry", |row| row.t1_carries[2][62] += F::ONE),
        ("t1", |row| row.t1[0] += F::ONE),
        ("new a carry", |row| row.new_a_carries[13] += F::ONE),
        ("new a", |row| row.new_a[63] += F::ONE),
        ("new e", |row| row.new_e[0] += F::ONE),
        ("output", |row| row.h_out[7][63] += F::ONE),
    ];
    for (name, flip) in flips {
        assert!(failures_after_edit(100, flip) > 0, "{name}");
    }
}

#[test]
fn rejects_a_broken_round_sequence() {
    // A round that claims another round's constant.
    assert!(failures_after_edit(100, |row| row.flags.swap(20, 21)) > 0);
    // A round row turned idle, and an idle row turned into a round.
    assert!(
        failures_after_edit(100, |row| {
            row.flags[20] = F::ZERO;
            row.idle = F::ONE;
        }) > 0
    );
    assert!(failures_after_edit(250, |row| row.idle = F::ZERO) > 0);
    assert!(
        failures_after_edit(250, |row| {
            row.idle = F::ZERO;
            row.flags[0] = F::ONE;
        }) > 0,
        "idle is absorbing"
    );
    // Two flags at once, and a flag that is not a bit.
    assert!(failures_after_edit(100, |row| row.flags[40] = F::ONE) > 0);
    assert!(failures_after_edit(100, |row| row.flags[20] = F::GENERATOR) > 0);
    // The first row must be round 0.
    assert!(failures_after_edit(0, |row| row.flags.swap(0, 1)) > 0);
}

#[test]
fn rejects_a_chaining_value_that_differs_from_the_round_0_state() {
    // Row 80 is round 0 of the second compression: h_in must equal the working state there.
    assert!(failures_after_edit(80, |row| row.h_in[0][0] += F::ONE) > 0);
    assert!(failures_after_edit(80, |row| row.state[4][1] += F::ONE) > 0);
    // The last round row: its output and its inputs are still pinned.
    assert!(failures_after_edit(159, |row| row.h_out[0][0] += F::ONE) > 0);
    assert!(failures_after_edit(159, |row| row.h_in[7][63] += F::ONE) > 0);
}

#[test]
fn rejects_a_cell_that_is_not_a_bit() {
    let x = F::GENERATOR;
    assert!(failures_after_edit(80, |row| row.w[15][3] = x) > 0);
    assert!(failures_after_edit(80, |row| row.state[2][9] = x) > 0);
    assert!(failures_after_edit(250, |row| row.h_in[2][9] = x) > 0, "an idle row is checked too");
    assert!(failures_after_edit(100, |row| row.maj[63] = x) > 0);
}
