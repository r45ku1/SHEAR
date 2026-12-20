//! HQC-1 behind three C functions. All randomness comes from the caller (the node draws it from
//! the system), so every function here is a pure function of its inputs: the official vectors
//! check the very functions the node calls.
//!
//! A secret key, a shared secret, and the seed and message a key or secret is made from are
//! held in `Zeroizing`: wiped when they go out of scope, on every way out, a panic included.

use hqc_kem::hqc128;
use zeroize::Zeroizing;

pub const PUBLIC_KEY: usize = 2241;
pub const SECRET_KEY: usize = 2321;
pub const CIPHERTEXT: usize = 4433;
pub const SHARED_SECRET: usize = 32;
pub const SEED: usize = 32;
pub const MESSAGE: usize = 16;
pub const SALT: usize = 16;

/// A key pair from a 32-byte seed.
pub fn keygen(seed: &[u8; SEED]) -> ([u8; PUBLIC_KEY], Zeroizing<[u8; SECRET_KEY]>) {
    let (ek, dk) = hqc128::generate_key_deterministic(seed);
    let mut pk = [0u8; PUBLIC_KEY];
    let mut sk = Zeroizing::new([0u8; SECRET_KEY]);
    pk.copy_from_slice(ek.as_ref());
    sk.copy_from_slice(dk.as_ref());
    (pk, sk)
}

/// A ciphertext to a public key and the secret it carries, from a 16-byte message and a 16-byte salt.
pub fn encaps(pk: &[u8], m: &[u8; MESSAGE], salt: &[u8; SALT]) -> Option<([u8; CIPHERTEXT], Zeroizing<[u8; SHARED_SECRET]>)> {
    let ek = hqc128::EncapsulationKey::try_from(pk).ok()?;
    let (c, s) = ek.encapsulate_deterministic(m, salt).ok()?;
    let mut ct = [0u8; CIPHERTEXT];
    let mut ss = Zeroizing::new([0u8; SHARED_SECRET]);
    ct.copy_from_slice(c.as_ref());
    ss.copy_from_slice(s.as_ref());
    Some((ct, ss))
}

/// The secret a ciphertext carries. A ciphertext that was not made to this key gives a secret
/// too (another one): that is the scheme's rule, so nothing is learnt from a refusal.
pub fn decaps(sk: &[u8], ct: &[u8]) -> Option<Zeroizing<[u8; SHARED_SECRET]>> {
    let dk = hqc128::DecapsulationKey::try_from(sk).ok()?;
    let c = hqc128::Ciphertext::try_from(ct).ok()?;
    let s = dk.decapsulate(&c);
    let mut ss = Zeroizing::new([0u8; SHARED_SECRET]);
    ss.copy_from_slice(s.as_ref());
    Some(ss)
}

fn guarded(f: impl FnOnce() -> Option<()> + std::panic::UnwindSafe) -> i32 {
    match std::panic::catch_unwind(f) {
        Ok(Some(())) => 0,
        Ok(None) => 1,
        Err(_) => 2,
    }
}

/// # Safety
/// `seed` is 32 readable bytes; `pk` is 2241 and `sk` 2321 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_hqc1_keygen(seed: *const u8, pk: *mut u8, sk: *mut u8) -> i32 {
    if seed.is_null() || pk.is_null() || sk.is_null() {
        return 1;
    }
    let seed = Zeroizing::new(unsafe { *(seed as *const [u8; SEED]) });
    guarded(move || {
        let (p, s) = keygen(&seed);
        unsafe {
            std::ptr::copy_nonoverlapping(p.as_ptr(), pk, PUBLIC_KEY);
            std::ptr::copy_nonoverlapping(s.as_ptr(), sk, SECRET_KEY);
        }
        Some(())
    })
}

/// # Safety
/// `pk` is 2241, `m` 16 and `salt` 16 readable bytes; `ct` is 4433 and `ss` 32 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_hqc1_encaps(pk: *const u8, m: *const u8, salt: *const u8, ct: *mut u8, ss: *mut u8) -> i32 {
    if pk.is_null() || m.is_null() || salt.is_null() || ct.is_null() || ss.is_null() {
        return 1;
    }
    let pk: [u8; PUBLIC_KEY] = unsafe { *(pk as *const [u8; PUBLIC_KEY]) };
    let m = Zeroizing::new(unsafe { *(m as *const [u8; MESSAGE]) });
    let salt: [u8; SALT] = unsafe { *(salt as *const [u8; SALT]) };
    guarded(move || {
        let (c, s) = encaps(&pk, &m, &salt)?;
        unsafe {
            std::ptr::copy_nonoverlapping(c.as_ptr(), ct, CIPHERTEXT);
            std::ptr::copy_nonoverlapping(s.as_ptr(), ss, SHARED_SECRET);
        }
        Some(())
    })
}

/// # Safety
/// `sk` is 2321 and `ct` 4433 readable bytes; `ss` is 32 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_hqc1_decaps(sk: *const u8, ct: *const u8, ss: *mut u8) -> i32 {
    if sk.is_null() || ct.is_null() || ss.is_null() {
        return 1;
    }
    let sk = Zeroizing::new(unsafe { *(sk as *const [u8; SECRET_KEY]) });
    let ct: [u8; CIPHERTEXT] = unsafe { *(ct as *const [u8; CIPHERTEXT]) };
    guarded(move || {
        let s = decaps(&sk[..], &ct)?;
        unsafe {
            std::ptr::copy_nonoverlapping(s.as_ptr(), ss, SHARED_SECRET);
        }
        Some(())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use shake::{ExtendableOutput, Update, XofReader};

    fn unhex(s: &str) -> Vec<u8> {
        (0..s.len() / 2).map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).expect("hex")).collect()
    }

    /// The official HQC-1 vectors, all 100, through the C functions the node calls. A vector's
    /// randomness is SHAKE256(seed, 0x00): 32 bytes for the key pair, then message and salt.
    #[test]
    fn official_vectors() {
        let text = include_str!("../kat/hqc-1.rsp");
        let field = |block: &str, name: &str| -> Vec<u8> {
            let line = block.lines().find(|l| l.starts_with(&format!("{name} = "))).expect("field");
            unhex(line[name.len() + 3..].trim())
        };
        let blocks: Vec<&str> = text.split("count = ").skip(1).collect();
        assert_eq!(blocks.len(), 100);
        for block in blocks {
            let mut xof = shake::Shake256::default();
            xof.update(&field(block, "seed"));
            xof.update(&[0u8]);
            let mut drawn = [0u8; 64];
            xof.finalize_xof().read(&mut drawn);
            let (mut pk, mut sk, mut ct, mut ss, mut opened) = ([0u8; PUBLIC_KEY], [0u8; SECRET_KEY], [0u8; CIPHERTEXT], [0u8; SHARED_SECRET], [0u8; SHARED_SECRET]);
            unsafe {
                assert_eq!(shear_hqc1_keygen(drawn.as_ptr(), pk.as_mut_ptr(), sk.as_mut_ptr()), 0);
                assert_eq!(shear_hqc1_encaps(pk.as_ptr(), drawn[32..].as_ptr(), drawn[48..].as_ptr(), ct.as_mut_ptr(), ss.as_mut_ptr()), 0);
                assert_eq!(shear_hqc1_decaps(sk.as_ptr(), ct.as_ptr(), opened.as_mut_ptr()), 0);
            }
            assert_eq!(pk.to_vec(), field(block, "pk"));
            assert_eq!(sk.to_vec(), field(block, "sk"));
            assert_eq!(ct.to_vec(), field(block, "ct"));
            assert_eq!(ss.to_vec(), field(block, "ss"));
            assert_eq!(opened, ss);
        }
    }

    #[test]
    fn a_changed_ciphertext_opens_to_another_secret() {
        let (pk, sk) = keygen(&[7u8; SEED]);
        let (mut ct, ss) = encaps(&pk, &[1u8; MESSAGE], &[2u8; SALT]).expect("made");
        assert_eq!(decaps(&sk[..], &ct).map(|s| *s), Some(*ss));
        ct[100] ^= 1;
        assert_ne!(decaps(&sk[..], &ct).map(|s| *s), Some(*ss));
        assert!(decaps(&sk[1..], &ct).is_none());
        assert!(encaps(&pk[1..], &[1u8; MESSAGE], &[2u8; SALT]).is_none());
    }
}
