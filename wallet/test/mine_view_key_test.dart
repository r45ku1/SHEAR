import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/mine_view_key.dart';
import 'package:shear_wallet/shear_ed25519.dart';

// N5 signed miner login (owner card, 21 Nov): the wallet's half. The vector
// is the one pool/tests/mine_view_spec.mjs pins (VECTOR there), so the Dart
// wallet, the pool and ShearK sign and check the same bytes.

const _vectorViewKey =
    '6101dc924a8372676b89751400eae9cdc442fb25148b7bbbff4a656612617e4535bebeff2292a76c7eb477ab2f17a1018ba6e79c62d1b4d616d6bcc203f3f7b67c877b6ed77d1724373b3d67821d35792a6acfe2da8aaac374dff4b38aa7d75656b2c6911a839e9d3a8138817025304cadd5c854e58948a8aa6781b5d805850340576a44a2b54a5c025ad932fe57238cc458bbc29c6aca484eee9eb0f4dfb73f';
const _vectorDest20 = 'bd8e0fa135019df613152c783c119319ca97e07f';
const _vectorLoginSig =
    '101b6490dadb4e6095a1fbeeafba52d48dcd14884d775041c40b2513961756ed8222937f1ee8be0ef8e3f69b844d1e799361e9446b380af1ac570f65e8749407';
const _book = 'shear-testnet-v12';
const _fee = 'ssa1vectorpoolfeedest';
const _tag = 'm0123abcd';

Uint8List _fill(int b) => Uint8List.fromList(List<int>.filled(32, b));
String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

void main() {
  test('the --view-key and the login answer match the JS vector byte for byte', () {
    final key = mineViewKey(spendSeed: _fill(0x11), shared: _fill(0x22), name: _book)!;
    expect(key.length, kMineViewKeyBytes);
    expect(_hex(key), _vectorViewKey);
    final deleg = Uint8List.fromList(key.sublist(0, 128));
    final seed = Uint8List.fromList(key.sublist(128));
    final got = verifyMineViewDelegation(deleg, _book)!;
    expect(_hex(got.dest20), _vectorDest20);
    final sig = signMineViewLogin(seed, _book, _fee, _tag, _fill(0x33))!;
    expect(_hex(sig), _vectorLoginSig);
    expect(verifyMineViewLogin(got.viewPub, sig, _book, _fee, _tag, _fill(0x33)), isTrue);
    expect(verifyMineViewLogin(got.viewPub, sig, _book, _fee, 'm0123abce', _fill(0x33)), isFalse);
    expect(verifyMineViewLogin(got.viewPub, _unhex(_vectorLoginSig), _book, '${_fee}x', _tag, _fill(0x33)), isFalse);
  });

  test('a delegation reads only on its own book and with its own owner signature', () {
    final key = mineViewKey(spendSeed: _fill(0x11), shared: _fill(0x22), name: _book)!;
    final deleg = Uint8List.fromList(key.sublist(0, 128));
    expect(verifyMineViewDelegation(deleg, 'shear-testnet-v11'), isNull);
    final broken = Uint8List.fromList(deleg)..[100] ^= 1;
    expect(verifyMineViewDelegation(broken, _book), isNull);
  });

  test('each dest has its own view key', () {
    final a = mineViewKey(spendSeed: _fill(0x11), shared: _fill(0x22), name: _book)!;
    final b = mineViewKey(spendSeed: _fill(0x11), shared: _fill(0x23), name: _book)!;
    expect(_hex(a.sublist(128)), isNot(_hex(b.sublist(128))));
    expect(_hex(a.sublist(32, 64)), isNot(_hex(b.sublist(32, 64))));
  });

  test('the --view-key never carries the spend key, and its view seed cannot sign for the owner', () {
    final spendSeed = _fill(0x11);
    final key = mineViewKey(spendSeed: spendSeed, shared: _fill(0x22), name: _book)!;
    final hex = _hex(key);
    expect(hex.contains(_hex(spendSeed)), isFalse, reason: 'the spend seed');
    // The expanded spend scalar half and the long-term spend pub are not in it either.
    final expanded = sha512.convert(spendSeed).bytes;
    expect(hex.contains(_hex(expanded.sublist(0, 32))), isFalse);
    expect(hex.contains(_hex(ed25519PublicFromSeed(spendSeed))), isFalse);
    final ownerPub = Uint8List.fromList(key.sublist(0, 32));
    final viewPub = Uint8List.fromList(key.sublist(32, 64));
    final seed = Uint8List.fromList(key.sublist(128));
    expect(_hex(ed25519PublicFromSeed(seed)), _hex(viewPub));
    expect(_hex(viewPub), isNot(_hex(ownerPub)));
    // A delegation the view seed signs is not the owner's.
    final dest20 = verifyMineViewDelegation(Uint8List.fromList(key.sublist(0, 128)), _book)!.dest20;
    final other = ed25519PublicFromSeed(_fill(0x44));
    final forged = ed25519Sign(seed, mineViewDelegationMessage(_book, dest20, other)!);
    expect(
      verifyMineViewDelegation(Uint8List.fromList([...ownerPub, ...other, ...forged]), _book),
      isNull,
    );
    // The login domain is not the delegation domain or the mine-base domain.
    expect(utf8.decode(mineViewLoginMessage(_book, _fee, _tag, _fill(0x33))!.sublist(0, kMineViewLoginDomain.length)),
        kMineViewLoginDomain);
    expect(kMineViewLoginDomain, isNot(kMineViewDelegDomain));
  });
}
