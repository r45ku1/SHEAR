//! Prove SHA-512 compressions and print the harness report.
//! usage: shear-qr-measure <wide|narrow> <log_rows> <log_inv_rate> <security_bits> <keccak|blake3>
//! wide: one compression per row. narrow: one round per row, as many compressions as fit.
use p3_binary_field::{BinaryField128, Gf2};
use p3_examples::binary::{Backend, BinaryProofOptions, HashFamily, prove_boolean_air_with_backend};
use p3_sumcheck::layout::Table;
use rand::rngs::SmallRng;
use rand::{RngExt, SeedableRng};
use shear_sha512_air::{
    INPUT_WORDS, ROWS_PER_COMPRESSION, Sha512BinaryAir, Sha512RoundAir, generate_round_trace_packed,
};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let num = |i: usize| args[i].parse::<usize>().expect("number");
    let (log_rows, log_inv_rate, security_bits) = (num(2), num(3), num(4));
    let hash = match args[5].as_str() {
        "keccak" => HashFamily::Keccak256,
        "blake3" => HashFamily::Blake3,
        other => panic!("unknown hash {other}"),
    };
    let options = BinaryProofOptions { log_inv_rate, security_bits, hash, ..Default::default() };
    let backend = Backend::preferred();
    let result = match args[1].as_str() {
        "wide" => {
            let air = Sha512BinaryAir::assuming_boolean_trace();
            let words = air.generate_random_trace_packed::<Gf2>(1 << log_rows);
            println!("Compressions: {}", 1usize << log_rows);
            prove_boolean_air_with_backend(&air, Table::<BinaryField128>::from_packed_bits(words, log_rows), options, backend)
        }
        "narrow" => {
            let air = Sha512RoundAir::assuming_boolean_trace();
            let count = ((1usize << log_rows) - 1) / ROWS_PER_COMPRESSION;
            let mut rng = SmallRng::seed_from_u64(1);
            let inputs: Vec<[u64; INPUT_WORDS]> = (0..count).map(|_| rng.random()).collect();
            let words = generate_round_trace_packed::<Gf2>(&inputs, log_rows);
            println!("Compressions: {count}");
            prove_boolean_air_with_backend(&air, Table::<BinaryField128>::from_packed_bits(words, log_rows), options, backend)
        }
        other => panic!("unknown layout {other}"),
    };
    match result {
        Ok(report) => print!("{report}"),
        Err(error) => {
            eprintln!("proof failed: {error}");
            std::process::exit(1);
        }
    }
}
