import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_ed25519.dart';
import 'package:shear_wallet/shear_mine_base.dart';

// R01a, COINBASE_KEY=mine-base-v1: the wallet signs the certificate that
// registers its mining dest's admit base. The byte layout is the one in
// crypto/mine_base.js (specs/mine-base.md).

const _name = 'shear-regtest-v12';

Uint8List _fill(int start, int n) {
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    out[i] = (start + i) & 0xff;
  }
  return out;
}

void main() {
  test('the message is tag, u32le length, name, dest20, B', () {
    final dest20 = _fill(0xa0, 20);
    final base = _fill(0x10, 32);
    final nameBytes = utf8.encode(_name);
    expect(
      mineBaseMessage(_name, dest20, base),
      Uint8List.fromList([
        ...utf8.encode('shear-mine-base-v1'),
        nameBytes.length, 0, 0, 0,
        ...nameBytes,
        ...dest20,
        ...base,
      ]),
    );
    expect(mineBaseMessage('shear-testnet-v1', dest20, base), isNot(mineBaseMessage('shear-testnet-v12', dest20, base)));
  });

  test('no default: no name, a short dest20 or a short base is no message', () {
    expect(mineBaseMessage('', _fill(0, 20), _fill(0, 32)), isNull);
    expect(mineBaseMessage(_name, _fill(0, 19), _fill(0, 32)), isNull);
    expect(mineBaseMessage(_name, _fill(0, 20), _fill(0, 31)), isNull);
  });

  test('a one-time mining dest signs with its one-time key, not the identity spend key', () {
    final seed = _fill(1, 32);
    final shared = _fill(0x40, 32);
    final entry = mineBaseCertificate(spendSeed: seed, name: _name, shared: shared);
    expect(entry, isNotNull);
    expect(entry!.length, 128);
    final longTerm = ed25519PublicFromSeed(seed);
    final oneTime = stealthTweakPub(longTerm, shared);
    expect(entry.sublist(0, 32), oneTime);
    expect(entry.sublist(0, 32), isNot(longTerm));
    expect(entry.sublist(32, 64), admitBaseBytes(seed));
    final got = verifyMineBaseCertificate(entry, _name);
    expect(got, isNotNull);
    expect(got!.dest20, destCommitFromSpendPub(oneTime));
    expect(got.base, admitBaseBytes(seed));
  });

  test('without a shared secret the signer is the spend key and the dest20 is its own', () {
    final seed = _fill(7, 32);
    final entry = mineBaseCertificate(spendSeed: seed, name: _name);
    expect(entry, isNotNull);
    final got = verifyMineBaseCertificate(entry!, _name);
    expect(got, isNotNull);
    expect(got!.dest20, destCommitFromSpendPub(ed25519PublicFromSeed(seed)));
  });

  test('refused for another book, a changed B, a changed signature or a wrong length', () {
    final seed = _fill(1, 32);
    final shared = _fill(0x40, 32);
    final entry = mineBaseCertificate(spendSeed: seed, name: _name, shared: shared)!;
    expect(verifyMineBaseCertificate(entry, 'shear-testnet-v12'), isNull);
    expect(verifyMineBaseCertificate(entry, ''), isNull);
    final otherBase = admitBaseBytes(_fill(9, 32));
    final swapped = Uint8List.fromList([...entry.sublist(0, 32), ...otherBase, ...entry.sublist(64)]);
    expect(verifyMineBaseCertificate(swapped, _name), isNull);
    final flipped = Uint8List.fromList(entry);
    flipped[100] ^= 1;
    expect(verifyMineBaseCertificate(flipped, _name), isNull);
    expect(verifyMineBaseCertificate(Uint8List.fromList(entry.sublist(0, 127)), _name), isNull);
  });

  test('no certificate for the identity point, a non-point or no name', () {
    final seed = _fill(1, 32);
    expect(mineBaseCertificate(spendSeed: seed, name: _name, base: Uint8List(32)), isNull);
    expect(mineBaseCertificate(spendSeed: seed, name: _name, base: Uint8List.fromList(List.filled(32, 0xff))), isNull);
    expect(mineBaseCertificate(spendSeed: seed, name: '', shared: _fill(0x40, 32)), isNull);
    expect(mineBaseCertificate(spendSeed: _fill(1, 31), name: _name), isNull);
  });
}
