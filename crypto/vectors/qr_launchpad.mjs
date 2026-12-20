// The shared vector of the token launchpad (R167; docs/qr/R09-QUILL-TOKEN-SPEC.md sections 2.1,
// 2.4 and 2.7): the creator word list, phrases, creator secrets, refused phrases, the name rule,
// fingerprints and token tags, made by crypto/qr/token.js. crypto/qr_launchpad.test.js checks
// that qr_launchpad.json and qr_launchpad.txt are what this makes; the wallet's Rust core checks
// the .txt (crypto/native/qr/wallet/tests/launchpad.rs) and the wallet the .json through it
// (wallet/test/qr_launchpad_test.dart).
// Run: node crypto/vectors/qr_launchpad.mjs (writes both files).
import fs from 'node:fs';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { SHE_ASSET } from '../qr/params.js';
import { CREATOR_WORDS, creatorPhrase, creatorPhraseBytes, creatorSecret, tokenFingerprint, tokenNameFault, tokenTag } from '../qr/token.js';

const hex = (b) => Buffer.from(b).toString('hex');
const run = (n, seed) => Buffer.from(Array.from({ length: n }, (_, i) => (seed + 7 * i) & 0xff));

function faultOf(fn) {
  try {
    fn();
    return null;
  } catch (e) {
    return e.message;
  }
}

export function qrLaunchpadVectors() {
  const list = fs.readFileSync(new URL('../qr/creator_words.txt', import.meta.url));
  const phrases = [Buffer.alloc(32), Buffer.alloc(32, 0xff), run(32, 0x5a)].map((bytes) => {
    const phrase = creatorPhrase(bytes);
    return { bytes: hex(bytes), phrase, secret: hex(creatorSecret(bytes)) };
  });
  const words = phrases[2].phrase.split(' ');
  const swapped = [...words.slice(0, 23), words[23] === CREATOR_WORDS[0] ? CREATOR_WORDS[1] : CREATOR_WORDS[0]].join(' ');
  const phraseCases = [
    // Each word typed as its first four letters, in capitals, with extra space: the same bytes.
    { text: `  ${words.map((w) => w.slice(0, 4).toUpperCase()).join('   ')}\n`, bytes: phrases[2].bytes },
    { text: words.slice(0, 23).join(' '), fault: 'phrase_words' },
    { text: [...words, words[0]].join(' '), fault: 'phrase_words' },
    { text: [...words.slice(0, 23), 'qqqq'].join(' '), fault: 'phrase_word' },
    { text: [...words.slice(0, 23), words[23].slice(0, 3)].join(' '), fault: 'phrase_word' },
    { text: [...words.slice(0, 23), `${words[23]}x`].join(' '), fault: 'phrase_word' },
    { text: swapped, fault: 'phrase_checksum' },
  ].map((c) => (c.fault ? c : { ...c, fault: faultOf(() => creatorPhraseBytes(c.text)) }));
  for (const c of phraseCases) {
    const got = faultOf(() => creatorPhraseBytes(c.text));
    if (got !== (c.fault ?? null)) throw new Error(`vector phrase case ${JSON.stringify(c.text)}: ${got}`);
  }
  const names = ['A-B', 'TOKEN1', 'ABCDEFGHIJKL', 'SHE', 'RHO', 'she', 'Rho', 'AB', 'ABCDEFGHIJKLM', '-AB', 'AB-', 'A B', 'A_B', '\u00c0BC', 'SH\u0395', 'A--B', '123'].map((name) => ({
    name,
    fault: tokenNameFault(name),
  }));
  const tokens = [];
  for (const p of phrases) {
    for (const name of ['A-B', 'TOKEN1', 'ABCDEFGHIJKL']) {
      const fp = tokenFingerprint(Buffer.from(p.secret, 'hex'), name);
      tokens.push({ secret: p.secret, name, fingerprint: hex(fp), tag: hex(tokenTag(fp, name)) });
    }
  }
  return {
    words: { count: CREATOR_WORDS.length, sha384: createHash('sha384').update(list).digest('hex') },
    sheAsset: hex(SHE_ASSET),
    phrases,
    phraseCases,
    names,
    tokens,
  };
}

// The same cases, one a line, for the Rust core's test (no JSON reader there).
export function qrLaunchpadText(v = qrLaunchpadVectors()) {
  const out = [`words ${v.words.count} ${v.words.sha384}`, `she ${v.sheAsset}`];
  for (const p of v.phrases) out.push(`phrase ${p.bytes} ${p.secret} ${p.phrase}`);
  for (const c of v.phraseCases) {
    if (c.fault) out.push(`phrasefault ${c.fault} ${c.text.trim().split(/\s+/).join(' ')}`);
    else out.push(`phraseok ${c.bytes} ${c.text.trim().split(/\s+/).join(' ')}`);
  }
  for (const n of v.names) out.push(`name ${Buffer.from(n.name, 'utf8').toString('hex')} ${n.fault ?? 'ok'}`);
  for (const t of v.tokens) out.push(`token ${t.secret} ${t.name} ${t.fingerprint} ${t.tag}`);
  return `${out.join('\n')}\n`;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const v = qrLaunchpadVectors();
  fs.writeFileSync(new URL('./qr_launchpad.json', import.meta.url), `${JSON.stringify(v, null, 2)}\n`);
  fs.writeFileSync(new URL('./qr_launchpad.txt', import.meta.url), qrLaunchpadText(v));
}
