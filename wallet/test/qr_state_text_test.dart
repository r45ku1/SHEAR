// The saved state as text (qr_state_text.dart): the same characters jsonEncode gives of the state, made in turns,
// of the state as it was when the save began. And the ways it goes: from the wallet to the file and back without
// the UI isolate ever holding it as maps.
// Against crypto/vectors/qr_wallet_notes.json and the files of wallet 11.3.0 in test/fixtures.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_scan.dart' show QrScanCredit;
import 'package:shear_wallet/qr/qr_state_lean.dart';
import 'package:shear_wallet/qr/qr_state_text.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_session.dart';

Uint8List _b(Object? h) => qrHexBytes(h);
Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);
late BigInt _start;

class _Node implements QrWalletSource {
  _Node(this.blocks, {int? tip}) : tip = tip ?? blocks.length;
  final List<Map<String, dynamic>> blocks;
  final int tip;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, _start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(_b(blocks[h - 1]['served'])), null)];
  @override
  void close([String reason = 'done']) {}
}

void main() {
  test('pieces of text are the text jsonEncode gives', () {
    String of(Iterable<String> pieces) => pieces.join();
    expect(of(qrTextObject(const [])), '{}');
    expect(of(qrTextList(const [])), '[]');
    expect(of(qrTextObject([('a"b', '1'), ('l', qrTextList(['1', '2'])), ('o', qrTextObject(const [])), ('z', 'null')])),
        jsonEncode({'a"b': 1, 'l': [1, 2], 'o': <String, Object?>{}, 'z': null}));
    final state = {'x': 'ä"\n', 'n': [1, null]};
    final text = QrStateText(['{"x":', '${jsonEncode('ä"\n')},"n"', ':[1,null]}']);
    expect(text.decode(), state);
    expect(qrJsonWithText({'a': 1, 'qrState': text, 'b': 'é'}), jsonEncode({'a': 1, 'qrState': state, 'b': 'é'}));
    expect(qrJsonWithText({'a': 1}), '{"a":1}');
    expect(jsonEncode({'qrState': text}), jsonEncode({'qrState': state}), reason: 'where nobody splices it, it is the state');
    final cut = text.read((s) => s..remove('n'));
    expect(qrJsonWithText({'qrState': cut}), jsonEncode({'qrState': {'x': 'ä"\n'}}), reason: 'a text to be read otherwise is not written as it is');
  });

  test('the text is made in turns: after each one the thread is free', () async {
    var turns = 0;
    final made = await qrTextInTurns(Iterable.generate(50, (i) {
      final w = Stopwatch()..start();
      while (w.elapsedMicroseconds < 1000) {}
      return '$i,';
    }), breath: () async => turns++, turn: const Duration(milliseconds: 4));
    expect(made.parts.join(), [for (var i = 0; i < 50; i++) '$i,'].join());
    expect(turns, greaterThanOrEqualTo(10), reason: '50 ms of work in turns of 4');
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final main = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final branch = [...main.take(v['fork'] as int), ...(v['branch'] as List).cast<Map<String, dynamic>>()];
  final wallets = (v['wallets'] as Map).cast<String, Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  _start = BigInt.parse(g['timeMs'] as String);
  final genesis = QrChainPoint(id: _b(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final now = BigInt.parse('9000000000000');
  final alice = QrWalletKeys.fromSeed(_b(wallets['alice']!['seed']));
  final tag = qrClaimKeyTag(qrClaimKeySecret(alice.sk));

  QrWalletSync fresh() => QrWalletSync(ledger: QrWalletLedger(keys: alice, codes: QrPrivateCodes.fresh(birth: 0)), genesis: genesis, hash: _sha, nowMs: () => now);
  Future<void> to(QrWalletSync s, List<Map<String, dynamic>> chain, int tip) async =>
      expect((await s.follow(_Node(chain, tip: tip), work: QrWorkPolicy.every())).ok, isTrue);
  String line(int i) {
    final secret = Uint8List(32)..[0] = i;
    return '${jsonEncode({'s': qrHexOf(secret), 'commitment': qrHexOf(qrShareCommit(tag, secret))})}\n';
  }

  test('of a wallet at every height, on both branches, with shares and with what stands beside it', () async {
    final s = fresh();
    final beside = <String, Object?>{'votes': [{'lock': 'ab', 'tags': [1]}], 'coinGoal': null, 'unfinished': 'ä"'};
    void same(String at) {
      expect(s.text().join(), jsonEncode(s.toJson()), reason: at);
      expect(s.text(beside).join(), jsonEncode({...s.toJson(), ...beside}), reason: at);
    }

    same('before block 1');
    for (var h = 1; h <= main.length; h++) {
      await to(s, main, h);
      if (h % 10 == 3) s.ledger.importMinedShares(line(h));
      same('height $h');
    }
    // Over to the other branch: what was kept as text of the first is not of this one.
    await to(s, branch, branch.length);
    same('the other branch');
    final again = QrWalletSync.resume(jsonDecode(s.text().join()) as Map<String, dynamic>, keys: alice, genesis: genesis, hash: _sha, nowMs: () => now);
    expect(again.text().join(), s.text().join(), reason: 'read back');
    s.startAgain();
    same('read again from the start');
  }, skip: skip);

  test('is of the moment it is asked for, whatever is read while it is made', () async {
    final s = fresh();
    await to(s, main, 40);
    final want = jsonEncode(s.toJson());
    final votes = [1];
    final pieces = s.text({'votes': votes}).iterator..moveNext();
    votes.add(2);
    await to(s, main, main.length);
    s.ledger.importMinedShares(line(1));
    final got = StringBuffer(pieces.current);
    while (pieces.moveNext()) {
      got.write(pieces.current);
    }
    expect(got.toString(), '${want.substring(0, want.length - 1)},"votes":[1]}');
    expect(s.text().join(), jsonEncode(s.toJson()), reason: 'and the next is of the next');
  }, skip: skip);

  test('credits kept as text are written again when they are others', () {
    QrScanCredit credit(int i) => QrScanCredit(Uint8List(48)..[0] = i & 255, BigInt.from(i), i);
    final texts = QrCreditTexts();
    List<Object?> read(List<QrScanCredit> l) => [for (final e in jsonDecode(texts.of(l, [for (final x in l) x.position + 1]).join()) as List) (e as Map)['amount']];
    final a = [for (var i = 0; i < 3 * QrCreditTexts.run + 5; i++) credit(i)];
    List<Object?> want(List<QrScanCredit> l) => [for (final x in l) '${x.amount}'];
    expect(read(a), want(a));
    final cut = a.sublist(0, QrCreditTexts.run + 7);
    expect(read(cut), want(cut));
    final other = [...cut, for (var i = 0; i < 900; i++) credit(5000 + i)];
    expect(read(other), want(other));
    final changed = [...other]..[3] = credit(77);
    expect(read(changed), want(changed));
    expect(read(const []), isEmpty);
  });

  test('a file of wallet 11.3.0 is the same wallet when read lean, and is written as text as it was as maps', () {
    for (final name in ['entered', 'made', 'restored']) {
      final file = File('test/fixtures/qr_wallet_file_11_3_0_$name.json').readAsStringSync();
      Map<String, dynamic> read() => jsonDecode(file) as Map<String, dynamic>;
      final point = QrChainPoint(id: _b(read()['chain']), height: 0, bits: ((read()['held'] as List).first as Map)['bits'] as int, timeMs: BigInt.parse(read()['genesisTimeMs'] as String));
      QrWalletSync open(Map<String, dynamic> j) => QrWalletSync.resume(j, keys: alice, genesis: point, hash: _sha, nowMs: () => now);
      final plain = open(read()), lean = open(qrLeanState(read()));
      expect(jsonEncode(qrLeanState(read())['snaps']).contains('"notes"'), isFalse, reason: name);
      expect(jsonEncode(lean.toJson()), jsonEncode(plain.toJson()), reason: name);
      expect(lean.text().join(), jsonEncode(plain.toJson()), reason: name);
    }
  }, skip: skip);

  group('the session', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('qr_state_text'));
    tearDown(() => dir.deleteSync(recursive: true));
    final state = <String, dynamic>{'v': 1, 'note': 'ä"', 'coinGoal': 'x', 'ledger': {'height': 7}, 'publicAsk': 1};

    test('writes the text it is given, and gives it back as text after an unlock', () async {
      final file = File('${dir.path}/s.json');
      final a = ShearSession(store: file);
      await a.setPassword('pw-pw-pw-pw', confirm: 'pw-pw-pw-pw');
      a.qrStateText = QrStateText(['{"v":1,"note":', '${jsonEncode('ä"')},"coinGoal":"x","ledger":{"height":7},', '"publicAsk":1}']);
      await a.persistDurable();
      final b = ShearSession(store: file);
      await b.unlock('pw-pw-pw-pw');
      expect(b.qrStateText!.parts.join(), jsonEncode(state));
      // Saved again without having been read.
      await b.persistDurable();
      final d = ShearSession(store: file);
      await d.unlock('pw-pw-pw-pw');
      expect(d.qrState, state);
      d.qrState!['v'] = 2;
      await d.persistDurable();
      final e = ShearSession(store: file);
      await e.unlock('pw-pw-pw-pw');
      expect(e.qrState!['v'], 2, reason: 'a state that was asked for is the one that is saved');
    });

    test('a backup leaves out of a text what it leaves out of the state', () async {
      final from = ShearSession(store: File('${dir.path}/from.json'))..qrStateText = QrStateText.of(state);
      final want = ShearSession(store: File('${dir.path}/want.json'))..qrState = state;
      expect(jsonEncode(from.fluxBackup()), jsonEncode(want.fluxBackup()));
      expect(jsonEncode(from.fluxBackup()).contains('coinGoal'), isFalse);
      expect(from.qrState, state, reason: 'the open wallet keeps its own');
    });
  });
}
