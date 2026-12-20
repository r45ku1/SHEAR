//! The token launchpad's core (R167; docs/qr/R09-QUILL-TOKEN-SPEC.md sections 2.1, 2.2, 2.4, 2.5
//! and 2.7; owner rulings C-954, C-955, C-958 to C-964, C-997, C-998, C-1005). The wallet's
//! launchpad tab (wallet/lib/qr/qr_launchpad.dart) is a thin screen over these functions, called
//! through the C interface at the end of this file. crypto/qr/token.js is the same rule in
//! JavaScript; crypto/vectors/qr_launchpad.txt holds both to the same bytes (tests/launchpad.rs).
//!
//! Hash-only (C-887): every digest is SHA-384 under a domain byte of crypto/qr/suite.js.
//! - The creator phrase: 32 random bytes and one checksum byte, the first byte of
//!   H(0xf5, bytes), read as 24 numbers of 11 bits, high bit first, each a word of Shear's own
//!   list (crypto/qr/creator_words.txt, SY-24 A). It is the only seed phrase in the wallet (C-959).
//! - The creator secret: s = H(0xf6, bytes), then s = H(0xf7, s || u32le(i)) for i = 1 ..
//!   100,000. Every buffer that holds the bytes, the phrase or the secret is wiped when dropped.
//! - A token's fingerprint: H(0x32, secret || name length || name padded to 12), one per token,
//!   so the registry does not show which tokens share a creator (C-958).
//! - A token's tag: H(0x13, name length || name || fingerprint), issuer-bound (SY-16 A); a node
//!   works it out itself and refuses any other (`token_tag`).
//!
//! The checks of a creation and of a later issuance are those a node makes (R09 2.1, 2.2, 2.5),
//! made here against the registry the wallet holds, so the wallet never builds what a node would
//! refuse. Until the chain keeps the registry (R10: `tokenRoot` and the `issue` kind are not on the
//! launch chain, Technical Paper "Confidential tokens") the wallet's registry is empty, and tests
//! give one. No function here makes or names SHE: an issuance under SHE's tag is refused
//! (`asset`, VORTICE_NO_MINT), and there is no burn and no claim-back (C-963): nothing lowers an
//! issued total or removes an entry.

use std::collections::HashSet;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::OnceLock;

use sha2::{Digest, Sha384};
use zeroize::Zeroizing;

/// Shear's own creator word list: 2,048 words, one a line.
pub const WORDS_TEXT: &str = include_str!("../../../../qr/creator_words.txt");
pub const PHRASE_WORDS: usize = 24;
pub const ENTROPY: usize = 32;
pub const SECRET: usize = 48;
pub const STRETCH: u32 = 100_000;
pub const NAME_MIN: usize = 3;
pub const NAME_MAX: usize = 12;
pub const DECIMALS_MAX: u8 = 18;
/// The largest maximum supply, in base units (SY-28 A item 2, C-1005).
pub const MAX_SUPPLY: u64 = (1u64 << 63) - 1;
/// The levy ceiling, 0.001 SHE in rho: what every creation and later issuance pays (C-961, C-962).
pub const LEVY_CAP_RHO: u64 = 100_000_000;
/// The launchpad never mints SHE (R09 2.7): only The Reserve extra-mints.
pub const VORTICE_NO_MINT: bool = true;
/// The longest phrase text: 24 words of at most 8 letters and 23 spaces.
pub const PHRASE_TEXT_MAX: usize = PHRASE_WORDS * 8 + PHRASE_WORDS - 1;

const ASSET: u8 = 0x13;
const TOKEN_FP: u8 = 0x32;
const CREATOR_SUM: u8 = 0xf5;
const CREATOR_KEY: u8 = 0xf6;
const CREATOR_STRETCH: u8 = 0xf7;

/// Why the core refused, with the chain's reason text. The number is what the C interface returns.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Fault {
    Args = 1,
    Panic = 2,
    PhraseWords = 10,
    PhraseWord = 11,
    PhraseChecksum = 12,
    Name = 20,
    NameReserved = 21,
    NameTaken = 22,
    Tag = 23,
    TagTaken = 24,
    Decimals = 25,
    Max = 26,
    Amount = 27,
    Levy = 28,
    Asset = 29,
    Unknown = 30,
    Auth = 31,
    Supply = 32,
    Fixed = 33,
    Registry = 34,
}

impl Fault {
    pub fn reason(self) -> &'static str {
        match self {
            Fault::Args => "lp_args",
            Fault::Panic => "lp_panic",
            Fault::PhraseWords => "phrase_words",
            Fault::PhraseWord => "phrase_word",
            Fault::PhraseChecksum => "phrase_checksum",
            Fault::Name => "token_name",
            Fault::NameReserved => "token_name_reserved",
            Fault::NameTaken => "token_name_taken",
            Fault::Tag => "token_tag",
            Fault::TagTaken => "token_tag_taken",
            Fault::Decimals => "token_decimals",
            Fault::Max => "token_max",
            Fault::Amount => "token_amount",
            Fault::Levy => "token_levy",
            Fault::Asset => "asset",
            Fault::Unknown => "token_unknown",
            Fault::Auth => "token_auth",
            Fault::Supply => "token_supply",
            Fault::Fixed => "token_fixed",
            Fault::Registry => "token_registry",
        }
    }
}

fn h(domain: u8, parts: &[&[u8]]) -> Zeroizing<[u8; 48]> {
    let mut d = Sha384::new();
    d.update([domain]);
    for p in parts {
        d.update(p);
    }
    let mut out = Zeroizing::new([0u8; 48]);
    out.copy_from_slice(&d.finalize());
    out
}

/// The word list, in order.
pub fn words() -> &'static [&'static str] {
    static W: OnceLock<Vec<&'static str>> = OnceLock::new();
    W.get_or_init(|| WORDS_TEXT.split('\n').filter(|w| !w.is_empty()).collect())
}

/// The number of a typed word: its first four letters name it, and any letters typed after them
/// must be the word's. The list is in order and no two words share four letters, so the first
/// four letters are searched for directly.
fn word_index(typed: &str) -> Option<usize> {
    if typed.len() < 4 || !typed.is_ascii() {
        return None;
    }
    let list = words();
    let key = &typed.as_bytes()[..4];
    let i = list.binary_search_by(|w| w.as_bytes()[..4].cmp(key)).ok()?;
    list[i].starts_with(typed).then_some(i)
}

fn get11(bits: &[u8; ENTROPY + 1], i: usize) -> usize {
    let mut v = 0usize;
    for k in 0..11 {
        let b = 11 * i + k;
        v = (v << 1) | ((bits[b / 8] >> (7 - b % 8)) & 1) as usize;
    }
    v
}

fn put11(bits: &mut [u8; ENTROPY + 1], i: usize, v: usize) {
    for k in 0..11 {
        let b = 11 * i + k;
        if (v >> (10 - k)) & 1 == 1 {
            bits[b / 8] |= 1 << (7 - b % 8);
        }
    }
}

/// A phrase's text, held in a buffer that is wiped when dropped.
pub struct PhraseText {
    buf: Zeroizing<[u8; PHRASE_TEXT_MAX]>,
    len: usize,
}

impl PhraseText {
    pub fn as_str(&self) -> &str {
        std::str::from_utf8(&self.buf[..self.len]).expect("the words are ASCII")
    }

    /// The buffer the text is held in (wiped when dropped).
    pub fn buffer(&self) -> &Zeroizing<[u8; PHRASE_TEXT_MAX]> {
        &self.buf
    }

    fn push(&mut self, b: &[u8]) {
        self.buf[self.len..self.len + b.len()].copy_from_slice(b);
        self.len += b.len();
    }
}

impl std::ops::Deref for PhraseText {
    type Target = str;
    fn deref(&self) -> &str {
        self.as_str()
    }
}

/// The phrase of 32 bytes: 24 words, one space between them.
pub fn phrase(entropy: &[u8; ENTROPY]) -> PhraseText {
    let mut bits = Zeroizing::new([0u8; ENTROPY + 1]);
    bits[..ENTROPY].copy_from_slice(entropy);
    bits[ENTROPY] = h(CREATOR_SUM, &[&entropy[..]])[0];
    let list = words();
    let mut out = PhraseText { buf: Zeroizing::new([0u8; PHRASE_TEXT_MAX]), len: 0 };
    for i in 0..PHRASE_WORDS {
        if i > 0 {
            out.push(b" ");
        }
        out.push(list[get11(&bits, i)].as_bytes());
    }
    out
}

/// The 32 bytes of a typed phrase. Small and capital letters are the same, and any space round
/// the words is dropped. Each typed word is read into a small buffer wiped when dropped; a word
/// that is not ASCII, or shorter than four letters or longer than eight, is no word of the list.
pub fn phrase_entropy(text: &str) -> Result<Zeroizing<[u8; ENTROPY]>, Fault> {
    let mut bits = Zeroizing::new([0u8; ENTROPY + 1]);
    let mut count = 0usize;
    let mut fault = None;
    for typed in text.split_whitespace() {
        if count < PHRASE_WORDS && fault.is_none() {
            let mut w = Zeroizing::new([0u8; 8]);
            let n = typed.len();
            let i = if typed.is_ascii() && (4..=8).contains(&n) {
                for (k, c) in typed.bytes().enumerate() {
                    w[k] = c.to_ascii_lowercase();
                }
                std::str::from_utf8(&w[..n]).ok().and_then(word_index)
            } else {
                None
            };
            match i {
                Some(i) => put11(&mut bits, count, i),
                None => fault = Some(Fault::PhraseWord),
            }
        }
        count += 1;
    }
    if count != PHRASE_WORDS {
        return Err(Fault::PhraseWords);
    }
    if let Some(f) = fault {
        return Err(f);
    }
    let mut entropy = Zeroizing::new([0u8; ENTROPY]);
    entropy.copy_from_slice(&bits[..ENTROPY]);
    if h(CREATOR_SUM, &[&entropy[..]])[0] != bits[ENTROPY] {
        return Err(Fault::PhraseChecksum);
    }
    Ok(entropy)
}

/// The creator secret of a phrase's 32 bytes: the stretch. Each state is wiped as the next is made.
pub fn creator_secret(entropy: &[u8; ENTROPY]) -> Zeroizing<[u8; SECRET]> {
    let mut s = h(CREATOR_KEY, &[&entropy[..]]);
    for i in 1..=STRETCH {
        s = h(CREATOR_STRETCH, &[&s[..], &i.to_le_bytes()]);
    }
    s
}

/// Why a name is not a token's name, if it is not: `token_name` outside the closed alphabet
/// (SY-23 A: A-Z, 0-9 and hyphens inside, 3 to 12 characters), then `token_name_reserved` for
/// SHE and RHO on the one stored form (SY-28 A item 3).
pub fn name_fault(name: &[u8]) -> Option<Fault> {
    let n = name.len();
    if !(NAME_MIN..=NAME_MAX).contains(&n) {
        return Some(Fault::Name);
    }
    for (i, &c) in name.iter().enumerate() {
        let ok = c.is_ascii_uppercase() || c.is_ascii_digit() || (c == b'-' && i != 0 && i != n - 1);
        if !ok {
            return Some(Fault::Name);
        }
    }
    if name == b"SHE" || name == b"RHO" {
        return Some(Fault::NameReserved);
    }
    None
}

fn name_field(name: &[u8]) -> Result<[u8; 1 + NAME_MAX], Fault> {
    if let Some(f) = name_fault(name) {
        return Err(f);
    }
    let mut out = [0u8; 1 + NAME_MAX];
    out[0] = name.len() as u8;
    out[1..1 + name.len()].copy_from_slice(name);
    Ok(out)
}

/// SHE's asset tag (params.js SHE_ASSET).
pub fn she_asset() -> [u8; 48] {
    *h(ASSET, &[&[3u8][..], &b"SHE"[..]])
}

/// A token's fingerprint: over the creator secret and the token's name.
pub fn fingerprint(secret: &[u8; SECRET], name: &[u8]) -> Result<[u8; 48], Fault> {
    let field = name_field(name)?;
    Ok(*h(TOKEN_FP, &[&secret[..], &field[..]]))
}

/// A token's tag: over its name and its creator's fingerprint. Never SHE's.
pub fn token_tag(fp: &[u8; 48], name: &[u8]) -> Result<[u8; 48], Fault> {
    name_field(name)?;
    let tag = *h(ASSET, &[&[name.len() as u8][..], name, &fp[..]]);
    if tag == she_asset() {
        return Err(Fault::Asset);
    }
    Ok(tag)
}

/// One token's registry entry (R09 2.2).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub name: Vec<u8>,
    pub tag: [u8; 48],
    pub fingerprint: [u8; 48],
    pub decimals: u8,
    pub max: u64,
    pub issued: u64,
}

/// An entry on the C interface: name length, name padded to 12, tag, fingerprint, decimals,
/// maximum (u64 LE), issued total (u64 LE).
pub const ENTRY_BYTES: usize = 1 + NAME_MAX + 48 + 48 + 1 + 8 + 8;

/// The token registry as the wallet holds it: entries in name order, each name and tag once.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Registry {
    entries: Vec<Entry>,
}

/// A creation (the first issuance of a name): what it shows in public, and its levy.
#[derive(Debug, Clone)]
pub struct Creation {
    pub name: Vec<u8>,
    pub decimals: u8,
    pub max: u64,
    pub fingerprint: [u8; 48],
    pub tag: [u8; 48],
    pub amount: u64,
    pub levy: u64,
}

/// A later issuance: its tag, amount and levy, and whether it carries a name, decimals or a
/// maximum, which a later issuance never does (SY-21 A).
#[derive(Debug, Clone)]
pub struct Issue {
    pub tag: [u8; 48],
    pub amount: u64,
    pub levy: u64,
    pub carries_fixed: bool,
}

impl Registry {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn entries(&self) -> &[Entry] {
        &self.entries
    }

    pub fn by_name(&self, name: &[u8]) -> Option<&Entry> {
        self.entries.iter().find(|e| e.name == name)
    }

    pub fn by_tag(&self, tag: &[u8; 48]) -> Option<&Entry> {
        self.entries.iter().find(|e| &e.tag == tag)
    }

    /// Adds a creation's leaf, when the creation checks.
    pub fn create(&mut self, c: &Creation) -> Result<(), Fault> {
        creation_fault(self, c)?;
        let at = self.entries.partition_point(|e| e.name.as_slice() < c.name.as_slice());
        self.entries.insert(at, Entry { name: c.name.clone(), tag: c.tag, fingerprint: c.fingerprint, decimals: c.decimals, max: c.max, issued: c.amount });
        Ok(())
    }

    /// Raises a token's issued total by a later issuance, when it checks. Nothing lowers it.
    pub fn issue(&mut self, i: &Issue, secret: &[u8; SECRET]) -> Result<(), Fault> {
        issue_fault(self, i, secret)?;
        let e = self.entries.iter_mut().find(|e| e.tag == i.tag).ok_or(Fault::Unknown)?;
        e.issued += i.amount;
        Ok(())
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.entries.len() * ENTRY_BYTES);
        for e in &self.entries {
            out.push(e.name.len() as u8);
            let mut padded = [0u8; NAME_MAX];
            padded[..e.name.len()].copy_from_slice(&e.name);
            out.extend_from_slice(&padded);
            out.extend_from_slice(&e.tag);
            out.extend_from_slice(&e.fingerprint);
            out.push(e.decimals);
            out.extend_from_slice(&e.max.to_le_bytes());
            out.extend_from_slice(&e.issued.to_le_bytes());
        }
        out
    }

    /// A registry from its bytes; one that does not hold to the rules is refused
    /// (`token_registry`): every entry's name, decimals, maximum and issued total (1 to the maximum:
    /// a token is created with at least 1 issued), its tag worked out from its fingerprint and name,
    /// names in order and each once, each tag once.
    pub fn decode(bytes: &[u8]) -> Result<Self, Fault> {
        if bytes.len() % ENTRY_BYTES != 0 {
            return Err(Fault::Registry);
        }
        let mut entries: Vec<Entry> = Vec::with_capacity(bytes.len() / ENTRY_BYTES);
        let mut tags: HashSet<[u8; 48]> = HashSet::with_capacity(bytes.len() / ENTRY_BYTES);
        for row in bytes.chunks_exact(ENTRY_BYTES) {
            let n = row[0] as usize;
            if n > NAME_MAX || row[1 + n..1 + NAME_MAX].iter().any(|&b| b != 0) {
                return Err(Fault::Registry);
            }
            let name = row[1..1 + n].to_vec();
            let at = 1 + NAME_MAX;
            let tag: [u8; 48] = row[at..at + 48].try_into().map_err(|_| Fault::Registry)?;
            let fp: [u8; 48] = row[at + 48..at + 96].try_into().map_err(|_| Fault::Registry)?;
            let decimals = row[at + 96];
            let max = u64::from_le_bytes(row[at + 97..at + 105].try_into().map_err(|_| Fault::Registry)?);
            let issued = u64::from_le_bytes(row[at + 105..at + 113].try_into().map_err(|_| Fault::Registry)?);
            let tag_ok = token_tag(&fp, &name).map(|t| t == tag).unwrap_or(false);
            let in_order = entries.last().is_none_or(|p| p.name < name);
            if !tag_ok || !in_order || decimals > DECIMALS_MAX || max == 0 || max > MAX_SUPPLY || issued == 0 || issued > max || !tags.insert(tag) {
                return Err(Fault::Registry);
            }
            entries.push(Entry { name, tag, fingerprint: fp, decimals, max, issued });
        }
        Ok(Self { entries })
    }
}

/// Why a node would refuse this creation, if it would.
pub fn creation_fault(reg: &Registry, c: &Creation) -> Result<(), Fault> {
    if let Some(f) = name_fault(&c.name) {
        return Err(f);
    }
    if c.decimals > DECIMALS_MAX {
        return Err(Fault::Decimals);
    }
    if c.max == 0 || c.max > MAX_SUPPLY {
        return Err(Fault::Max);
    }
    if c.amount == 0 {
        return Err(Fault::Amount);
    }
    if c.amount > c.max {
        return Err(Fault::Supply);
    }
    if c.levy != LEVY_CAP_RHO {
        return Err(Fault::Levy);
    }
    if c.tag == she_asset() {
        return Err(Fault::Asset);
    }
    if c.tag != token_tag(&c.fingerprint, &c.name)? {
        return Err(Fault::Tag);
    }
    if reg.by_name(&c.name).is_some() {
        return Err(Fault::NameTaken);
    }
    if reg.by_tag(&c.tag).is_some() {
        return Err(Fault::TagTaken);
    }
    Ok(())
}

/// Why a node would refuse this later issuance, if it would. The creator's authority is checked
/// here with the secret itself; on the chain it is a proof of knowledge of it (R09 2.4).
pub fn issue_fault(reg: &Registry, i: &Issue, secret: &[u8; SECRET]) -> Result<(), Fault> {
    if i.tag == she_asset() {
        return Err(Fault::Asset);
    }
    if i.carries_fixed {
        return Err(Fault::Fixed);
    }
    if i.levy != LEVY_CAP_RHO {
        return Err(Fault::Levy);
    }
    if i.amount == 0 {
        return Err(Fault::Amount);
    }
    let e = reg.by_tag(&i.tag).ok_or(Fault::Unknown)?;
    if fingerprint(secret, &e.name)? != e.fingerprint {
        return Err(Fault::Auth);
    }
    match e.issued.checked_add(i.amount) {
        Some(total) if total <= e.max => Ok(()),
        _ => Err(Fault::Supply),
    }
}

/// The registry's tokens this creator secret made: those whose fingerprint is the secret's with
/// their name (R09 2.4).
pub fn discover(reg: &Registry, secret: &[u8; SECRET]) -> Vec<usize> {
    reg.entries.iter().enumerate().filter(|(_, e)| fingerprint(secret, &e.name).map(|f| f == e.fingerprint).unwrap_or(false)).map(|(i, _)| i).collect()
}

// ---- The C interface (wallet/lib/qr/qr_launchpad.dart). 0 is done; any other number is a Fault.

fn run(f: impl FnOnce() -> Result<(), Fault>) -> i32 {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => e as i32,
        Err(_) => Fault::Panic as i32,
    }
}

unsafe fn bytes<'a>(p: *const u8, n: u32) -> Option<&'a [u8]> {
    if n == 0 {
        return Some(&[]);
    }
    if p.is_null() {
        return None;
    }
    Some(unsafe { std::slice::from_raw_parts(p, n as usize) })
}

unsafe fn arr<'a, const N: usize>(p: *const u8) -> Option<&'a [u8; N]> {
    if p.is_null() {
        return None;
    }
    Some(unsafe { &*(p as *const [u8; N]) })
}

/// # Safety
/// `entropy` 32 readable bytes; `out` `cap` writable bytes; `out_len` one writable u32.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_phrase(entropy: *const u8, out: *mut u8, cap: u32, out_len: *mut u32) -> i32 {
    run(|| {
        let e = unsafe { arr::<ENTROPY>(entropy) }.ok_or(Fault::Args)?;
        if out.is_null() || out_len.is_null() {
            return Err(Fault::Args);
        }
        let text = phrase(e);
        if text.len() > cap as usize {
            return Err(Fault::Args);
        }
        unsafe {
            std::ptr::copy_nonoverlapping(text.as_ptr(), out, text.len());
            *out_len = text.len() as u32;
        }
        Ok(())
    })
}

/// # Safety
/// `text` `len` readable bytes (UTF-8); `secret` 48 writable bytes, written only when the phrase
/// checks.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_phrase_secret(text: *const u8, len: u32, secret: *mut u8) -> i32 {
    run(|| {
        let raw = unsafe { bytes(text, len) }.ok_or(Fault::Args)?;
        if secret.is_null() {
            return Err(Fault::Args);
        }
        let s = std::str::from_utf8(raw).map_err(|_| Fault::PhraseWord)?;
        let e = phrase_entropy(s)?;
        let k = creator_secret(&e);
        unsafe { std::ptr::copy_nonoverlapping(k.as_ptr(), secret, SECRET) };
        Ok(())
    })
}

/// # Safety
/// `name` `len` readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_name_fault(name: *const u8, len: u32) -> i32 {
    run(|| {
        let n = unsafe { bytes(name, len) }.ok_or(Fault::Args)?;
        name_fault(n).map_or(Ok(()), Err)
    })
}

/// # Safety
/// `secret` 48 readable bytes; `name` `len` readable bytes; `out` 48 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_fingerprint(secret: *const u8, name: *const u8, len: u32, out: *mut u8) -> i32 {
    run(|| {
        let s = unsafe { arr::<SECRET>(secret) }.ok_or(Fault::Args)?;
        let n = unsafe { bytes(name, len) }.ok_or(Fault::Args)?;
        if out.is_null() {
            return Err(Fault::Args);
        }
        let f = fingerprint(s, n)?;
        unsafe { std::ptr::copy_nonoverlapping(f.as_ptr(), out, 48) };
        Ok(())
    })
}

/// # Safety
/// `fp` 48 readable bytes; `name` `len` readable bytes; `out` 48 writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_token_tag(fp: *const u8, name: *const u8, len: u32, out: *mut u8) -> i32 {
    run(|| {
        let f = unsafe { arr::<48>(fp) }.ok_or(Fault::Args)?;
        let n = unsafe { bytes(name, len) }.ok_or(Fault::Args)?;
        if out.is_null() {
            return Err(Fault::Args);
        }
        let t = token_tag(f, n)?;
        unsafe { std::ptr::copy_nonoverlapping(t.as_ptr(), out, 48) };
        Ok(())
    })
}

/// # Safety
/// `reg` `reg_len` readable bytes (entries of ENTRY_BYTES); `name` `name_len` readable bytes;
/// `fp` and `tag` 48 readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_creation_fault(reg: *const u8, reg_len: u32, name: *const u8, name_len: u32, decimals: u32, max: u64, amount: u64, levy: u64, fp: *const u8, tag: *const u8) -> i32 {
    run(|| {
        let r = Registry::decode(unsafe { bytes(reg, reg_len) }.ok_or(Fault::Args)?)?;
        let n = unsafe { bytes(name, name_len) }.ok_or(Fault::Args)?;
        let f = unsafe { arr::<48>(fp) }.ok_or(Fault::Args)?;
        let t = unsafe { arr::<48>(tag) }.ok_or(Fault::Args)?;
        let decimals = u8::try_from(decimals).map_err(|_| Fault::Decimals)?;
        creation_fault(&r, &Creation { name: n.to_vec(), decimals, max, fingerprint: *f, tag: *t, amount, levy })
    })
}

/// # Safety
/// `reg` `reg_len` readable bytes; `tag` and `secret` 48 readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_issue_fault(reg: *const u8, reg_len: u32, tag: *const u8, amount: u64, levy: u64, carries_fixed: u32, secret: *const u8) -> i32 {
    run(|| {
        let r = Registry::decode(unsafe { bytes(reg, reg_len) }.ok_or(Fault::Args)?)?;
        let t = unsafe { arr::<48>(tag) }.ok_or(Fault::Args)?;
        let s = unsafe { arr::<SECRET>(secret) }.ok_or(Fault::Args)?;
        issue_fault(&r, &Issue { tag: *t, amount, levy, carries_fixed: carries_fixed != 0 }, s)
    })
}

/// # Safety
/// `reg` `reg_len` readable bytes; `secret` 48 readable bytes; `out` one writable byte per entry:
/// 1 for a token of this creator, else 0.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shear_lp_discover(reg: *const u8, reg_len: u32, secret: *const u8, out: *mut u8, out_cap: u32) -> i32 {
    run(|| {
        let r = Registry::decode(unsafe { bytes(reg, reg_len) }.ok_or(Fault::Args)?)?;
        let s = unsafe { arr::<SECRET>(secret) }.ok_or(Fault::Args)?;
        if (out.is_null() && !r.entries().is_empty()) || (out_cap as usize) < r.entries().len() {
            return Err(Fault::Args);
        }
        let mut marks = vec![0u8; r.entries().len()];
        for i in discover(&r, s) {
            marks[i] = 1;
        }
        for (i, &m) in marks.iter().enumerate() {
            unsafe { *out.add(i) = m };
        }
        Ok(())
    })
}
