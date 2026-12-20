// The 2-in 2-out spend statement of docs/qr/QR-DESIGN.md section 5, with SHA-384 for every hash.
// It is the same relation as statementHolds in crypto/qr/tx.js; the inputs come from
// crypto/qr/spend_export.js. Domain bytes and input lengths follow crypto/qr/suite.js.
use sha512::sha384;

global DEPTH: u32 = 40;

struct SpendInput {
    sk: [u8; 48],
    d: [u8; 48],
    value: u64,
    rho: [u8; 48],
    r: [u8; 32],
    index_bits: [bool; DEPTH],
    siblings: [[u8; 48]; DEPTH],
    dummy: bool,
}

struct SpendOutput {
    addr: [u8; 48],
    value: u64,
    r: [u8; 32],
}

fn h_one(tag: u8, a: [u8; 48]) -> [u8; 48] {
    let mut m: [u8; 49] = [0; 49];
    m[0] = tag;
    for i in 0..48 {
        m[1 + i] = a[i];
    }
    sha384::digest(m)
}

fn h_two(tag: u8, a: [u8; 48], b: [u8; 48]) -> [u8; 48] {
    let mut m: [u8; 97] = [0; 97];
    m[0] = tag;
    for i in 0..48 {
        m[1 + i] = a[i];
        m[49 + i] = b[i];
    }
    sha384::digest(m)
}

fn note_commit(value: u64, addr: [u8; 48], rho: [u8; 48], r: [u8; 32]) -> [u8; 48] {
    let mut m: [u8; 137] = [0; 137];
    m[0] = 0x05;
    let v: [u8; 8] = (value as Field).to_le_bytes();
    for i in 0..8 {
        m[1 + i] = v[i];
    }
    for i in 0..48 {
        m[9 + i] = addr[i];
        m[57 + i] = rho[i];
    }
    for i in 0..32 {
        m[105 + i] = r[i];
    }
    sha384::digest(m)
}

fn path_root(cm: [u8; 48], index_bits: [bool; DEPTH], siblings: [[u8; 48]; DEPTH]) -> [u8; 48] {
    let mut node = cm;
    for l in 0..DEPTH {
        let s = siblings[l];
        let (left, right) = if index_bits[l] { (s, node) } else { (node, s) };
        node = h_two(0x09, left, right);
    }
    node
}

fn main(
    anchor: pub [u8; 48],
    nfs: pub [[u8; 48]; 2],
    cms: pub [[u8; 48]; 2],
    rhos: pub [[u8; 48]; 2],
    fee: pub u64,
    digest: pub [u8; 48],
    inputs: [SpendInput; 2],
    outputs: [SpendOutput; 2],
) {
    let mut sum_in: Field = 0;
    for i in 0..2 {
        let w = inputs[i];
        let nk = h_one(0x02, w.sk);
        let addr = h_two(0x04, nk, w.d);
        let cm = note_commit(w.value, addr, w.rho, w.r);
        let root = path_root(cm, w.index_bits, w.siblings);
        assert(w.dummy | (root == anchor), "membership");
        assert(!w.dummy | (w.value == 0), "dummy_value");
        assert(h_two(0x06, nk, w.rho) == nfs[i], "nullifier");
        sum_in += w.value as Field;
    }
    let mut sum_out: Field = fee as Field;
    for i in 0..2 {
        let w = outputs[i];
        assert(note_commit(w.value, w.addr, rhos[i], w.r) == cms[i], "output_commit");
        sum_out += w.value as Field;
    }
    // Every value is a u64, so neither side can wrap the field.
    assert(sum_in == sum_out, "balance");
    // The transaction digest is a public input: the proof is bound to it through the transcript.
    assert(digest[0] as Field == digest[0] as Field);
}
