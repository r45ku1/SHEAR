// A state a wallet keeps to go back to holds none of the wallet's notes, note paths or locks
// (handoff plan of 24 Dec 2026, step 1). A wallet keeps about 64 such states. Each of them used
// to hold every note again with its 40-node path, so a wallet of 400 notes wrote its notes 65
// times at every save, and shewall.bin grew with them. The ledger works the notes, the paths
// and the locks of an earlier block out of its own: those made up to that block, unspent where
// the spend came later.
// Against crypto/vectors/qr_wallet_notes.json.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_state_lean.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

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
  group('the tree cut back to an earlier size', () {
    Uint8List leaf(int i) => Uint8List(48)
      ..[0] = i >> 8
      ..[1] = i & 255
      ..[47] = 7;
    const size = 70;
    bool own(int i) => i % 3 == 0 || i == 1 || i == 62 || i == 63 || i == 64;
    QrNoteTree upTo(int n) {
      final t = QrNoteTree();
      for (var i = 0; i < n; i++) {
        t.append(leaf(i), mark: own(i));
      }
      return t;
    }

    test('is the tree that stopped there, at every size, and reads on to the same tree', () {
      final full = jsonEncode(upTo(size).snapshot().toJson());
      for (var n = 0; n <= size; n++) {
        final t = upTo(size);
        final bare = upTo(n).snapshot().bare();
        expect((bare.toJson()['marks'] as Map), isEmpty);
        t.cut(bare);
        expect(jsonEncode(t.snapshot().toJson()), jsonEncode(upTo(n).snapshot().toJson()), reason: 'size $n');
        for (var i = n; i < size; i++) {
          t.append(leaf(i), mark: own(i));
        }
        expect(jsonEncode(t.snapshot().toJson()), full, reason: 'on from $n');
      }
    });

    test('a tree is not cut to a larger size, and nothing changes', () {
      final t = upTo(20);
      final was = jsonEncode(t.snapshot().toJson());
      expect(() => t.cut(upTo(21).snapshot().bare()), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_tree_size')));
      expect(jsonEncode(t.snapshot().toJson()), was);
    });
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final main = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final fork = v['fork'] as int;
  final branch = [...main.take(fork), ...(v['branch'] as List).cast<Map<String, dynamic>>()];
  final wallets = (v['wallets'] as Map).cast<String, Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  _start = BigInt.parse(g['timeMs'] as String);
  final genesis = QrChainPoint(id: _b(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final now = BigInt.parse('9000000000000');
  final alice = QrWalletKeys.fromSeed(_b(wallets['alice']!['seed']));
  final privateAt = wallets['alice']!['privateAt'] as int;

  QrWalletSync fresh({int depth = qrReorgMaxDepth}) => QrWalletSync(
      ledger: QrWalletLedger(keys: alice, codes: QrPrivateCodes.fresh(birth: 0)), genesis: genesis, hash: _sha, nowMs: () => now, reorgMaxDepth: depth);
  Map<String, dynamic> text(Object? state) => jsonDecode(jsonEncode(state)) as Map<String, dynamic>;
  QrWalletSync load(Object? state, {int depth = qrReorgMaxDepth}) =>
      QrWalletSync.resume(text(state), keys: alice, genesis: genesis, hash: _sha, nowMs: () => now, reorgMaxDepth: depth);
  Future<void> to(QrWalletSync s, List<Map<String, dynamic>> chain, int tip) async {
    if (s.ledger.height < privateAt && tip >= privateAt) {
      if (privateAt - 1 > s.ledger.height) expect((await s.follow(_Node(chain, tip: privateAt - 1), work: QrWorkPolicy.every())).ok, isTrue);
      s.ledger.codes.make(s.ledger.keys, height: privateAt);
    }
    final r = await s.follow(_Node(chain, tip: tip), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: '$tip ${r.reason}');
  }

  String whole(QrWalletLedger l) => jsonEncode(l.snapshot().toJson());

  test('a state to go back to holds no note, no path and no lock, only how many there were', () async {
    final s = fresh();
    await to(s, main, main.length);
    expect(s.ledger.notes.length, greaterThan(3), reason: 'the vectors give this wallet notes');
    final state = text(s.toJson());
    for (final e in (state['snaps'] as Map<String, dynamic>).entries) {
      final snap = e.value as Map<String, dynamic>;
      final h = int.parse(e.key);
      expect(snap.containsKey('notes'), isFalse, reason: 'the state at $h holds the notes');
      expect(snap['noteCount'], s.ledger.notes.where((n) => n.height <= h).length, reason: 'the state at $h');
      expect((snap['tree'] as Map)['marks'], isEmpty, reason: 'the state at $h holds note paths');
      final locks = snap['lockBook'] as Map<String, dynamic>;
      expect(locks.containsKey('locks'), isFalse, reason: 'the state at $h holds the locks');
      expect(locks['lockCount'], isA<int>());
    }
    // The wallet's own state still has each note, once.
    expect((state['ledger'] as Map)['notes'], hasLength(s.ledger.notes.length));
  }, skip: skip);

  test('going back to every block gives the ledger that read the chain up to that block', () async {
    final s = fresh();
    final kept = <int, Object?>{};
    final was = <int, String>{};
    for (var h = 1; h <= main.length; h++) {
      await to(s, main, h);
      kept[h] = text(s.ledger.snapshot(light: true).toJson());
      was[h] = whole(s.ledger);
    }
    // Spends are on this chain, so a note is unspent again on the way back.
    expect(s.ledger.notes.where((n) => n.spentAt != null), isNotEmpty);
    final tip = s.ledger.snapshot();
    for (var h = main.length; h >= 1; h--) {
      // From the tip in one step, through the wallet file's form.
      s.ledger.restore(tip);
      expect(whole(s.ledger), was[main.length]);
      s.ledger.restore(QrLedgerSnapshot.fromJson(kept[h], alice));
      expect(whole(s.ledger), was[h], reason: 'back to $h');
    }
  }, skip: skip);

  test('a note spent deeper than a move can reach keeps its path as long as a kept state is before the spend', () async {
    final s = fresh();
    await to(s, main, main.length);
    final spends = {for (final n in s.ledger.notes) if (n.spentAt != null) n.spentAt!};
    expect(spends, isNotEmpty);
    for (var depth = 1; depth < main.length; depth++) {
      final d = fresh(depth: depth);
      await to(d, main, main.length);
      // The file opens, so each kept state holds against the ledger ...
      final again = load(d.toJson(), depth: depth);
      expect(jsonEncode(again.toJson()), jsonEncode(d.toJson()), reason: 'depth $depth');
    }
    // ... and a move of the deepest kind lands on the other branch's own ledger.
    final deep = fresh(depth: main.length - fork);
    await to(deep, main, main.length);
    final r = await deep.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
    final straight = fresh();
    await to(straight, branch, branch.length);
    Object? sums(QrWalletSync w) => [for (final n in w.ledger.notes) [n.position, '${n.value}', n.spentAt]];
    expect(jsonEncode(sums(deep)), jsonEncode(sums(straight)));
  }, skip: skip);

  // The form wallets 11.2.1 and 11.3.0 wrote: a light state with its notes, paths and locks.
  Future<Map<String, dynamic>> oldForm(QrWalletSync s, int tip) async {
    final state = text(s.toJson());
    final snaps = state['snaps'] as Map<String, dynamic>;
    for (final key in snaps.keys.toList()) {
      final at = fresh();
      if (key != '0') await to(at, main, int.parse(key));
      final full = text(at.ledger.snapshot().toJson());
      final counts = snaps[key] as Map<String, dynamic>;
      snaps[key] = full
        ..remove('credits')
        ..remove('shares')
        ..remove('claimNullifiers')
        ..remove('landings')
        ..['creditCount'] = counts['creditCount']
        ..['claimNullifierCount'] = counts['claimNullifierCount'];
      // They wrote how many votes a ballot of a kept state had, not the votes.
      (full['lockBook'] as Map)['ballot'] = (counts['lockBook'] as Map)['ballot'];
    }
    return state;
  }

  test('a file of the published wallets opens, is written without the notes from then on, and still changes branch', () async {
    final s = fresh();
    await to(s, main, 112);
    final loaded = load(await oldForm(s, 112));
    expect(whole(loaded.ledger), whole(s.ledger));
    expect(jsonEncode(loaded.toJson()['snaps']).contains('"notes"'), isFalse);
    expect(jsonEncode(loaded.toJson()['snaps']), jsonEncode(s.toJson()['snaps']));
    final r = await loaded.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
    final straight = fresh();
    await to(straight, branch, branch.length);
    expect(whole(loaded.ledger), whole(straight.ledger));
  }, skip: skip);

  test('an old state the ledger cannot give back is kept as it was, and going back to it still works', () async {
    final s = fresh();
    await to(s, main, 112);
    final state = await oldForm(s, 112);
    // A published wallet drops the path of a deeply spent note while a kept state is still before the spend.
    final spent = s.ledger.notes.firstWhere((n) => n.spentAt != null && n.spentAt! > qrWalletRange);
    final marks = ((state['ledger'] as Map)['tree'] as Map)['marks'] as Map;
    expect(marks.remove('${spent.position}'), isNotNull);
    final before = (spent.spentAt! - 1) ~/ qrWalletRange * qrWalletRange;
    expect(before, greaterThanOrEqualTo(spent.height), reason: 'a kept state has this note unspent');
    final loaded = load(state);
    final snaps = text(loaded.toJson())['snaps'] as Map<String, dynamic>;
    expect((snaps['$before'] as Map).containsKey('notes'), isTrue);
    loaded.ledger.restore(QrLedgerSnapshot.fromJson(snaps['$before'], alice));
    final straight = fresh();
    await to(straight, main, before);
    expect(whole(loaded.ledger), whole(straight.ledger));
  }, skip: skip);

  test('the trees of a kept state are proved, though it holds no note and no path', () async {
    final s = fresh();
    await to(s, main, 112);
    final state = text(s.toJson());
    final old = (await oldForm(s, 112))['snaps'] as Map<String, dynamic>;
    bool refused(void Function() read) {
      try {
        read();
        return false;
      } on QrError catch (e) {
        expect(e.reason, 'qr_state_tree');
        return true;
      }
    }

    void bend(Object? snap, int level) {
      final left = ((snap as Map)['tree'] as Map)['left'] as List;
      final was = left[level] as String;
      left[level] = '${was[0] == '0' ? '1' : '0'}${was.substring(1)}';
    }

    var bent = 0;
    for (final e in (state['snaps'] as Map<String, dynamic>).entries) {
      final size = ((e.value as Map)['tree'] as Map)['size'] as int;
      for (var l = 0; l < qrTreeDepth; l++) {
        if (!(size >> l).isOdd) continue;
        // What the paths of the copy refused in a published wallet's file is refused without the copy too.
        final copy = text(old[e.key]);
        bend(copy, l);
        if (!refused(() => QrLedgerSnapshot.fromJson(copy, alice))) continue;
        final j = text(state);
        bend((j['snaps'] as Map)[e.key], l);
        expect(refused(() => load(j)), isTrue, reason: 'the state at ${e.key}, level $l');
        bent++;
      }
    }
    expect(bent, greaterThan(0), reason: 'control: a node was bent');
    expect(load(state).ledger.height, 112, reason: 'control: the file as it is opens');
  }, skip: skip);

  test('a published wallet\'s file is read without its copies, and gives the wallet it gave with them', () async {
    final s = fresh();
    await to(s, main, 112);
    final old = await oldForm(s, 112);
    final lean = qrLeanState(text(old));
    expect(jsonEncode(lean['snaps']).contains('"notes"'), isFalse, reason: 'no copy is left to prove');
    expect(jsonEncode(lean['snaps']).contains('"locks"'), isFalse);
    expect(jsonEncode(load(lean).toJson()), jsonEncode(load(old).toJson()));
    expect(jsonEncode(qrLeanState(text(lean))), jsonEncode(lean), reason: 'a lean one stays as it is');
    for (final odd in <Map<String, dynamic>>[
      {},
      {'ledger': 7, 'snaps': 7},
      {'ledger': {'notes': [7], 'tree': {}}, 'snaps': {'0': 7}},
      {'ledger': {'notes': <Object?>[], 'tree': 7, 'lockBook': 7}, 'snaps': <String, Object?>{}},
    ]) {
      expect(jsonEncode(qrLeanState(text(odd))), jsonEncode(odd), reason: 'what is not the form is left to the reader of it');
    }
  }, skip: skip);

  test('whatever is wrong in a kept copy is met as before: nothing is taken for right unproved', () async {
    final s = fresh();
    await to(s, main, 112);
    final old = await oldForm(s, 112);
    String outcome(Map<String, dynamic> file) {
      try {
        return jsonEncode(load(file).toJson());
      } on QrError catch (e) {
        return e.reason;
      }
    }

    final good = outcome(old);
    expect(good.startsWith('{'), isTrue, reason: 'control');
    Object? other(Object? v) => switch (v) {
          final int n => n + 1,
          final String t when t.isEmpty => '00',
          final String t => '${t[0] == '1' ? '2' : '1'}${t.substring(1)}',
          null => 1,
          _ => 7,
        };
    final snaps = old['snaps'] as Map<String, dynamic>;
    final key = snaps.keys.last;
    final notes = (snaps[key] as Map)['notes'] as List;
    expect(notes, isNotEmpty);
    final changes = <String, void Function(Map<String, dynamic>)>{
      for (final i in {0, notes.length - 1})
        for (final field in (notes[i] as Map).keys) 'note $i $field': (m) => ((m['notes'] as List)[i] as Map).update(field, other),
      'a note less': (m) => (m['notes'] as List).removeLast(),
      'a note twice': (m) => (m['notes'] as List).add((m['notes'] as List).first),
      'the size': (m) => (m['tree'] as Map).update('size', other),
      'the height': (m) => m.update('height', other),
      'a count of credits': (m) => m['creditCount'] = 1 << 40,
      for (final at in ((snaps[key] as Map)['tree'] as Map)['marks'].keys)
        for (var l = 0; l < 6; l++) 'path $at $l': (m) => (((m['tree'] as Map)['marks'] as Map)[at] as List)[l] = other((((m['tree'] as Map)['marks'] as Map)[at] as List)[l] ?? '0' * 96),
      for (var l = 0; l < 7; l++) 'frontier $l': (m) => ((m['tree'] as Map)['left'] as List)[l] = other(((m['tree'] as Map)['left'] as List)[l] ?? '0' * 96),
    };
    var refused = 0;
    for (final e in changes.entries) {
      final file = text(old);
      e.value((file['snaps'] as Map)[key] as Map<String, dynamic>);
      final before = outcome(text(file)), now = outcome(qrLeanState(text(file)));
      expect(now, before, reason: e.key);
      if (before.startsWith('qr_')) refused++;
    }
    expect(refused, greaterThan(10), reason: 'control: these are refused');
  }, skip: skip);

  test('a kept state whose counts are not the ledger\'s is refused, and nothing changes', () async {
    final s = fresh();
    await to(s, main, 80);
    final state = text(s.toJson());
    Matcher refused(String reason) => throwsA(isA<QrError>().having((e) => e.reason, 'reason', reason));
    Map<String, dynamic> bent(void Function(Map<String, dynamic> snap) change) {
      final out = text(state);
      change((out['snaps'] as Map<String, dynamic>)['64'] as Map<String, dynamic>);
      return out;
    }

    final n = ((state['snaps'] as Map)['64'] as Map)['noteCount'] as int;
    for (final change in <void Function(Map<String, dynamic>)>[
      (m) => m['noteCount'] = n + 1,
      (m) => m['noteCount'] = -1,
      (m) => m['noteCount'] = '$n',
      (m) => m.remove('noteCount'),
      (m) => m['notes'] = <Object?>[],
      (m) => (m['lockBook'] as Map)['lockCount'] = 1,
      (m) => (m['lockBook'] as Map)['lockCount'] = -1,
      (m) => (m['lockBook'] as Map).remove('lockCount'),
      (m) => (m['lockBook'] as Map)['locks'] = <Object?>[],
    ]) {
      expect(() => load(bent(change)), refused('qr_state_shape'));
    }
    expect(load(state).ledger.height, 80);
    // A whole state never holds counts.
    final own = text(state);
    (own['ledger'] as Map)['noteCount'] = 1;
    expect(() => load(own), refused('qr_state_shape'));
  }, skip: skip);
}
