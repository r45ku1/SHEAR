//! The token launchpad's Rust core (src/launchpad.rs; R167, docs/qr/R09-QUILL-TOKEN-SPEC.md):
//! the shared vector crypto/vectors/qr_launchpad.txt (made by crypto/qr/token.js), the wiping of
//! secrets, and every check of a creation and a later issuance, through the Rust functions and
//! through the C interface the wallet calls.

use sha2::{Digest, Sha384};
use shear_qr_wallet::launchpad::*;
use zeroize::{Zeroize, Zeroizing};

fn unhex(s: &str) -> Vec<u8> {
    (0..s.len() / 2).map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).expect("hex")).collect()
}
fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}
fn a<const N: usize>(s: &str) -> [u8; N] {
    unhex(s).try_into().expect("length")
}

fn vector() -> String {
    std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../vectors/qr_launchpad.txt")).expect("crypto/vectors/qr_launchpad.txt")
}

#[test]
fn the_shared_vector_holds_rust_to_the_javascript_rule() {
    let v = vector();
    let mut counts = [0usize; 6];
    for line in v.lines() {
        let (kind, rest) = line.split_once(' ').expect("kind");
        match kind {
            "words" => {
                let (n, sum) = rest.split_once(' ').unwrap();
                assert_eq!(words().len(), n.parse::<usize>().unwrap());
                assert_eq!(hex(&Sha384::digest(WORDS_TEXT.as_bytes())), sum);
                counts[0] += 1;
            }
            "she" => assert_eq!(hex(&she_asset()), rest),
            "phrase" => {
                let mut p = rest.splitn(3, ' ');
                let (e, s, text) = (a::<32>(p.next().unwrap()), p.next().unwrap(), p.next().unwrap());
                assert_eq!(phrase(&e).as_str(), text);
                assert_eq!(*phrase_entropy(text).unwrap(), e);
                assert_eq!(hex(&creator_secret(&e)[..]), s);
                counts[1] += 1;
            }
            "phraseok" => {
                let (e, text) = rest.split_once(' ').unwrap();
                assert_eq!(hex(&phrase_entropy(text).unwrap()[..]), e);
                counts[2] += 1;
            }
            "phrasefault" => {
                let (f, text) = rest.split_once(' ').unwrap();
                assert_eq!(phrase_entropy(text).map(|_| ()).unwrap_err().reason(), f, "{text}");
                counts[3] += 1;
            }
            "name" => {
                let (n, f) = rest.split_once(' ').unwrap();
                let got = name_fault(&unhex(n)).map(|x| x.reason()).unwrap_or("ok");
                assert_eq!(got, f, "name {n}");
                counts[4] += 1;
            }
            "token" => {
                let t: Vec<&str> = rest.split(' ').collect();
                let fp = fingerprint(&a::<48>(t[0]), t[1].as_bytes()).unwrap();
                assert_eq!(hex(&fp), t[2]);
                assert_eq!(hex(&token_tag(&fp, t[1].as_bytes()).unwrap()), t[3]);
                counts[5] += 1;
            }
            other => panic!("unknown vector line {other}"),
        }
    }
    assert_eq!(counts, [1, 3, 1, 6, 17, 9]);
}

// The secret, the phrase and its bytes are each held in a buffer that is wiped when dropped.
fn wiped_on_drop<T: Zeroize>(_: &Zeroizing<T>) {}

#[test]
fn every_secret_buffer_is_wiped_when_dropped() {
    let e = [9u8; 32];
    let text = phrase(&e);
    wiped_on_drop(text.buffer());
    let back = phrase_entropy(&text).unwrap();
    wiped_on_drop(&back);
    let s = creator_secret(&back);
    wiped_on_drop(&s);
    // Zeroizing wipes in place: the very buffer that held the secret reads zero afterwards.
    let mut held = creator_secret(&e);
    assert_ne!(*held, [0u8; 48]);
    held.zeroize();
    assert_eq!(*held, [0u8; 48]);
}

#[test]
fn a_refused_phrase_writes_no_secret_through_the_c_interface() {
    let good = phrase(&[5u8; 32]);
    let mut words: Vec<&str> = good.split(' ').collect();
    let last = words[23];
    words[23] = if last == "abbey" { "ability" } else { "abbey" };
    for bad in [words.join(" "), words[..23].join(" "), "\u{00e9}t\u{00e9} ".repeat(24)] {
        let mut out = [0xaau8; 48];
        let code = unsafe { shear_qr_wallet::launchpad::shear_lp_phrase_secret(bad.as_ptr(), bad.len() as u32, out.as_mut_ptr()) };
        assert!(code >= 10, "{bad}: {code}");
        assert_eq!(out, [0xaau8; 48], "nothing written");
    }
    let mut out = [0u8; 48];
    assert_eq!(unsafe { shear_lp_phrase_secret(good.as_ptr(), good.len() as u32, out.as_mut_ptr()) }, 0);
    assert_eq!(out, *creator_secret(&[5u8; 32]));
    let mut text = [0u8; PHRASE_TEXT_MAX];
    let mut n = 0u32;
    assert_eq!(unsafe { shear_lp_phrase([5u8; 32].as_ptr(), text.as_mut_ptr(), text.len() as u32, &mut n) }, 0);
    assert_eq!(&text[..n as usize], good.as_bytes());
    assert_eq!(unsafe { shear_lp_phrase([5u8; 32].as_ptr(), text.as_mut_ptr(), 10, &mut n) }, Fault::Args as i32);
}

fn secret(k: u8) -> [u8; 48] {
    *creator_secret(&[k; 32])
}

fn creation(s: &[u8; 48], name: &str, max: u64, amount: u64) -> Creation {
    let fp = fingerprint(s, name.as_bytes()).unwrap();
    Creation { name: name.as_bytes().to_vec(), decimals: 8, max, fingerprint: fp, tag: token_tag(&fp, name.as_bytes()).unwrap(), amount, levy: LEVY_CAP_RHO }
}

#[test]
fn she_and_rho_are_never_a_tokens_name() {
    let s = secret(1);
    for name in ["SHE", "RHO"] {
        assert_eq!(name_fault(name.as_bytes()), Some(Fault::NameReserved));
        assert_eq!(fingerprint(&s, name.as_bytes()), Err(Fault::NameReserved));
        let c = Creation { name: name.as_bytes().to_vec(), decimals: 0, max: 1, fingerprint: [0; 48], tag: [0; 48], amount: 1, levy: LEVY_CAP_RHO };
        assert_eq!(creation_fault(&Registry::new(), &c), Err(Fault::NameReserved));
    }
    for name in ["she", "Rho", "SH\u{0395}", "S-H-E-"] {
        assert_eq!(name_fault(name.as_bytes()), Some(Fault::Name), "{name}");
    }
}

#[test]
fn the_maximum_is_one_to_two_to_the_63_minus_one_and_never_passed() {
    let s = secret(2);
    let r = Registry::new();
    assert_eq!(MAX_SUPPLY, 9_223_372_036_854_775_807);
    assert_eq!(creation_fault(&r, &creation(&s, "BIG", MAX_SUPPLY, 1)), Ok(()));
    assert_eq!(creation_fault(&r, &creation(&s, "BIG", MAX_SUPPLY + 1, 1)), Err(Fault::Max));
    assert_eq!(creation_fault(&r, &creation(&s, "BIG", u64::MAX, 1)), Err(Fault::Max));
    assert_eq!(creation_fault(&r, &creation(&s, "BIG", 0, 1)), Err(Fault::Max));
    assert_eq!(creation_fault(&r, &creation(&s, "BIG", 10, 11)), Err(Fault::Supply));
    assert_eq!(creation_fault(&r, &creation(&s, "BIG", 10, 0)), Err(Fault::Amount));

    let mut r = Registry::new();
    let c = creation(&s, "GOLD", 1000, 400);
    r.create(&c).unwrap();
    let issue = |amount| Issue { tag: c.tag, amount, levy: LEVY_CAP_RHO, carries_fixed: false };
    assert_eq!(r.issue(&issue(601), &s), Err(Fault::Supply));
    assert_eq!(r.issue(&issue(u64::MAX), &s), Err(Fault::Supply), "no wrap");
    r.issue(&issue(600), &s).unwrap();
    assert_eq!(r.by_name(b"GOLD").unwrap().issued, 1000);
    assert_eq!(r.issue(&issue(1), &s), Err(Fault::Supply));

    // A full token at the largest maximum cannot wrap either.
    let mut r = Registry::new();
    let c = creation(&s, "TOP", MAX_SUPPLY, MAX_SUPPLY);
    r.create(&c).unwrap();
    assert_eq!(r.issue(&Issue { tag: c.tag, amount: u64::MAX, levy: LEVY_CAP_RHO, carries_fixed: false }, &s), Err(Fault::Supply));
}

#[test]
fn every_creation_and_issuance_pays_exactly_the_levy_ceiling() {
    let s = secret(3);
    let r = Registry::new();
    for levy in [0, 1, LEVY_CAP_RHO - 1, LEVY_CAP_RHO + 1, 2 * LEVY_CAP_RHO] {
        let mut c = creation(&s, "FEE", 10, 1);
        c.levy = levy;
        assert_eq!(creation_fault(&r, &c), Err(Fault::Levy), "{levy}");
    }
    let mut r = Registry::new();
    let c = creation(&s, "FEE", 10, 1);
    r.create(&c).unwrap();
    assert_eq!(issue_fault(&r, &Issue { tag: c.tag, amount: 1, levy: LEVY_CAP_RHO - 1, carries_fixed: false }, &s), Err(Fault::Levy));
    assert_eq!(issue_fault(&r, &Issue { tag: c.tag, amount: 1, levy: LEVY_CAP_RHO, carries_fixed: false }, &s), Ok(()));
}

#[test]
fn decimals_are_zero_to_eighteen_and_a_later_issuance_carries_none_of_name_decimals_or_maximum() {
    let s = secret(4);
    let r = Registry::new();
    let mut c = creation(&s, "DEC", 10, 1);
    c.decimals = 18;
    assert_eq!(creation_fault(&r, &c), Ok(()));
    c.decimals = 19;
    assert_eq!(creation_fault(&r, &c), Err(Fault::Decimals));
    let code = unsafe { shear_lp_creation_fault(std::ptr::null(), 0, c.name.as_ptr(), c.name.len() as u32, 256, 10, 1, LEVY_CAP_RHO, c.fingerprint.as_ptr(), c.tag.as_ptr()) };
    assert_eq!(code, Fault::Decimals as i32, "no truncation of 256 to 0");
    let mut r = Registry::new();
    c.decimals = 2;
    r.create(&c).unwrap();
    assert_eq!(issue_fault(&r, &Issue { tag: c.tag, amount: 1, levy: LEVY_CAP_RHO, carries_fixed: true }, &s), Err(Fault::Fixed));
}

#[test]
fn a_name_is_taken_once_and_a_tag_must_be_the_one_worked_out() {
    let (s1, s2) = (secret(5), secret(6));
    let mut r = Registry::new();
    r.create(&creation(&s1, "ONCE", 10, 1)).unwrap();
    // Whoever the second creator is (R09 2.1).
    assert_eq!(creation_fault(&r, &creation(&s2, "ONCE", 10, 1)), Err(Fault::NameTaken));
    assert_eq!(creation_fault(&r, &creation(&s1, "ONCE", 10, 1)), Err(Fault::NameTaken));
    let mut c = creation(&s2, "OTHER", 10, 1);
    c.tag = r.by_name(b"ONCE").unwrap().tag;
    assert_eq!(creation_fault(&r, &c), Err(Fault::Tag), "a creation that shows another token's tag");
    c.tag = she_asset();
    assert_eq!(creation_fault(&r, &c), Err(Fault::Asset));
}

#[test]
fn vortice_no_mint_no_issuance_under_she_and_only_the_creator_issues() {
    assert!(VORTICE_NO_MINT);
    let (s, other) = (secret(7), secret(8));
    let mut r = Registry::new();
    let c = creation(&s, "MINE", 100, 1);
    r.create(&c).unwrap();
    let mut i = Issue { tag: she_asset(), amount: 1, levy: LEVY_CAP_RHO, carries_fixed: false };
    assert_eq!(issue_fault(&r, &i, &s), Err(Fault::Asset));
    let code = unsafe { shear_lp_issue_fault(r.encode().as_ptr(), r.encode().len() as u32, she_asset().as_ptr(), 1, LEVY_CAP_RHO, 0, s.as_ptr()) };
    assert_eq!(code, Fault::Asset as i32);
    i.tag = [7; 48];
    assert_eq!(issue_fault(&r, &i, &s), Err(Fault::Unknown));
    i.tag = c.tag;
    assert_eq!(issue_fault(&r, &i, &other), Err(Fault::Auth));
    assert_eq!(issue_fault(&r, &i, &s), Ok(()));
    // No token tag of any creator and name is SHE's.
    for k in 0..32u8 {
        let f = fingerprint(&secret(k % 4), format!("T{k:02}").as_bytes()).unwrap();
        assert_ne!(token_tag(&f, format!("T{k:02}").as_bytes()).unwrap(), she_asset());
    }
}

#[test]
fn issued_totals_only_rise_and_a_registry_that_breaks_a_rule_is_refused() {
    let s = secret(9);
    let mut r = Registry::new();
    for (n, max) in [("BETA", 50u64), ("ALPHA", 9), ("GAMMA", 7)] {
        r.create(&creation(&s, n, max, 1)).unwrap();
    }
    let names: Vec<&[u8]> = r.entries().iter().map(|e| e.name.as_slice()).collect();
    assert_eq!(names, [&b"ALPHA"[..], b"BETA", b"GAMMA"], "name order");
    let mut last = 0;
    let tag = r.by_name(b"BETA").unwrap().tag;
    for _ in 0..5 {
        let _ = r.issue(&Issue { tag, amount: 10, levy: LEVY_CAP_RHO, carries_fixed: false }, &s);
        let now = r.by_name(b"BETA").unwrap().issued;
        assert!(now >= last);
        last = now;
    }
    // Created with 1, four issues of 10 taken, the fifth (to 51) refused as past the maximum.
    assert_eq!(last, 41);
    assert_eq!(r.issue(&Issue { tag, amount: 9, levy: LEVY_CAP_RHO, carries_fixed: false }, &s), Ok(()));
    assert_eq!(r.by_name(b"BETA").unwrap().issued, 50);
    let bytes = r.encode();
    assert_eq!(Registry::decode(&bytes).unwrap(), r);
    let mut bad = bytes.clone();
    bad[1 + NAME_MAX] ^= 1; // a tag not worked out from its fingerprint and name
    assert_eq!(Registry::decode(&bad), Err(Fault::Registry));
    let mut over = bytes.clone();
    let at = ENTRY_BYTES + 1 + NAME_MAX + 96 + 1 + 8; // BETA's issued total past its maximum
    over[at..at + 8].copy_from_slice(&51u64.to_le_bytes());
    assert_eq!(Registry::decode(&over), Err(Fault::Registry));
    let mut none = bytes.clone();
    none[at..at + 8].copy_from_slice(&0u64.to_le_bytes()); // a token is created with at least 1 issued
    assert_eq!(Registry::decode(&none), Err(Fault::Registry), "issued total 0");
    let mut swapped = bytes[ENTRY_BYTES..2 * ENTRY_BYTES].to_vec();
    swapped.extend_from_slice(&bytes[..ENTRY_BYTES]);
    assert_eq!(Registry::decode(&swapped), Err(Fault::Registry), "out of name order");
    assert_eq!(Registry::decode(&bytes[..ENTRY_BYTES - 1]), Err(Fault::Registry));
}

#[test]
fn a_wallet_finds_only_its_own_tokens() {
    let (s, other) = (secret(10), secret(11));
    let mut r = Registry::new();
    r.create(&creation(&s, "AAA", 5, 1)).unwrap();
    r.create(&creation(&other, "BBB", 5, 1)).unwrap();
    r.create(&creation(&s, "CCC", 5, 1)).unwrap();
    assert_eq!(discover(&r, &s), vec![0, 2]);
    let bytes = r.encode();
    let mut out = [9u8; 3];
    assert_eq!(unsafe { shear_lp_discover(bytes.as_ptr(), bytes.len() as u32, s.as_ptr(), out.as_mut_ptr(), 3) }, 0);
    assert_eq!(out, [1, 0, 1]);
    assert_eq!(unsafe { shear_lp_discover(bytes.as_ptr(), bytes.len() as u32, s.as_ptr(), out.as_mut_ptr(), 2) }, Fault::Args as i32);
}
