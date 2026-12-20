// COMPARABLE ONLY, not the ruled design: the same 2-in 2-out spend shape with an algebraic hash
// (Poseidon2 over the BN254 scalar field, one field element per digest) in place of SHA-384.
// It exists to measure what an algebraic hash would save. The public values are computed from
// the witness and returned, so the tree root is the root of the witness path (input 1 is a
// dummy): the hash work and the constraint count are those of a real spend.
use poseidon2::bn254::permutation::{t4, t8};

global DEPTH: u32 = 40;

struct SpendInput {
    sk: Field,
    d: Field,
    value: u64,
    rho: Field,
    r: Field,
    index_bits: [bool; DEPTH],
    siblings: [Field; DEPTH],
    dummy: bool,
}

struct SpendOutput {
    addr: Field,
    value: u64,
    r: Field,
}

fn h2(tag: Field, a: Field, b: Field) -> Field {
    t4([tag, a, b, 0])[0]
}

fn note_commit(value: u64, addr: Field, rho: Field, r: Field) -> Field {
    t8([5, value as Field, addr, rho, r, 0, 0, 0])[0]
}

// Returns anchor, nf0, nf1, cm0, cm1.
fn main(fee: pub u64, digest: pub Field, inputs: [SpendInput; 2], outputs: [SpendOutput; 2]) -> pub [Field; 5] {
    let mut nfs: [Field; 2] = [0; 2];
    let mut roots: [Field; 2] = [0; 2];
    let mut sum_in: Field = 0;
    for i in 0..2 {
        let w = inputs[i];
        let nk = h2(2, w.sk, 0);
        let addr = h2(4, nk, w.d);
        let mut node = note_commit(w.value, addr, w.rho, w.r);
        for l in 0..DEPTH {
            let s = w.siblings[l];
            let (left, right) = if w.index_bits[l] { (s, node) } else { (node, s) };
            node = h2(9, left, right);
        }
        roots[i] = node;
        assert(!w.dummy | (w.value == 0), "dummy_value");
        nfs[i] = h2(6, nk, w.rho);
        sum_in += w.value as Field;
    }
    let anchor = roots[0];
    assert(!inputs[0].dummy, "input 0 is the real one in this comparable");
    assert(inputs[1].dummy | (roots[1] == anchor), "membership");
    let mut cms: [Field; 2] = [0; 2];
    let mut sum_out: Field = fee as Field;
    for i in 0..2 {
        let w = outputs[i];
        let rho = t4([7, nfs[0], nfs[1], i as Field])[0];
        cms[i] = note_commit(w.value, w.addr, rho, w.r);
        sum_out += w.value as Field;
    }
    assert(sum_in == sum_out, "balance");
    assert(digest == digest);
    [anchor, nfs[0], nfs[1], cms[0], cms[1]]
}
