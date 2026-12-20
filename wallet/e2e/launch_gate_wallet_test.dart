// Launch gate, the wallet layer. The real wallet code of the new chain (lib/qr) runs here headless
// against a live Shear Sentinel node of the developer network: the open wallet
// (qr_open_wallet.dart) follows the node over its wallet port, reads the miner's shares file,
// claims by hand and by itself (qr_auto_claim.dart), proves with the prover program, hands its
// claims and its send to the node, and shows Claimable, Pending, Anchoring and Spendable as a
// user sees them.
//
// It does not judge its figures against the chain itself: at every block it reads it writes what
// it shows, and the test that started it (tests/launch_gate/launch_gate_e2e.test.js) checks that
// against the chain it read on its own. What is checked here is the wallet's own word: what its
// claim rule says is due, what its automatic claim took, and that it ends with nothing left to
// claim and every mined unit in Spendable.
//
// It lives outside test/, so the wallet suite does not run it; only the launch-gate test starts
// it, and gives it:
//   SHEAR_LG_WALLET_PORT  the node's wallet port on 127.0.0.1
//   SHEAR_LG_SEED         the wallet's seed, 64 hex digits
//   SHEAR_LG_TAG          the mining tag the miner mines with (shc1...)
//   SHEAR_LG_SHARES       the miner's shares file
//   SHEAR_LG_PAY_TO       a pay code (she1...) to send to
//   SHEAR_LG_CTL          the folder the two sides talk through
// with the wallet's own SHEAR_QR_WALLET_LIB and SHEAR_QR_PROVER.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrSameBytes;
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_claim_tag_text.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_prover.dart';
import 'package:shear_wallet/qr/qr_send_panel.dart' show kQrSendLevy;
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';

String _need(String key) {
  final v = Platform.environment[key];
  if (v == null || v.isEmpty) throw StateError('$key is not set: this test runs under tests/launch_gate/launch_gate_e2e.test.js');
  return v;
}

/// The two sides talk through files: this side asks (`req-N.json`), the stack answers (`ack-N.json`).
class _Stack {
  _Stack(this.dir);
  final String dir;
  int _n = 0;

  Future<Map<String, dynamic>> ask(String op, [Map<String, Object?> more = const {}]) async {
    final n = ++_n;
    final part = File('$dir/req-$n.json.part');
    part.writeAsStringSync(jsonEncode({'op': op, ...more}), flush: true);
    part.renameSync('$dir/req-$n.json');
    final ack = File('$dir/ack-$n.json');
    final end = DateTime.now().add(const Duration(minutes: 40));
    while (!ack.existsSync()) {
      if (DateTime.now().isAfter(end)) throw TimeoutException('the stack did not answer $op');
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    final a = jsonDecode(ack.readAsStringSync()) as Map<String, dynamic>;
    if (a['ok'] != true) throw StateError('the stack refused $op: ${a['error']}');
    return a;
  }

  void log(Map<String, Object?> line) => File('$dir/obs.jsonl').writeAsStringSync('${jsonEncode(line)}\n', mode: FileMode.append, flush: true);
}

Future<void> _until(String what, Future<bool> Function() check, {Duration within = const Duration(minutes: 20)}) async {
  final end = DateTime.now().add(within);
  while (!await check()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
}

void main() {
  test('the wallet claims its mined shares at one confirmation, sees them reach Spendable at the 9-block anchor, spends, and ends with nothing to claim', () async {
    final port = int.parse(_need('SHEAR_LG_WALLET_PORT'));
    final seed = qrHexBytes(_need('SHEAR_LG_SEED'), 32);
    final sharesPath = _need('SHEAR_LG_SHARES');
    final payTo = qrDecodePayCode(_need('SHEAR_LG_PAY_TO'));
    final stack = _Stack(_need('SHEAR_LG_CTL'));
    final failures = <String>[];
    void check(bool ok, String what) {
      if (ok) return;
      failures.add(what);
      stack.log({'t': 'fail', 'msg': what});
    }

    // The chain's start time, from the node, as a wallet that joins the developer chain reads it.
    final book = QrNetwork.regtest(genesisTimeMs: BigInt.zero).book;
    final probe = QrWalletSession(await QrWalletLinkTransport.dial('127.0.0.1', port, book: book));
    final status = await probe.hello();
    probe.close('joined');
    final network = QrNetwork.regtest(genesisTimeMs: status.start);
    final keys = QrWalletKeys.fromSeed(seed);
    expect(qrEncodeClaimTag(qrClaimKeyTag(qrClaimKeySecret(keys.sk))), _need('SHEAR_LG_TAG'), reason: 'the miner mines with this wallet\'s own tag');

    final w = qrOpenWallet(
      seed: seed,
      network: network,
      saved: null,
      nodes: () => [QrNodeAddress('127.0.0.1', port, ownMachine: true)],
      save: (_) async {},
      prove: qrProve,
    );
    final c = w.controller;
    final ledger = c.sync.ledger;

    var imported = 0;
    var logged = -1;
    void observe({bool force = false}) {
      if (c.phase != QrWalletPhase.atTip) return;
      if (ledger.height == logged && !force) return;
      logged = ledger.height;
      stack.log({
        't': 'round',
        'h': ledger.height,
        'cl': [for (final s in ledger.claimableShares) [s.position, s.height, '${s.amount}']],
        'due': ledger.claimDue()?.length,
        'claimable': '${c.claimable}',
        'pend': '${c.pending}',
        'anch': '${c.anchoring}',
        'spend': '${c.spendable}',
        'lspend': '${ledger.spendableLess(const {})}',
        'notes': [for (final n in ledger.notes) [n.position, n.height, '${n.value}', n.spentAt, qrHexOf(n.cm)]],
      });
    }

    // One look, as the open wallet takes one: the shares file read in (whole lines only), then a
    // follow of the node.
    Future<void> step() async {
      final f = File(sharesPath);
      if (f.existsSync()) {
        final text = f.readAsStringSync();
        final cut = text.lastIndexOf('\n') + 1;
        if (cut > imported) {
          await c.importMinedShares(text.substring(0, cut));
          imported = cut;
        }
      }
      await c.round();
      observe();
    }

    Future<void> atTip(int height) => _until('the wallet at block $height', () async {
          await step();
          return c.phase == QrWalletPhase.atTip && ledger.height >= height;
        });
    Future<void> blocks(int n) async {
      final from = ledger.height;
      await atTip(from + n);
    }

    final claims = <QrBuiltClaim>[];
    void logClaim(String how, QrBuiltClaim built, {required int firedAt, required int builtAt, int? due}) {
      claims.add(built);
      stack.log({
        't': 'claim',
        'how': how,
        'firedAt': firedAt,
        'builtAt': builtAt,
        'due': due,
        'ps': [for (final s in built.claimed) s.position],
        'cm': qrHexOf(built.cm),
        'value': '${built.value}',
        'fee': '${built.fee}',
        'anchor': qrHexOf(built.anchor),
      });
    }

    Future<void> handed(List<Uint8List> cms) async {
      final a = await stack.ask('handed', {'cms': [for (final cm in cms) qrHexOf(cm)]});
      stack.log({'t': 'handed', 'cms': [for (final cm in cms) qrHexOf(cm)], 'tip': a['tip']});
    }

    bool holds(Uint8List cm) => ledger.notes.any((n) => qrSameBytes(n.cm, cm));
    Future<void> landed(List<Uint8List> cms, String what) => _until(what, () async {
          await step();
          return cms.every(holds);
        });

    // 1. The wallet at the node's tip; then its miner mines, and the wallet waits for something
    // to claim.
    await _until('the wallet at the node\'s tip', () async {
      await step();
      return c.phase == QrWalletPhase.atTip;
    }, within: const Duration(minutes: 30));
    check(ledger.claimableShares.isEmpty, 'nothing is Claimable before this wallet\'s miner mines');
    await stack.ask('start');
    await _until('the wallet at the node\'s tip with a share to claim', () async {
      await step();
      return c.phase == QrWalletPhase.atTip && ledger.claimableShares.isNotEmpty;
    }, within: const Duration(minutes: 30));

    // 2. A claim by hand at one confirmation: the miner is stopped, and the shares the tip block
    // credited are claimed at once with whatever else is claimable (a partial set). The claim
    // rule says such a set is not yet due by itself.
    QrBuiltClaim? hand;
    for (var tries = 0; tries < 12 && hand == null; tries++) {
      final tip = (await stack.ask('pause'))['tip'] as int;
      await atTip(tip);
      final fresh = ledger.claimableShares.where((s) => s.height == tip).toList();
      if (fresh.isEmpty) {
        await stack.ask('resume');
        await blocks(2);
        continue;
      }
      final all = ledger.claimableShares;
      check(all.length < qrClaimSlots, 'the hand claim is of a partial set (${all.length} shares)');
      check(ledger.claimDue() == null, 'a partial set of young shares is not due by the claim rule (it waits for 26, or 1,120 blocks)');
      final positions = [...fresh.map((s) => s.position), ...all.where((s) => s.height != tip).map((s) => s.position)].take(qrClaimSlots).toList();
      final built = await c.claim(fee: kQrSendLevy, book: network.book, prove: qrProve, positions: positions);
      logClaim('hand', built, firedAt: tip, builtAt: tip);
      await handed([built.cm]);
      hand = built;
    }
    if (hand == null) {
      check(false, 'no share was Claimable in the wallet when it had read the block that credited it (12 tries)');
      // The flow goes on with what the wallet does show, so the rest is still checked.
      final tip = (await stack.ask('pause'))['tip'] as int;
      await atTip(tip);
      await _until('a claimable share', () async {
        await step();
        return ledger.claimableShares.isNotEmpty;
      });
      final built = await c.claim(fee: kQrSendLevy, book: network.book, prove: qrProve);
      logClaim('hand', built, firedAt: tip, builtAt: ledger.height);
      await handed([built.cm]);
      hand = built;
    }
    await landed([hand.cm], 'the hand claim in a block');
    observe(force: true);

    // 3. The automatic claim, switched on: by the claim rule it claims a full set of 26 at once,
    // in the very block that makes the set full, and nothing smaller before that.
    QrBuiltClaim? auto;
    late final QrAutoClaim autoClaim;
    autoClaim = QrAutoClaim(
      controller: c,
      levy: kQrSendLevy,
      claim: () async {
        final at = ledger.height;
        final due = ledger.claimDue()?.length;
        var paused = false;
        try {
          final built = await c.claim(
            fee: kQrSendLevy,
            book: network.book,
            prove: (inputs) async {
              await stack.ask('pause');
              paused = true;
              return qrProve(inputs);
            },
          );
          logClaim('auto', built, firedAt: at, builtAt: at, due: due);
          await handed([built.cm]);
          auto ??= built;
          autoClaim.set(false);
        } catch (e) {
          stack.log({'t': 'fail', 'msg': 'the automatic claim failed: $e'});
          if (paused) await stack.ask('resume');
          rethrow;
        }
      },
    );
    autoClaim.set(true);
    await _until('the automatic claim', () async {
      await step();
      return auto != null;
    }, within: const Duration(minutes: 30));
    autoClaim.dispose();
    check(auto!.claimed.length == qrClaimSlots, 'the automatic claim took a full set of $qrClaimSlots shares (it took ${auto!.claimed.length})');
    await landed([auto!.cm], 'the automatic claim in a block');

    // 4. The automatic claim's note: Pending, then Anchoring, then Spendable (the test that
    // started this one checks the heights of each against the rule).
    final note = ledger.notes.firstWhere((n) => qrSameBytes(n.cm, auto!.cm));
    bool spendable(int position, BigInt value) => ledger.spendableLess(const {}) - ledger.spendableLess({position}) == value;
    await _until('the claimed note in Spendable', () async {
      await step();
      return spendable(note.position, note.value);
    });
    check(note.value == auto!.value, 'the note holds what the claim said it mints');

    // 5. A send from Spendable: it lands, the coins it spent are spent, its change comes back.
    final amount = note.value ~/ BigInt.from(3);
    var sendPaused = false;
    final QrBuiltSpend sent;
    final sentAt = ledger.height;
    try {
      sent = await c.send(
        to: payTo,
        amount: amount,
        fee: kQrSendLevy,
        book: network.book,
        prove: (inputs) async {
          await stack.ask('pause');
          sendPaused = true;
          return qrProve(inputs);
        },
      );
    } catch (e) {
      if (sendPaused) await stack.ask('resume');
      rethrow;
    }
    stack.log({
      't': 'send',
      'builtAt': sentAt,
      'spent': [for (final n in sent.spent) n.position],
      'cms': [for (final cm in sent.cms) qrHexOf(cm)],
      'amount': '${sent.amount}',
      'change': '${sent.change}',
      'fee': '${sent.fee}',
    });
    await handed(sent.cms);
    await _until('the send in a block', () async {
      await step();
      final gone = {for (final n in ledger.notes) if (n.spentAt != null) n.position};
      return sent.spent.every((n) => gone.contains(n.position)) && (sent.change == BigInt.zero || sent.cms.any(holds));
    });
    observe(force: true);

    // 6. The end: the stack lets every share of this wallet be credited (another miner's blocks),
    // the wallet claims all that is left by hand, and waits for every note to be Spendable.
    final fin = await stack.ask('final');
    await atTip(fin['tip'] as int);
    final last = <QrBuiltClaim>[];
    while ((c.claimableLeft ?? BigInt.zero) > BigInt.zero) {
      final built = await c.claim(fee: kQrSendLevy, book: network.book, prove: qrProve);
      logClaim('final', built, firedAt: ledger.height, builtAt: ledger.height);
      last.add(built);
    }
    if (last.isEmpty) {
      await stack.ask('resume');
    } else {
      await handed([for (final b in last) b.cm]);
      await landed([for (final b in last) b.cm], 'the last claims in a block');
    }
    await _until('every note in Spendable', () async {
      await step();
      return c.pending == BigInt.zero && c.anchoring == BigInt.zero && (c.claimable ?? BigInt.one) == BigInt.zero;
    });
    observe(force: true);
    final claimed = claims.fold(BigInt.zero, (s, b) => s + b.value);
    final fees = claims.fold(BigInt.zero, (s, b) => s + b.fee);
    check(c.claimable == BigInt.zero && c.claimableLeft == BigInt.zero, 'nothing is left Claimable (${c.claimable})');
    check(c.spendable == claimed - sent.amount - sent.fee, 'Spendable (${c.spendable}) is every claimed unit ($claimed) less the send (${sent.amount} and its levy ${sent.fee})');
    stack.log({'t': 'final', 'claimed': '$claimed', 'fees': '$fees', 'sent': '${sent.amount}', 'sendFee': '${sent.fee}', 'spendable': '${c.spendable}', 'failures': failures});
    c.dispose();
    expect(failures, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 120)));
}
