// The new-chain wallet opened after login (lib/qr/qr_open_wallet.dart): from the identity's seed and
// the wallet file's saved state, on this network. A state of this chain opens where it stopped; a
// state of another developer chain (same genesis id, another start time) is not opened, and the
// wallet starts from the genesis and says why. The nodes are asked in order: this machine's node,
// the named ones, the seeds. Against crypto/vectors/qr_wallet_notes.json.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_state_text.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource {
  /// The chain's start the node says (PL-11 B); the vector's unless a test gives another.
  BigInt? start;
  bool closed = false;
  _Node(this.blocks) : tip = blocks.length;
  final List<Map<String, dynamic>> blocks;
  final int tip;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start ?? _start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(_b(blocks[h - 1]['served'])), null)];
  @override
  void close([String reason = 'done']) => closed = true;
}

late BigInt _start;

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  _start = BigInt.parse(g['timeMs'] as String);
  final seed = _b((v['wallets'] as Map)['bob']['seed']);
  final view = ((v['wallets'] as Map)['bob'] as Map)['view'] as Map<String, dynamic>;
  final timeMs = BigInt.parse(g['timeMs'] as String);
  final now = BigInt.parse('9000000000000');

  test('the vector chain is a developer chain: its genesis is the regtest network at its start time', () {
    final net = QrNetwork.regtest(genesisTimeMs: timeMs);
    expect(net.genesis.id, _b(g['id']));
    expect(net.genesis.bits, g['bits']);
  });

  test('opened off the UI isolate it is the same wallet, follows with the hash and clock given here, and is saved as text', () async {
    final net = QrNetwork.regtest(genesisTimeMs: timeMs);
    // Not one of the wallet's own machine: that one's work is taken on trust, and nothing would be hashed.
    final node = QrNodeAddress('node.test', net.walletPort);
    var hashed = 0, asked = 0;
    QrStateText? kept;
    Future<QrOpenWallet> open(QrStateText? saved, {required bool off, int? tip, QrNetwork? on}) => (off ? qrOpenWalletOffUi : qrOpenWalletInPlace)(
          seed: seed,
          network: on ?? net,
          saved: saved,
          nodes: () => [node],
          save: (_) async => fail('the state is handed over as text'),
          saveText: (s) async => kept = s,
          connect: (_) async => _Node(tip == null ? blocks : blocks.sublist(0, tip)),
          hash: (h) {
            hashed++;
            return _sha(h);
          },
          nowMs: () {
            asked++;
            return now;
          },
        );

    final half = await open(null, off: true, tip: 50);
    expect(half.startedAgain, isNull);
    await half.controller.round();
    expect(half.controller.sync.ledger.height, 50);
    expect(hashed, greaterThan(0));
    expect(asked, greaterThan(0));
    final vote = {'lock': 'ab' * 48, 'choice': 'down', 'tags': [1], 'ballot': 1, 'fee': '1000'};
    final file = QrStateText.of(kept!.decode()..['votes'] = [vote]);
    for (final off in [true, false]) {
      final w = await open(file, off: off);
      expect(w.startedAgain, isNull);
      expect(jsonEncode(w.controller.sync.toJson()), jsonEncode(half.controller.sync.toJson()), reason: 'off: $off');
      expect(w.controller.votesQueued, 1, reason: 'what stands beside the chain read comes with it');
      kept = null;
      await w.controller.saveState();
      expect(kept!.decode()['votes'], hasLength(1), reason: 'and goes into the file again');
      await w.controller.round();
      expect(w.controller.spendable.toString(), (view['spendable'] as List).last);
      expect((kept!.decode()['ledger'] as Map)['height'], blocks.length);
      final other = await open(file, off: off, on: QrNetwork.regtest(genesisTimeMs: timeMs + BigInt.from(1000)));
      expect(other.startedAgain, 'qr_state_chain');
      expect(other.controller.votesQueued, 1, reason: 'as the published wallets have it: the chain decides at the cast');
      final bent = file.decode();
      ((((bent['ledger'] as Map)['notes'] as List).first) as Map)['value'] = '1';
      expect((await open(QrStateText.of(bent), off: off)).startedAgain, 'qr_state_note', reason: 'a wrong note is refused, off: $off');
    }
  }, skip: skip);

  test('a state of this chain opens where it stopped; one of another start time starts again and says why', () async {
    final net = QrNetwork.regtest(genesisTimeMs: timeMs);
    final node = QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true);
    Map<String, Object?>? kept;
    QrOpenWallet open(Map<String, dynamic>? saved, QrNetwork n) => qrOpenWallet(
          seed: seed,
          network: n,
          saved: saved,
          nodes: () => [node],
          save: (s) async => kept = s,
          connect: (_) async => _Node(blocks),
          hash: _sha,
          nowMs: () => now,
        );

    final first = open(null, net);
    expect(first.startedAgain, isNull);
    await first.controller.round();
    expect(first.controller.phase, QrWalletPhase.atTip);
    expect(first.controller.spendable.toString(), (view['spendable'] as List).last);
    expect(kept, isNotNull);
    final saved = jsonDecode(jsonEncode(kept)) as Map<String, dynamic>;

    final again = open(saved, net);
    expect(again.startedAgain, isNull);
    expect(again.controller.sync.ledger.height, blocks.length);
    expect(again.controller.sync.ledger.spendable.toString(), (view['spendable'] as List).last);

    // A vote the wallet was still to cast is in the state and comes back with it (C-1162).
    final vote = {'lock': 'ab' * 48, 'choice': 'down', 'tags': [1], 'ballot': 1, 'fee': '1000'};
    final withVote = open({...saved, 'votes': [vote]}, net);
    expect(withVote.startedAgain, isNull);
    expect(withVote.controller.votesQueued, 1);
    expect(withVote.controller.sync.ledger.height, blocks.length);
    // A save made for anything else keeps that vote: an import of mined shares, and a change of
    // the private codes (C-1163 item 1). The wallet is opened again from what each one wrote.
    String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    final tag = qrClaimKeyTag(qrClaimKeySecret(withVote.keys.sk));
    final secret = Uint8List(32)..[0] = 9;
    final commitment = qrShareCommit(tag, secret);
    kept = null;
    await withVote.controller.importMinedShares('${jsonEncode({'s': hex(secret), 'commitment': hex(commitment)})}\n');
    expect(kept!['votes'], hasLength(1));
    final afterImport = open(jsonDecode(jsonEncode(kept)) as Map<String, dynamic>, net);
    expect(afterImport.startedAgain, isNull);
    expect(afterImport.controller.votesQueued, 1, reason: 'the queued vote is in what the import saved');
    expect(afterImport.controller.sync.ledger.shareSecret(commitment), isNotNull);
    kept = null;
    await afterImport.controller.saveState();
    expect(kept!['votes'], hasLength(1));
    expect(open(jsonDecode(jsonEncode(kept)) as Map<String, dynamic>, net).controller.votesQueued, 1);
    // What is not a vote is left out, and the wallet opens all the same.
    final odd = open({
      ...saved,
      'votes': [
        7,
        {...vote, 'lock': 'zz'},
        {...vote, 'choice': 'sideways'},
        {...vote, 'tags': <int>[]},
        {...vote, 'tags': [1, 1]},
        {...vote, 'tags': [2]},
        {...vote, 'ballot': '1'},
        {...vote, 'fee': '-1'},
      ],
    }, net);
    expect(odd.startedAgain, isNull);
    expect(odd.controller.votesQueued, 0);

    final other = open(saved, QrNetwork.regtest(genesisTimeMs: timeMs + BigInt.from(1000)));
    expect(other.startedAgain, 'qr_state_chain');
    expect(other.controller.sync.ledger.height, 0);

    // What the wallet was merging coins for comes back with a state of this chain, and never
    // with one the wallet refused: a goal of the old chain would pay its payee on the new one
    // (round 2, WH N-P3-4).
    final goal = {'kind': 'coins', 'need': '1000000', 'fee': '1000', 'steps': 1, 'step': 0, 'waiting': <String>[]};
    expect(open({...saved, 'coinGoal': goal}, net).controller.coinGoal, isNotNull, reason: 'control: a goal of this chain is read back');
    final otherGoal = open({...saved, 'coinGoal': goal}, QrNetwork.regtest(genesisTimeMs: timeMs + BigInt.from(1000)));
    expect(otherGoal.startedAgain, 'qr_state_chain');
    expect(otherGoal.controller.coinGoal, isNull, reason: 'nothing of a refused state is used');

    // The send the wallet was making by itself when it was closed is said when it is opened
    // again, and is no goal: it is never made a second time (round 3, FUX P3-3, WH P3-4, CA P3-3).
    final cut = open({...saved, 'coinEnding': 'send:75000000000'}, net);
    expect(cut.startedAgain, isNull);
    expect(cut.controller.coinGoal, isNull);
    expect(cut.controller.coinFault, 'qr_goal_closed:send:75000000000');
    expect(qrCoinGoalLine(cut.controller), contains('check History before you send again'));
    final otherCut = open({...saved, 'coinEnding': 'send:75000000000'}, QrNetwork.regtest(genesisTimeMs: timeMs + BigInt.from(1000)));
    expect(otherCut.startedAgain, 'qr_state_chain');
    expect(otherCut.controller.coinFault, isNull, reason: 'a send of the old chain is not spoken of on this one');

    // A state saved on any other chain is never opened on mainnet: the wallet starts mainnet
    // from its genesis.
    final main = open(saved, QrNetwork.public('mainnet'));
    expect(main.startedAgain, 'qr_state_chain');
    expect(main.controller.sync.ledger.height, 0);
    expect(main.network.name, 'shear-mainnet-q1');
  }, skip: skip);

  // A guard: it fails when qrOpenWallet no longer hands hashOff or breath on to the follow. Both are
  // null by default, which is the way that holds the screen still.
  test('CA-R6-F2 / FUX-r6-P3-1: the follow hashes and takes its turns with what the wallet was opened with', () async {
    var hashed = 0, turns = 0;
    Future<Uint8List?> off(Uint8List header) async {
      hashed += 1;
      return Uint8List(32)..[31] = 1;
    }

    Future<void> turn() async => turns += 1;
    final w = qrOpenWallet(
      seed: seed,
      network: QrNetwork.regtest(genesisTimeMs: timeMs),
      saved: null,
      // Not on the own machine: the wallet hashes for itself.
      nodes: () => [const QrNodeAddress('node-a.example', 30604)],
      save: (_) async {},
      connect: (_) async => _Node(blocks),
      hash: (_) => throw StateError('hashed where the follow runs'),
      hashOff: off,
      breath: turn,
      nowMs: () => now,
    );
    addTearDown(w.controller.dispose);
    expect(w.controller.sync.hashOff, off);
    expect(w.controller.sync.breath, turn);
    await w.controller.round();
    expect(w.controller.phase, QrWalletPhase.atTip, reason: 'control: ${w.controller.lastFault}');
    expect(hashed, greaterThan(0));
    expect(turns, greaterThan(0));
  }, skip: skip);

  test('a wallet joins a pinned network without asking a node (mainnet first), and the developer chain only while the pins are empty', () async {
    final node = QrNodeAddress('127.0.0.1', 30604, ownMachine: true);
    final at = _Node(blocks)..start = timeMs + BigInt.from(7);
    final live = await qrJoinNetwork([node], (_) async => at);
    expect(live!.name, 'shear-mainnet-q1');
    expect(live.genesis.timeMs, BigInt.parse('1797811200000'));
    expect(at.closed, isFalse);
    // With mainnet's pin empty, the pinned testnet is joined the same way.
    final testnetOnly = <String, QrGenesisPin?>{'testnet': qrPinnedGenesis['testnet'], 'mainnet': null};
    final test = await qrJoinNetwork([node], (_) async => at, pinned: testnetOnly);
    expect(test!.name, 'shear-testnet-q1');
    expect(test.genesis.timeMs, BigInt.parse('1797726300000'));
    expect(at.closed, isFalse);
    final emptyPin = <String, QrGenesisPin?>{'testnet': null, 'mainnet': null};
    final joined = await qrJoinNetwork([node], (_) async => at, pinned: emptyPin);
    expect(joined!.genesis.timeMs, timeMs + BigInt.from(7));
    expect(joined.genesis.id, QrNetwork.regtest(genesisTimeMs: timeMs).genesis.id);
    expect(at.closed, isTrue);
    expect(await qrJoinNetwork([node], (_) async => throw const SocketException('refused'), pinned: emptyPin), isNull);
    final refused = await qrJoinNetwork([node], (_) async => throw const SocketException('refused'));
    expect(refused!.name, 'shear-mainnet-q1');
    expect(refused.genesis.timeMs, BigInt.parse('1797811200000'));
  });

  test('the nodes are asked in order: this machine, the named ones, the seeds; each once', () {
    final net = QrNetwork.regtest(genesisTimeMs: timeMs);
    final seeds = [const QrNodeAddress('seed.example', 30604)];
    final list = qrWalletNodes(net, ownMachine: true, named: ['10.1.2.3:30604', 'nowhere', '[::1]:30604', '10.1.2.3:30604', 'seed.example:30604'], seeds: seeds);
    expect([for (final a in list) '${a.host}:${a.port}:${a.ownMachine}'], ['127.0.0.1:${net.walletPort}:true', '10.1.2.3:30604:false', '::1:30604:false', 'seed.example:30604:false']);
    expect(qrWalletNodes(net, ownMachine: false).isEmpty, isTrue);
    for (final bad in ['', 'host', 'host:0', 'host:70000', 'a b:1']) {
      expect(qrParseNode(bad), isNull, reason: bad);
    }
  });

  // Lanes C-1163 item 1 (PSA P3-1, CA F1). A save of the chain state alone writes the queued
  // votes out of the wallet file. The controller is the one place that puts the state together.
  test('no code saves the chain state without the votes still to cast', () {
    final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    final alone = RegExp(r'save\(\s*[A-Za-z_.!?]*sync\.toJson\(\)');
    for (final f in files) {
      expect(alone.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
    }
    final controller = File('lib/qr/qr_wallet_controller.dart').readAsStringSync();
    expect('save(_state())'.allMatches(controller), hasLength(1), reason: 'one place writes the state');
  });
}
