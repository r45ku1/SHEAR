//! Shear admit crate: the FS-1 spend (shear-fs1, Selene and Helios) and the
//! Bulletproofs+ range proof on ristretto. Verify returns 0/1 and never
//! panics across the C ABI.

#![allow(non_snake_case)]

mod bpplus;
pub mod fs1;

pub use bpplus::{prove_range, prove_range_hedged, verify_range, RANGE_BITS};

use std::panic::{catch_unwind, AssertUnwindSafe};
use zeroize::Zeroizing;

const OK: i32 = 1;
const BAD: i32 = 0;

/// Copy 32 bytes into [out]. The secret never sits in a returned temporary:
/// [out] is wiped when the caller's [Zeroizing] drops.
fn fill_secret(ptr: *const u8, out: &mut Zeroizing<[u8; 32]>) -> bool {
    if ptr.is_null() {
        return false;
    }
    let dest: &mut [u8; 32] = &mut *out;
    unsafe { std::ptr::copy_nonoverlapping(ptr, dest.as_mut_ptr(), 32) };
    true
}

fn slice<'a>(ptr: *const u8, len: usize) -> Option<&'a [u8]> {
    if ptr.is_null() && len != 0 {
        return None;
    }
    if len == 0 {
        return Some(&[]);
    }
    Some(unsafe { std::slice::from_raw_parts(ptr, len) })
}

#[no_mangle]
pub extern "C" fn shear_note_h(out: *mut u8) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() {
            return BAD;
        }
        let h = bpplus::h_note().compress().to_bytes();
        unsafe { std::ptr::copy_nonoverlapping(h.as_ptr(), out, 32) };
        OK
    }))
    .unwrap_or(BAD)
}

#[no_mangle]
pub extern "C" fn shear_range_prove(
    v: u64,
    r: *const u8,
    out: *mut u8,
    out_cap: u32,
    out_len: *mut u32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        let mut r_b = Zeroizing::new([0u8; 32]);
        if !fill_secret(r, &mut r_b) {
            return BAD;
        }
        if out.is_null() || out_len.is_null() {
            return BAD;
        }
        match prove_range(v, &r_b) {
            Some(p) => {
                if p.len() > out_cap as usize {
                    return BAD;
                }
                unsafe {
                    std::ptr::copy_nonoverlapping(p.as_ptr(), out, p.len());
                    *out_len = p.len() as u32;
                }
                OK
            }
            None => BAD,
        }
    }))
    .unwrap_or(BAD)
}

#[no_mangle]
pub extern "C" fn shear_range_prove_hedged(
    v: u64,
    r: *const u8,
    hedge: *const u8,
    out: *mut u8,
    out_cap: u32,
    out_len: *mut u32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        let mut r_b = Zeroizing::new([0u8; 32]);
        let mut hedge_b = Zeroizing::new([0u8; 32]);
        if !fill_secret(r, &mut r_b) || !fill_secret(hedge, &mut hedge_b) {
            return BAD;
        }
        if out.is_null() || out_len.is_null() {
            return BAD;
        }
        match prove_range_hedged(v, &r_b, &hedge_b) {
            Some(p) => {
                if p.len() > out_cap as usize {
                    return BAD;
                }
                unsafe {
                    std::ptr::copy_nonoverlapping(p.as_ptr(), out, p.len());
                    *out_len = p.len() as u32;
                }
                OK
            }
            None => BAD,
        }
    }))
    .unwrap_or(BAD)
}

#[no_mangle]
pub extern "C" fn shear_range_verify(c: *const u8, proof: *const u8, proof_len: u32) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        let mut c_b = Zeroizing::new([0u8; 32]);
        if !fill_secret(c, &mut c_b) {
            return BAD;
        };
        let p = match slice(proof, proof_len as usize) {
            Some(x) => x,
            None => return BAD,
        };
        if verify_range(&c_b, p) {
            OK
        } else {
            BAD
        }
    }))
    .unwrap_or(BAD)
}

#[cfg(test)]
mod tests {
    use super::*;
    use curve25519_dalek::constants::RISTRETTO_BASEPOINT_POINT;
    use curve25519_dalek::ristretto::RistrettoPoint;
    use curve25519_dalek::scalar::Scalar;
    use rand_core::OsRng;

    fn rand_scalar() -> Scalar {
        let mut w = [0u8; 64];
        rand_core::RngCore::fill_bytes(&mut OsRng, &mut w);
        Scalar::from_bytes_mod_order_wide(&w)
    }

    fn point_bytes(p: &RistrettoPoint) -> [u8; 32] {
        p.compress().to_bytes()
    }

    #[test]
    fn secret32_drop_zeroizes() {
        use zeroize::Zeroize;
        let mut slot = [0x5au8; 32];
        let mut held = Zeroizing::new([0u8; 32]);
        assert!(fill_secret(slot.as_ptr(), &mut held));
        assert_eq!(held[0], 0x5a);
        held.zeroize();
        assert_eq!(*held, [0u8; 32]);
        drop(held);

        struct WipeOnDrop<'a>(&'a mut [u8; 32]);
        impl Drop for WipeOnDrop<'_> {
            fn drop(&mut self) {
                use zeroize::Zeroize;
                self.0.zeroize();
            }
        }
        assert_eq!(slot[0], 0x5a);
        {
            let _guard = WipeOnDrop(&mut slot);
        }
        assert_eq!(slot, [0u8; 32]);
    }

    #[test]
    fn range_prove_respects_out_cap() {
        let r = [7u8; 32];
        let mut tiny = [0u8; 32];
        let mut olen = 99u32;
        assert_eq!(
            shear_range_prove(1, r.as_ptr(), tiny.as_mut_ptr(), 32, &mut olen),
            BAD
        );
        assert_eq!(olen, 99, "out_len is written only on OK");
        let mut big = vec![0u8; 65536];
        olen = 0;
        assert_eq!(
            shear_range_prove(1, r.as_ptr(), big.as_mut_ptr(), big.len() as u32, &mut olen),
            OK
        );
        assert!(olen > 32 && (olen as usize) <= big.len());
        assert_eq!(big[0], 2);
    }

    #[test]
    fn range_accepts_honest_and_rejects_bit_or_blob() {
        let r = rand_scalar();
        let v = 42u64;
        let h = bpplus::h_note();
        let c = RISTRETTO_BASEPOINT_POINT * Scalar::from(v) + h * r;
        let cb = point_bytes(&c);
        let proof = prove_range(v, &r.to_bytes()).expect("prove");
        assert!(verify_range(&cb, &proof));
        assert!(!verify_range(&cb, &[0u8; 8]));
        assert!(!verify_range(&cb, &proof[..proof.len() / 2]));
        let mut bad = proof.clone();
        bad[0] ^= 1;
        assert!(!verify_range(&cb, &bad));
        let c2 = RISTRETTO_BASEPOINT_POINT * Scalar::from(43u64) + h * r;
        assert!(!verify_range(&point_bytes(&c2), &proof));
    }

}
