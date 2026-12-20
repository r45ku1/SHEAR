import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ed25519.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_pack.dart';

import 'support/spend_chain.dart';

String _hex(List<int> raw) => raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Map<String, dynamic> _row(Map row) {
  final out = <String, dynamic>{};
  for (final e in row.entries) {
    final v = e.value;
    if (v is Uint8List) {
      out[e.key.toString()] = _hex(v);
    } else if (v is List<int>) {
      out[e.key.toString()] = _hex(Uint8List.fromList(v));
    } else {
      out[e.key.toString()] = v;
    }
  }
  return out;
}

/// One JSON line for the pool hidden-lock draft. The builder is the wallet.
void main() {
  test('a lock carries the owner auth for its own book, genesis, whole note and lock epoch', () {
    // The node checks lockAuth with verifyLockAuth for the chain the lock is
    // mined on: the book name, the genesis hash, the 64-byte note and the
    // lock epoch are all in the signed bytes (R02).
    final id = createIdentity();
    final seed = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      seed[i] = int.parse(id.seedHex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    final payer = createIdentity();
    final built = sealSignReserveWire(<String, dynamic>{
      'to': id.address,
      'from': payer.address,
      'kind': 'lock',
      'nanos': 1000,
      'spendSeed': seed,
      'lockIndex': 0,
      'lockEpoch': 3,
      'magic': kRegtestBookMagic,
      'genesis': kTestSpendGenesis,
      'vouts': <Map<String, dynamic>>[
        {'address': id.address, 'nanos': 1000, 'kind': 'lock'},
      ],
    });
    final ownerSeed = reservePortalSpendSeed(seed, 0)!;
    final noteHex = (built['vaultLockNote'] as String);
    final note = Uint8List(64);
    for (var i = 0; i < 64; i++) {
      note[i] = int.parse(noteHex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    Uint8List? authFor({String book = kRegtestBookMagic, Uint8List? genesis, Uint8List? signed, int epoch = 3}) =>
        reserveLockAuth(
          ownerSeed: ownerSeed,
          bookName: book,
          genesis: genesis ?? kTestSpendGenesis,
          portalId: built['portalId'] as String,
          note: signed ?? note,
          lockEpoch: epoch,
        );
    final want = authFor();
    expect(want, isNotNull);
    expect(built['lockAuth'], _hex(want!), reason: 'the lock signs its own book, genesis, note and epoch');
    // Each signed part changes the signature.
    expect(built['lockAuth'], isNot(_hex(authFor(book: kBookMagic)!)), reason: 'another book');
    final otherGenesis = Uint8List.fromList(List<int>.filled(32, 0x6c));
    expect(built['lockAuth'], isNot(_hex(authFor(genesis: otherGenesis)!)), reason: 'another genesis');
    expect(built['lockAuth'], isNot(_hex(authFor(epoch: 4)!)), reason: 'another epoch');
    final swapped = Uint8List.fromList(note);
    swapped[0] ^= 1;
    expect(built['lockAuth'], isNot(_hex(authFor(signed: swapped)!)), reason: 'another leaf key point');
    // Nothing has a default.
    expect(authFor(book: ''), isNull);
    expect(authFor(genesis: Uint8List(31)), isNull);
    expect(authFor(signed: Uint8List.sublistView(note, 32, 64)), isNull);
    expect(authFor(epoch: -1), isNull);
  });

  test('a lock with no lock epoch, book or genesis is not signed', () {
    final id = createIdentity();
    final seed = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      seed[i] = int.parse(id.seedHex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    Map<String, dynamic> input() => <String, dynamic>{
          'to': id.address,
          'from': createIdentity().address,
          'kind': 'lock',
          'nanos': 1000,
          'spendSeed': seed,
          'lockIndex': 0,
          'lockEpoch': 0,
          'magic': kBookMagic,
          'genesis': kTestSpendGenesis,
          'vouts': <Map<String, dynamic>>[
            {'address': id.address, 'nanos': 1000, 'kind': 'lock'},
          ],
        };
    expect(sealSignReserveWire(input())['lockAuth'], isA<String>());
    for (final key in const ['lockEpoch', 'magic', 'genesis']) {
      final bare = input()..remove(key);
      expect(() => sealSignReserveWire(bare), throwsStateError, reason: 'no $key');
    }
  });

  test('the wallet builds the shared lock owner vector (crypto/vectors/lock_owner_msg.txt)', () {
    final repo = Directory.current.path.replaceAll('\\', '/').endsWith('/wallet')
        ? Directory.current.parent.path
        : Directory.current.path;
    final v = <String, String>{};
    for (final raw in File('$repo/crypto/vectors/lock_owner_msg.txt').readAsLinesSync()) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final at = line.indexOf(' ');
      expect(at, greaterThan(0), reason: 'not a "key value" line: $line');
      v[line.substring(0, at)] = line.substring(at + 1).trim();
    }
    Uint8List bytes(String key) {
      final hex = v[key]!;
      final out = Uint8List(hex.length ~/ 2);
      for (var i = 0; i < out.length; i++) {
        out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return out;
    }

    final seed = bytes('seed');
    expect(_hex(destCommitFromSpendPub(ed25519PublicFromSeed(seed))), v['dest20']);
    expect(reservePortalIdFromDest20(bytes('dest20')), v['portalId']);
    final message = lockOwnerMessage(
      bookName: v['book']!,
      genesis: bytes('genesis'),
      portalId: v['portalId']!,
      note: bytes('note'),
      lockEpoch: int.parse(v['epoch']!),
    );
    expect(message, isNotNull);
    expect(_hex(message!), v['message']);
    final auth = reserveLockAuth(
      ownerSeed: seed,
      bookName: v['book']!,
      genesis: bytes('genesis'),
      portalId: v['portalId']!,
      note: bytes('note'),
      lockEpoch: int.parse(v['epoch']!),
    );
    expect(auth, isNotNull);
    expect(_hex(auth!), v['auth']);
  });

  test('emit a wallet lock', () {
    final id = createIdentity();
    final seed = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      seed[i] = int.parse(id.seedHex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    final payer = createIdentity();
    final built = sealSignReserveWire(<String, dynamic>{
      'to': id.address,
      'from': payer.address,
      'kind': 'lock',
      'nanos': 1000,
      'spendSeed': seed,
      'lockIndex': 0,
      'lockEpoch': 0,
      'magic': kBookMagic,
      'genesis': kTestSpendGenesis,
      'vouts': <Map<String, dynamic>>[
        {'address': id.address, 'nanos': 1000, 'kind': 'lock'},
      ],
    });
    final ownerSeed = reservePortalSpendSeed(seed, 0);
    expect(ownerSeed, isNotNull);
    final ownerPub = _hex(ed25519PublicFromSeed(ownerSeed!));
    final identityPub = _hex(ed25519PublicFromSeed(seed));
    expect(built['ownerPub'], ownerPub);
    expect(built['ownerPub'], isNot(identityPub));
    expect(built.containsKey('payoutPortalId'), isFalse);
    expect(built['lockAuth'], isA<String>());
    final leafHex = built['vaultLockNote'] as String;
    expect(leafHex.length, 128);
    expect(leafHex.startsWith(ownerPub), isFalse);
    final sealed = (built['vouts'] as List).first as Map;
    expect(sealed['nanos'], 0);
    expect(sealed.containsKey('valueProof'), isFalse);
    expect(sealed['rangeProof'], isA<Uint8List>());
    final commit = sealed['commit'];
    expect(commit, isA<Uint8List>());
    expect(leafHex.substring(64), isNot(_hex(commit as Uint8List)));
    final body = walletSendBody(
      from: '',
      to: '',
      nanosWire: '1000',
      kind: 'lock',
      programId: 'shear-reserve-v1',
      portalId: built['portalId'] as String,
      fee: built['fee'] is int ? built['fee'] as int : 0,
      fs1: 'f100',
      vin: const [
        {'commit': '11'},
      ],
      vout: [
        for (final row in (built['vouts'] as List))
          if (row is Map) _row(row),
      ],
      lockAuth: built['lockAuth'] as String,
      ownerPub: built['ownerPub'] as String,
      vaultLockNote: leafHex,
      id: 'wallet-lock',
    );
    expect(body.containsKey('from'), isFalse);
    expect(body.containsKey('to'), isFalse);
    expect(body.containsKey('amount'), isFalse);
    expect(body['nanos'], 0);
    expect(body['lockAuth'], built['lockAuth']);
    expect(body['ownerPub'], ownerPub);
    expect(body['vaultLockNote'], leafHex);
    final posted = (body['vout'] as List).first as Map;
    expect(posted.containsKey('valueProof'), isFalse);
    expect(posted['nanos'] == 0 || posted['nanos'] == '0', isTrue);
    print(jsonEncode({
      'body': body,
      'ownerPub': ownerPub,
      'identityPub': identityPub,
    }));
  });
}
