//! Note delivery for the wallet (owner ruling C-1069): the same rule as crypto/qr/note_seal.js.
//!
//! A ciphertext is the sender's one-time X25519 key (32), the HQC-1 ciphertext (4433), the sealed
//! note fields and memo slot (392) and the ChaCha20-Poly1305 tag (16): 4873 bytes. The key is the
//! first 32 bytes of SHA-384(0xf0 || X25519 secret || HQC secret || one-time key || HQC ciphertext
//! || owner's X25519 key || owner's HQC key); the nonce is zero, as every key is used once.
//!
//! The same library gives the wallet's end of the peer link (crypto/qr/link.js) its primitives:
//! X25519 and ChaCha20-Poly1305 below, HQC-1 from the HQC crate's C interface.
//!
//! All randomness comes from the caller, so every function is a pure function of its inputs and
//! the shared vector checks the very functions the wallet calls. Secrets are held in `Zeroizing`
//! and wiped on every way out.

use chacha20poly1305::aead::{AeadInPlace, KeyInit};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce, Tag};
use curve25519_dalek::montgomery::MontgomeryPoint;
use sha2::{Digest, Sha384};
use shear_qr_hqc as hqc;
use zeroize::Zeroizing;

/// The token launchpad's core (R167): the creator phrase and secret, fingerprints, token tags and
/// the checks of a creation and a later issuance.
pub mod launchpad;

pub const X25519: usize = 32;
pub const PLAIN: usize = 8 + 48 + 48 + 32 + MEMO_SLOT;
pub const MEMO_SLOT: usize = 256;
pub const TAG: usize = 16;
pub const CT: usize = X25519 + hqc::CIPHERTEXT + PLAIN + TAG;
pub const SEED: usize = 32;
pub const EPH: usize = 32;

const NOTE_KEY: u8 = 0xf0;
const DELIVER_X: u8 = 0xf1;
const DELIVER_H: u8 = 0xf2;

fn sha384(domain: u8, parts: &[&[u8]]) -> Zeroizing<[u8; 48]> {
    let mut h = Sha384::new();
    h.update([domain]);
    for p in parts {
        h.update(p);
    }
    let mut out = Zeroizing::new([0u8; 48]);
    out.copy_from_slice(&h.finalize());
    out
}

/// One index's delivery keys: X25519 secret and public key, HQC-1 public and secret key.
pub struct DeliveryKeys {
    pub x_secret: Zeroizing<[u8; X25519]>,
    pub x_public: [u8; X25519],
    pub hqc_public: [u8; hqc::PUBLIC_KEY],
    pub hqc_secret: Zeroizing<[u8; hqc::SECRET_KEY]>,
}

pub fn delivery_keys(seed: &[u8; SEED], index: u32) -> DeliveryKeys {
    let i = index.to_le_bytes();
    let xd = sha384(DELIVER_X, &[seed, &i]);
    let hd = sha384(DELIVER_H, &[seed, &i]);
    let mut x_secret = Zeroizing::new([0u8; X25519]);
    x_secret.copy_from_slice(&xd[..X25519]);
    let mut hqc_seed = Zeroizing::new([0u8; hqc::SEED]);
    hqc_seed.copy_from_slice(&hd[..hqc::SEED]);
    let (hqc_public, hqc_secret) = hqc::keygen(&hqc_seed);
    let x_public = MontgomeryPoint::mul_base_clamped(*x_secret).to_bytes();
    DeliveryKeys { x_secret, x_public, hqc_public, hqc_secret }
}

fn x_shared(secret: &[u8; X25519], peer: &[u8]) -> Option<Zeroizing<[u8; X25519]>> {
    let mut p = [0u8; X25519];
    p.copy_from_slice(peer.get(..X25519)?);
    let s = Zeroizing::new(MontgomeryPoint(p).mul_clamped(*secret).to_bytes());
    if s.iter().all(|&b| b == 0) {
        return None;
    }
    Some(s)
}

fn note_key(x: &[u8], h: &[u8], e: &[u8], c: &[u8], xpk: &[u8], hpk: &[u8]) -> Zeroizing<[u8; 32]> {
    let d = sha384(NOTE_KEY, &[x, h, e, c, xpk, hpk]);
    let mut k = Zeroizing::new([0u8; 32]);
    k.copy_from_slice(&d[..32]);
    k
}

/// Seal `plain` (value, asset, diversifier, blind, memo slot) to the owner's two public keys.
pub fn seal(x_public: &[u8; X25519], hqc_public: &[u8; hqc::PUBLIC_KEY], plain: &[u8; PLAIN], eph: &[u8; EPH], m: &[u8; hqc::MESSAGE], salt: &[u8; hqc::SALT]) -> Option<[u8; CT]> {
    if !slot_ok(&plain[PLAIN - MEMO_SLOT..]) {
        return None;
    }
    let e = MontgomeryPoint::mul_base_clamped(*eph).to_bytes();
    let xs = x_shared(eph, x_public)?;
    let (c, hs) = hqc::encaps(hqc_public, m, salt)?;
    let key = note_key(&xs[..], &hs[..], &e, &c, x_public, hqc_public);
    let mut body = Zeroizing::new(*plain);
    let tag = ChaCha20Poly1305::new(Key::from_slice(&key[..])).encrypt_in_place_detached(Nonce::from_slice(&[0u8; 12]), b"", &mut body[..]).ok()?;
    let mut ct = [0u8; CT];
    ct[..X25519].copy_from_slice(&e);
    ct[X25519..X25519 + hqc::CIPHERTEXT].copy_from_slice(&c);
    ct[X25519 + hqc::CIPHERTEXT..CT - TAG].copy_from_slice(&body[..]);
    ct[CT - TAG..].copy_from_slice(&tag);
    Some(ct)
}

/// The memo slot has one form: a length byte up to 255, the memo, zeros to the end.
fn slot_ok(slot: &[u8]) -> bool {
    let len = slot[0] as usize;
    slot.len() == MEMO_SLOT && slot[1 + len..].iter().all(|&b| b == 0)
}

/// Open a ciphertext with one index's keys: the note fields and memo slot, or None when it is not
/// this wallet's, was changed anywhere, or its memo slot is not in its one form.
pub fn open(keys: &DeliveryKeys, ct: &[u8]) -> Option<Zeroizing<[u8; PLAIN]>> {
    if ct.len() != CT {
        return None;
    }
    let e = &ct[..X25519];
    let c = &ct[X25519..X25519 + hqc::CIPHERTEXT];
    let xs = x_shared(&keys.x_secret, e)?;
    let hs = hqc::decaps(&keys.hqc_secret[..], c)?;
    let key = note_key(&xs[..], &hs[..], e, c, &keys.x_public, &keys.hqc_public);
    let mut body = Zeroizing::new([0u8; PLAIN]);
    body.copy_from_slice(&ct[X25519 + hqc::CIPHERTEXT..CT - TAG]);
    ChaCha20Poly1305::new(Key::from_slice(&key[..]))
        .decrypt_in_place_detached(Nonce::from_slice(&[0u8; 12]), b"", &mut body[..], Tag::from_slice(&ct[CT - TAG..]))
        .ok()?;
    if !slot_ok(&body[PLAIN - MEMO_SLOT..]) {
        return None;
    }
    Some(body)
}

fn guarded(f: impl FnOnce() -> Option<()> + std::panic::UnwindSafe) -> i32 {
    match std::panic::catch_unwind(f) {
        Ok(Some(())) => 0,
        Ok(None) => 1,
        Err(_) => 2,
    }
}

/// # Safety
/// `seed` is 32 readable bytes; `x_secret` and `x_public` 32, `hqc_public` 2241 and `hqc_secret`
/// 2321 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_qr_delivery_keys(seed: *const u8, index: u32, x_secret: *mut u8, x_public: *mut u8, hqc_public: *mut u8, hqc_secret: *mut u8) -> i32 {
    if seed.is_null() || x_secret.is_null() || x_public.is_null() || hqc_public.is_null() || hqc_secret.is_null() {
        return 1;
    }
    let seed = Zeroizing::new(unsafe { *(seed as *const [u8; SEED]) });
    guarded(move || {
        let k = delivery_keys(&seed, index);
        unsafe {
            std::ptr::copy_nonoverlapping(k.x_secret.as_ptr(), x_secret, X25519);
            std::ptr::copy_nonoverlapping(k.x_public.as_ptr(), x_public, X25519);
            std::ptr::copy_nonoverlapping(k.hqc_public.as_ptr(), hqc_public, hqc::PUBLIC_KEY);
            std::ptr::copy_nonoverlapping(k.hqc_secret.as_ptr(), hqc_secret, hqc::SECRET_KEY);
        }
        Some(())
    })
}

/// # Safety
/// `x_public` 32, `hqc_public` 2241, `plain` 392, `eph` 32, `m` 16 and `salt` 16 readable bytes;
/// `ct` 4873 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_qr_note_seal(x_public: *const u8, hqc_public: *const u8, plain: *const u8, eph: *const u8, m: *const u8, salt: *const u8, ct: *mut u8) -> i32 {
    if x_public.is_null() || hqc_public.is_null() || plain.is_null() || eph.is_null() || m.is_null() || salt.is_null() || ct.is_null() {
        return 1;
    }
    let xpk: [u8; X25519] = unsafe { *(x_public as *const [u8; X25519]) };
    let hpk: [u8; hqc::PUBLIC_KEY] = unsafe { *(hqc_public as *const [u8; hqc::PUBLIC_KEY]) };
    let plain = Zeroizing::new(unsafe { *(plain as *const [u8; PLAIN]) });
    let eph = Zeroizing::new(unsafe { *(eph as *const [u8; EPH]) });
    let m = Zeroizing::new(unsafe { *(m as *const [u8; hqc::MESSAGE]) });
    let salt: [u8; hqc::SALT] = unsafe { *(salt as *const [u8; hqc::SALT]) };
    guarded(move || {
        let out = seal(&xpk, &hpk, &plain, &eph, &m, &salt)?;
        unsafe { std::ptr::copy_nonoverlapping(out.as_ptr(), ct, CT) };
        Some(())
    })
}

/// 0: opened, the fields written to `plain`; 1: not this wallet's (or changed, or not in form).
///
/// # Safety
/// `x_secret` and `x_public` 32, `hqc_public` 2241, `hqc_secret` 2321 and `ct` 4873 readable
/// bytes; `plain` 392 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_qr_note_open(x_secret: *const u8, x_public: *const u8, hqc_public: *const u8, hqc_secret: *const u8, ct: *const u8, plain: *mut u8) -> i32 {
    if x_secret.is_null() || x_public.is_null() || hqc_public.is_null() || hqc_secret.is_null() || ct.is_null() || plain.is_null() {
        return 1;
    }
    let keys = DeliveryKeys {
        x_secret: Zeroizing::new(unsafe { *(x_secret as *const [u8; X25519]) }),
        x_public: unsafe { *(x_public as *const [u8; X25519]) },
        hqc_public: unsafe { *(hqc_public as *const [u8; hqc::PUBLIC_KEY]) },
        hqc_secret: Zeroizing::new(unsafe { *(hqc_secret as *const [u8; hqc::SECRET_KEY]) }),
    };
    let ct: Vec<u8> = unsafe { std::slice::from_raw_parts(ct, CT) }.to_vec();
    guarded(move || {
        let body = open(&keys, &ct)?;
        unsafe { std::ptr::copy_nonoverlapping(body.as_ptr(), plain, PLAIN) };
        Some(())
    })
}

// The peer link's primitives (crypto/qr/link.js, QR-DESIGN section 33), for the wallet's end of
// the link (wallet/lib/qr/qr_link.dart): X25519 key pairs and shared secrets, and
// ChaCha20-Poly1305 with a 12-byte nonce and a 16-byte tag. HQC-1 is the HQC crate's own C
// interface (shear_hqc1_keygen and shear_hqc1_decaps), linked in. The key schedule and the frame
// rules are in Dart; randomness always comes from the caller.

/// The X25519 public key of a 32-byte secret (clamped, RFC 7748).
pub fn x25519_public(secret: &[u8; X25519]) -> [u8; X25519] {
    MontgomeryPoint::mul_base_clamped(*secret).to_bytes()
}

/// Seal `buf` in place with ChaCha20-Poly1305: the tag is returned. RFC 8439.
pub fn aead_seal_in_place(key: &[u8; 32], nonce: &[u8; 12], ad: &[u8], buf: &mut [u8]) -> Option<[u8; TAG]> {
    let tag = ChaCha20Poly1305::new(Key::from_slice(key)).encrypt_in_place_detached(Nonce::from_slice(nonce), ad, buf).ok()?;
    let mut out = [0u8; TAG];
    out.copy_from_slice(&tag);
    Some(out)
}

/// Open `buf` in place: None, and `buf` all zeros, when the tag does not check.
pub fn aead_open_in_place(key: &[u8; 32], nonce: &[u8; 12], ad: &[u8], buf: &mut [u8], tag: &[u8; TAG]) -> Option<()> {
    let ok = ChaCha20Poly1305::new(Key::from_slice(key)).decrypt_in_place_detached(Nonce::from_slice(nonce), ad, buf, Tag::from_slice(tag)).is_ok();
    if !ok {
        buf.fill(0);
        return None;
    }
    Some(())
}

/// # Safety
/// `secret` is 32 readable bytes; `public` 32 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_qr_x25519_public(secret: *const u8, public: *mut u8) -> i32 {
    if secret.is_null() || public.is_null() {
        return 1;
    }
    let secret = Zeroizing::new(unsafe { *(secret as *const [u8; X25519]) });
    guarded(move || {
        let p = x25519_public(&secret);
        unsafe { std::ptr::copy_nonoverlapping(p.as_ptr(), public, X25519) };
        Some(())
    })
}

/// 0: the shared secret written to `shared`; 1: refused (the all-zero secret of a point of small
/// order), nothing written.
///
/// # Safety
/// `secret` and `peer` are 32 readable bytes; `shared` 32 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_qr_x25519_shared(secret: *const u8, peer: *const u8, shared: *mut u8) -> i32 {
    if secret.is_null() || peer.is_null() || shared.is_null() {
        return 1;
    }
    let secret = Zeroizing::new(unsafe { *(secret as *const [u8; X25519]) });
    let peer: [u8; X25519] = unsafe { *(peer as *const [u8; X25519]) };
    guarded(move || {
        let s = x_shared(&secret, &peer)?;
        unsafe { std::ptr::copy_nonoverlapping(s.as_ptr(), shared, X25519) };
        Some(())
    })
}

/// `out` gets `len` sealed bytes and then the 16-byte tag.
///
/// # Safety
/// `key` 32, `nonce` 12, `ad` `ad_len` and `plain` `len` readable bytes (either may be null when
/// its length is 0); `out` `len + 16` writable bytes, not overlapping the inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_qr_aead_seal(key: *const u8, nonce: *const u8, ad: *const u8, ad_len: u32, plain: *const u8, len: u32, out: *mut u8) -> i32 {
    let (ad_len, len) = (ad_len as usize, len as usize);
    if key.is_null() || nonce.is_null() || out.is_null() || (ad.is_null() && ad_len > 0) || (plain.is_null() && len > 0) {
        return 1;
    }
    let key = Zeroizing::new(unsafe { *(key as *const [u8; 32]) });
    let nonce: [u8; 12] = unsafe { *(nonce as *const [u8; 12]) };
    guarded(move || {
        let ad: &[u8] = if ad_len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(ad, ad_len) } };
        let buf = unsafe { std::slice::from_raw_parts_mut(out, len + TAG) };
        if len > 0 {
            buf[..len].copy_from_slice(unsafe { std::slice::from_raw_parts(plain, len) });
        }
        let tag = aead_seal_in_place(&key, &nonce, ad, &mut buf[..len])?;
        buf[len..].copy_from_slice(&tag);
        Some(())
    })
}

/// 0: `out` gets the `len - 16` opened bytes; 1: the tag does not check (or `len` is under 16),
/// and `out` is all zeros.
///
/// # Safety
/// `key` 32, `nonce` 12, `ad` `ad_len` and `sealed` `len` readable bytes (`ad` may be null when
/// `ad_len` is 0); `out` `len - 16` writable bytes (at least one), not overlapping the inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_qr_aead_open(key: *const u8, nonce: *const u8, ad: *const u8, ad_len: u32, sealed: *const u8, len: u32, out: *mut u8) -> i32 {
    let (ad_len, len) = (ad_len as usize, len as usize);
    if key.is_null() || nonce.is_null() || sealed.is_null() || out.is_null() || (ad.is_null() && ad_len > 0) || len < TAG {
        return 1;
    }
    let key = Zeroizing::new(unsafe { *(key as *const [u8; 32]) });
    let nonce: [u8; 12] = unsafe { *(nonce as *const [u8; 12]) };
    guarded(move || {
        let ad: &[u8] = if ad_len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(ad, ad_len) } };
        let sealed = unsafe { std::slice::from_raw_parts(sealed, len) };
        let n = len - TAG;
        let mut tag = [0u8; TAG];
        tag.copy_from_slice(&sealed[n..]);
        let buf = unsafe { std::slice::from_raw_parts_mut(out, n) };
        buf.copy_from_slice(&sealed[..n]);
        aead_open_in_place(&key, &nonce, ad, buf, &tag)
    })
}

#[cfg(test)]
mod link_tests {
    use super::*;

    fn unhex(s: &str) -> Vec<u8> {
        (0..s.len() / 2).map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).expect("hex")).collect()
    }
    fn a32(s: &str) -> [u8; 32] {
        unhex(s).try_into().expect("32 bytes")
    }

    // RFC 7748, section 5.2 (scalar and u-coordinate) and section 6.1 (Alice and Bob).
    #[test]
    fn x25519_known_answers_rfc7748() {
        for (k, u, out) in [
            ("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4", "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c", "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552"),
            ("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d", "e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493", "95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957"),
        ] {
            let mut s = [0u8; 32];
            assert_eq!(unsafe { shear_qr_x25519_shared(a32(k).as_ptr(), a32(u).as_ptr(), s.as_mut_ptr()) }, 0);
            assert_eq!(s, a32(out));
        }
        let (a, b) = (a32("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"), a32("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"));
        let (mut pa, mut pb) = ([0u8; 32], [0u8; 32]);
        assert_eq!(unsafe { shear_qr_x25519_public(a.as_ptr(), pa.as_mut_ptr()) }, 0);
        assert_eq!(unsafe { shear_qr_x25519_public(b.as_ptr(), pb.as_mut_ptr()) }, 0);
        assert_eq!(pa, a32("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"));
        assert_eq!(pb, a32("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"));
        let k = a32("4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742");
        let (mut ka, mut kb) = ([0u8; 32], [0u8; 32]);
        assert_eq!(unsafe { shear_qr_x25519_shared(a.as_ptr(), pb.as_ptr(), ka.as_mut_ptr()) }, 0);
        assert_eq!(unsafe { shear_qr_x25519_shared(b.as_ptr(), pa.as_ptr(), kb.as_mut_ptr()) }, 0);
        assert_eq!((ka, kb), (k, k));
    }

    #[test]
    fn x25519_refuses_the_all_zero_secret_of_a_small_order_point() {
        let a = a32("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a");
        for low in ["0000000000000000000000000000000000000000000000000000000000000000", "0100000000000000000000000000000000000000000000000000000000000000", "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800"] {
            let mut s = [7u8; 32];
            assert_eq!(unsafe { shear_qr_x25519_shared(a.as_ptr(), a32(low).as_ptr(), s.as_mut_ptr()) }, 1, "{low}");
            assert_eq!(s, [7u8; 32], "nothing written");
        }
    }

    // RFC 8439, section 2.8.2.
    #[test]
    fn chacha20_poly1305_known_answer_rfc8439() {
        let key = a32("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f");
        let nonce: [u8; 12] = unhex("070000004041424344454647").try_into().unwrap();
        let ad = unhex("50515253c0c1c2c3c4c5c6c7");
        let plain = b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
        let want = unhex("d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691");
        let mut sealed = vec![0u8; plain.len() + TAG];
        assert_eq!(unsafe { shear_qr_aead_seal(key.as_ptr(), nonce.as_ptr(), ad.as_ptr(), ad.len() as u32, plain.as_ptr(), plain.len() as u32, sealed.as_mut_ptr()) }, 0);
        assert_eq!(sealed, want);
        let mut opened = vec![0u8; plain.len()];
        assert_eq!(unsafe { shear_qr_aead_open(key.as_ptr(), nonce.as_ptr(), ad.as_ptr(), ad.len() as u32, sealed.as_ptr(), sealed.len() as u32, opened.as_mut_ptr()) }, 0);
        assert_eq!(&opened[..], &plain[..]);
        // A bad tag, a changed byte, other associated data or another nonce: 1, and nothing opened.
        for at in [0, 50, sealed.len() - 1] {
            let mut bad = sealed.clone();
            bad[at] ^= 1;
            let mut o = vec![0u8; plain.len()];
            assert_eq!(unsafe { shear_qr_aead_open(key.as_ptr(), nonce.as_ptr(), ad.as_ptr(), ad.len() as u32, bad.as_ptr(), bad.len() as u32, o.as_mut_ptr()) }, 1);
            assert!(o.iter().all(|&b| b == 0));
        }
        let mut o = vec![0u8; plain.len()];
        assert_eq!(unsafe { shear_qr_aead_open(key.as_ptr(), nonce.as_ptr(), ad.as_ptr(), 0, sealed.as_ptr(), sealed.len() as u32, o.as_mut_ptr()) }, 1);
        let other: [u8; 12] = unhex("070000004041424344454648").try_into().unwrap();
        assert_eq!(unsafe { shear_qr_aead_open(key.as_ptr(), other.as_ptr(), ad.as_ptr(), ad.len() as u32, sealed.as_ptr(), sealed.len() as u32, o.as_mut_ptr()) }, 1);
        assert_eq!(unsafe { shear_qr_aead_open(key.as_ptr(), nonce.as_ptr(), ad.as_ptr(), ad.len() as u32, sealed.as_ptr(), 15, o.as_mut_ptr()) }, 1);
    }

    // The link seals with no associated data, and an empty frame is a tag alone.
    #[test]
    fn empty_input_and_no_associated_data() {
        let key = [9u8; 32];
        let nonce = [0u8; 12];
        let mut tag_only = [0u8; TAG];
        assert_eq!(unsafe { shear_qr_aead_seal(key.as_ptr(), nonce.as_ptr(), std::ptr::null(), 0, std::ptr::null(), 0, tag_only.as_mut_ptr()) }, 0);
        let mut o = [0u8; 1];
        assert_eq!(unsafe { shear_qr_aead_open(key.as_ptr(), nonce.as_ptr(), std::ptr::null(), 0, tag_only.as_ptr(), TAG as u32, o.as_mut_ptr()) }, 0);
        tag_only[3] ^= 1;
        assert_eq!(unsafe { shear_qr_aead_open(key.as_ptr(), nonce.as_ptr(), std::ptr::null(), 0, tag_only.as_ptr(), TAG as u32, o.as_mut_ptr()) }, 1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const VECTOR: &str = include_str!("../../../../vectors/qr_note_seal.json");

    fn unhex(s: &str) -> Vec<u8> {
        (0..s.len() / 2).map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).expect("hex")).collect()
    }

    /// The string value of the next `"name": "..."` at or after `from`, and where it ends.
    fn field(from: usize, name: &str) -> (String, usize) {
        let key = format!("\"{name}\": \"");
        let at = VECTOR[from..].find(&key).expect("field") + from + key.len();
        let end = VECTOR[at..].find('"').expect("end") + at;
        (VECTOR[at..end].to_string(), end)
    }

    fn arr<const N: usize>(v: &[u8]) -> [u8; N] {
        v.try_into().expect("length")
    }

    #[test]
    fn keys_and_seals_match_the_chain_library() {
        let (seed, at) = field(VECTOR.find("\"keys\"").unwrap(), "seed");
        let (xs, at) = field(at, "xSecret");
        let (xp, at) = field(at, "xPublic");
        let (hp, at) = field(at, "hqcPublic");
        let (hs, _) = field(at, "hqcSecret");
        let k = delivery_keys(&arr(&unhex(&seed)), 0);
        assert_eq!(&k.x_secret[..], &unhex(&xs)[..]);
        assert_eq!(&k.x_public[..], &unhex(&xp)[..]);
        assert_eq!(&k.hqc_public[..], &unhex(&hp)[..]);
        assert_eq!(&k.hqc_secret[..], &unhex(&hs)[..]);

        let mut at = VECTOR.find("\"seals\"").unwrap();
        for _ in 0..3 {
            let (value, a) = field(at, "value");
            let (asset, a) = field(a, "asset");
            let (d, a) = field(a, "d");
            let (r, a) = field(a, "r");
            let (memo, a) = field(a, "memo");
            let (eph, a) = field(a, "eph");
            let (m, a) = field(a, "m");
            let (salt, a) = field(a, "salt");
            let (ct, a) = field(a, "ct");
            at = a;
            let mut plain = [0u8; PLAIN];
            plain[..8].copy_from_slice(&value.parse::<u64>().unwrap().to_le_bytes());
            plain[8..56].copy_from_slice(&unhex(&asset));
            plain[56..104].copy_from_slice(&unhex(&d));
            plain[104..136].copy_from_slice(&unhex(&r));
            let memo = unhex(&memo);
            plain[136] = memo.len() as u8;
            plain[137..137 + memo.len()].copy_from_slice(&memo);
            let got = seal(&k.x_public, &k.hqc_public, &plain, &arr(&unhex(&eph)), &arr(&unhex(&m)), &arr(&unhex(&salt))).unwrap();
            assert_eq!(&got[..], &unhex(&ct)[..]);
            assert_eq!(&open(&k, &got).unwrap()[..], &plain[..]);
            let mut bad = got;
            bad[CT - 1] ^= 1;
            assert!(open(&k, &bad).is_none());
            assert!(open(&delivery_keys(&arr(&unhex(&seed)), 1), &got).is_none());
        }
    }

    #[test]
    fn a_memo_slot_out_of_form_is_neither_sealed_nor_opened() {
        let k = delivery_keys(&[7u8; SEED], 0);
        let mut plain = [0u8; PLAIN];
        plain[136] = 2;
        plain[139] = 1;
        assert!(seal(&k.x_public, &k.hqc_public, &plain, &[1; EPH], &[2; 16], &[3; 16]).is_none());
        let at = VECTOR.find("\"bent\"").unwrap();
        let seed_at = VECTOR.find("\"keys\"").unwrap();
        let (seed, _) = field(seed_at, "seed");
        let owner = delivery_keys(&arr(&unhex(&seed)), 0);
        let list = VECTOR[at..].find('[').unwrap() + at;
        let start = VECTOR[list..].find('"').unwrap() + list + 1;
        let first = &VECTOR[start..start + 2 * CT];
        assert!(open(&owner, &unhex(first)).is_none());
    }
}
