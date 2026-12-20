// Test support: the chain a test wallet signs spends for (R07).
//
// A spend signature names the book and the hash of the chain's height-1
// block. The wallet computes that hash itself from header 1 (ShearHash-v3,
// the native libshear_v3), so a test gives the wallet a height-1 header the
// way a node does, never a ready-made hash:
//   - a node double mixes in [ServesGenesisHeader] and serves header 1;
//   - a ledger with no node is handed header 1 by [bindTestSpendChain].
// Tests that call the message builders directly pass [kTestSpendGenesis].
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_hash.dart';
import 'package:shear_wallet/shear_identity.dart' show kBookMagic;
import 'package:shear_wallet/shear_ledger.dart';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// A height-1 header: version 1, the chain's zero parent, a time and a
/// 4-bit target. [salt] makes another chain's header 1.
Uint8List testGenesisHeader({int salt = 0}) {
  final h = Uint8List(shearHeaderLen);
  h[0] = 1;
  var ts = 1599904780000 + salt;
  for (var i = 0; i < 8; i++) {
    h[100 + i] = ts & 0xff;
    ts >>= 8;
  }
  var bits = 4 * 65536;
  for (var i = 0; i < 4; i++) {
    h[108 + i] = bits & 0xff;
    bits >>= 8;
  }
  h[80] = salt & 0xff;
  return h;
}

String testGenesisHeaderHex({int salt = 0}) => _hex(testGenesisHeader(salt: salt));

/// A header above height 1: it links to a parent, so it is not a genesis.
Uint8List testTipHeader({int salt = 0}) {
  final h = testGenesisHeader(salt: salt);
  for (var i = 4; i < 36; i++) {
    h[i] = 0xa0 + (i & 0x0f);
  }
  return h;
}

String testTipHeaderHex({int salt = 0}) => _hex(testTipHeader(salt: salt));

/// The genesis hash a wallet computes from [testGenesisHeader]: ShearHash-v3.
Uint8List testGenesisHash({int salt = 0}) {
  final digest = shearHashV3(testGenesisHeader(salt: salt));
  expect(digest, isNotNull, reason: 'libshear_v3 hashes header 1');
  return digest!;
}

String testGenesisHashHex({int salt = 0}) => _hex(testGenesisHash(salt: salt));

/// One shared spend-message vector (crypto/vectors/<name>): the chain it
/// names and the message JS spendMessage gives for the body in its comments.
class SpendVector {
  SpendVector(this.book, this.genesis, this.message);

  final String book;
  final Uint8List genesis;

  /// 64 hex.
  final String message;
}

/// Reads the `key value` lines of crypto/vectors/[name]. `#` lines are comments.
SpendVector readSpendVector(String name) {
  final repo = Directory.current.path.replaceAll('\\', '/').endsWith('/wallet')
      ? Directory.current.parent.path
      : Directory.current.path;
  final fields = <String, String>{};
  for (final raw in File('$repo/crypto/vectors/$name').readAsLinesSync()) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final at = line.indexOf(' ');
    expect(at, greaterThan(0), reason: '$name: not a "key value" line: $line');
    fields[line.substring(0, at)] = line.substring(at + 1).trim();
  }
  // A name that is not ASCII is given as its UTF-8 bytes in hex (book_utf8).
  final bookUtf8 = fields['book_utf8'] ?? '';
  final book = fields['book'] ??
      utf8.decode([
        for (var i = 0; i + 1 < bookUtf8.length; i += 2) int.parse(bookUtf8.substring(i, i + 2), radix: 16),
      ]);
  final genesisHex = fields['genesis'] ?? '';
  final message = fields['message'] ?? '';
  expect(book, isNotEmpty, reason: '$name names its book');
  expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(genesisHex), isTrue, reason: '$name names a 32-byte genesis');
  expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(message), isTrue, reason: '$name carries a 32-byte message');
  final genesis = Uint8List.fromList([
    for (var i = 0; i < 64; i += 2) int.parse(genesisHex.substring(i, i + 2), radix: 16),
  ]);
  return SpendVector(book, genesis, message);
}

/// The book name for tests that call the message builders directly: the
/// book a ledger binds unless a test sets another (ShearLedger.bookMagic).
const String kTestSpendBook = kBookMagic;

/// A 32-byte genesis hash for tests that call the message builders directly.
final Uint8List kTestSpendGenesis = Uint8List.fromList(List<int>.filled(32, 0x5a));

/// Hand [ledger] header 1 of the test chain, as a header read does.
void bindTestSpendChain(ShearLedger ledger, {int salt = 0}) {
  expect(
    ledger.noteGenesisHeader(testGenesisHeaderHex(salt: salt)),
    isTrue,
    reason: 'a height-1 header',
  );
}

/// A node double that serves header 1, as a real node does. Set
/// [genesisHeaderHex] to null for a node that has no header-1 route, or to
/// another header for a node that serves something else there.
mixin ServesGenesisHeader on ShearPoolClient {
  String? genesisHeaderHex = testGenesisHeaderHex();

  /// How many times the wallet read header 1 here.
  int genesisReads = 0;

  @override
  Future<String?> headerOneHex() async {
    genesisReads += 1;
    return genesisHeaderHex;
  }
}
