import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_vault_reward.dart' hide kPiSheNanos;

import 'support/flux_root.dart';
import 'support/scanned_book.dart';
import 'support/spend_chain.dart';

/// Nine separate one-π locks are nine votes. The sequence on a ballot is a
/// revision of that lock, capped at eight, not the lock's place in the list.
void main() {
  test('nine one-pi locks cast nine votes', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'fs1_prover_unavailable');
    const leaves = 9;
    final id = createIdentity();
    final dest = id.address;
    final seed = hexToBytes(id.seedHex);
    final voteL = estimateSendLevyUnits(inputs: 1, outputs: 1);
    expect(voteL, greaterThan(0));

    final reserve = ShearReserve()..currentEpoch = 1;
    reserve.portal(dest).staked = leaves * kPiSheNanos;
    const open = 100;
    final close = voteCloseHeightOf(open);
    expect(close, open + kReserveEpochDays * kVaultDayBlocks);

    final posts = <Map<String, dynamic>>[];
    final fees = <Map<String, dynamic>>[];
    final feeHexes = <String>[];
    for (var i = 0; i < leaves; i++) {
      final fee = attachAdmitPub(
        sealCoinbaseNote(voteL, dest20: Uint8List(20)..[0] = i + 1, kind: 'pot'),
        spendSeed: seed,
      );
      fee['nanos'] = voteL;
      fee['verified'] = true;
      fee['height'] = 30;
      fees.add(fee);
      feeHexes.add(_hex(fee['commit'] as Uint8List));
    }
    expect(feeHexes.toSet(), hasLength(leaves));

    final pool = _WeightPool(posts, {
      'pubs': [for (final fee in fees) fee['admitPub']],
      'commits': [for (final fee in fees) fee['commit']],
      'height': 200,
      'anchors': [
        {'height': 192, 'n': leaves},
      ],
      'spendTags': <Object>[],
    });
    addTearDown(pool.close);
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    final home = ledger.homeDest(dest, paymentCode: id.paymentCode);
    for (final fee in fees) {
      fee['address'] = home;
      fee['dest'] = home;
      ledger.rememberNote(fee);
    }
    ledger.rememberNodeChain(bodies: [
      {
        'height': open,
        'txs': [
          {
            'coinbase': true,
            'epochCensusCommit': [
              {'epoch': 1, 'leafCount': leaves, 'openHeight': open},
            ],
          },
        ],
      },
    ]);
    for (var i = 0; i < leaves; i++) {
      ledger.rememberNote({
        'kind': 'lock',
        'scalar': scalarBytes(randomScalar()),
        'blind': scalarBytes(randomScalar()),
        'note': Uint8List(64)..[0] = i + 1,
        'amount': kPiSheNanos,
        'epochs': [1],
        'unlock': 0,
      });
    }
    const height = 200;
    ledger.noteLiveHeight(height);
    ledger.settleTo(height);
    ledger.scanToTip();

    final dir = Directory.systemTemp.createTempSync('shear-leaf-weight-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    // The ninth lock is first in the plan, which a real draw can do. Its
    // first ballot must still be inside the revision cap.
    final txs = <Map<String, Object?>>[
      {'leaf': leaves - 1, 'height': height, 'feeInput': feeHexes[leaves - 1]},
      for (var i = 0; i < leaves - 1; i++)
        {'leaf': i, 'height': height + 40 * (i + 1), 'feeInput': feeHexes[i]},
    ];
    expect(txs, hasLength(leaves));
    File('${dir.path}${Platform.pathSeparator}vote-plan.json').writeAsStringSync(jsonEncode({
      'epoch': 1,
      'openHeight': open,
      'closeHeight': close,
      'txs': txs,
    }));
    final held = reserveLockLeaves(ledger.pickableNotes);
    expect(held, hasLength(leaves), reason: 'the nine one-pi locks are the votes');

    final result = await castPlannedLeafVotes(
      ledger: ledger,
      reserve: reserve,
      planDir: dir.path,
      restFrame: dest,
      dest: dest,
      choice: kVoteIncrease,
      spendSeed: seed,
      local: true,
      dryRun: true,
    );
    expect(result.remark, isEmpty, reason: result.remark);
    final ids = (result.dryRunTx ?? '').split(',').where((s) => s.isNotEmpty).toList();
    expect(ids, hasLength(leaves), reason: result.remark);
    expect(posts, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 30)));
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

class _WeightPool extends ShearPoolClient with ServesGenesisHeader {
  _WeightPool(this.posts, this.flux)
      : super(
          baseUrl: 'http://127.0.0.1:9',
          http: HttpClient()..connectionTimeout = const Duration(milliseconds: 50),
        );

  final List<Map<String, dynamic>> posts;
  final Map<String, dynamic> flux;

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => fluxWithRoots(flux);

  @override
  Future<Map<String, dynamic>> postRaw(Map<String, dynamic> body) async {
    posts.add(body);
    return {'ok': true, 'id': 'leaf-vote-weight'};
  }
}
