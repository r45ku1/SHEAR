// Y1 (round-12 VS P1-1): a height a read page gave from a block above the
// checked tip goes the moment the checked header there names another block,
// whoever reads the book next. The claim plan is a pure read (the Reserve
// view asks it on every build), so the settle belongs where the disproof
// arrives: the header install. Short lane: 24 prebuilt regtest headers
// (test/fixtures/regtest_headers_24.json), no mining.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_eip712.dart' show hexToBytes;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_read_open.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_vault_reward.dart';

const _pi = 314159265358;

String _hx(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Uint8List _hexBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void main() {
  test('Y1: a checked header that disproves a page height takes it from the claim plan with no settle call', () async {
    final fixture = jsonDecode(File('test/fixtures/regtest_headers_24.json').readAsStringSync()) as Map<String, dynamic>;
    expect(fixture['book'], kRegtestBookMagic);
    final rows = [
      for (final r in fixture['headers'] as List)
        (height: (r as Map)['height'] as int, header: _hexBytes(r['header'] as String)),
    ];
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final pool = ShearPoolClient(baseUrl: 'http://127.0.0.1:9')..useOwnNode('http://127.0.0.1:9');
    final ledger = ShearLedger(pool: pool)
      ..bookMagic = kRegtestBookMagic
      ..bindIdentity(id)
      ..spendSeed = seed;
    Future<int> walk(int to) async {
      var tip = 0;
      for (var pass = 0; pass < 8; pass++) {
        tip = await ledger.catchUpVerifiedChain(
          to,
          fetch: (from, upto) async => [for (final r in rows) if (r.height >= from && r.height <= upto && r.height <= to) r],
        );
        if (tip >= to) break;
      }
      return tip;
    }

    expect(await walk(21), 21);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    // One mined lock whose first claim is period 1: periods 1 and 2 are its
    // claims. C-881: a regtest period is 4 blocks, and a lock in block 4 is
    // in period 1's frozen set.
    final owner = vaultLockOwnerBytes(seed, 0);
    final blind = vaultLockBlindBytes(seed, 0, _pi, kReserveEpochMs);
    final unlock = consensusUnlockPeriod(0);
    ledger.rememberNote(<String, dynamic>{
      'kind': 'lock',
      'note': vaultLockLeafBytes(_pi, owner, blind, unlock),
      'scalar': owner,
      'blind': blind,
      'commit': Uint8List.fromList(List<int>.generate(32, (i) => 150 - i)),
      'height': vaultPeriodBlocksFor(kRegtestBookMagic),
      'unlock': unlock,
      'amount': _pi,
      'epochs': <int>[0],
    });
    const nanos = 5000;
    Map<String, dynamic> claimNote() => attachAdmitPub(
          sealCoinbaseNote(nanos, dest20: hash20FromAddress(home)!, kind: 'pot'),
          spendSeed: seed,
          admitBase: admitPub(admitBaseScalar(seed)),
          v: BigInt.from(nanos),
        );
    // A read page names block 22 before header 22 is checked.
    void page(Map<String, dynamic> note, int period, String hash) {
      final commit = Uint8List.fromList(note['commit'] as List<int>);
      ledger.rememberNote(<String, dynamic>{
        ...note,
        'address': home,
        'dest': home,
        'kind': 'reward-claim',
        'nanos': nanos,
        'verified': true,
        'claimPeriod': period,
        'claimNullifier': _hx(vaultClaimNullifier(owner, period)),
        'claimBody': <String, dynamic>{'kind': 'reward-claim', 'earnEpoch': period},
      });
      ledger.ingestReadOpen(
        ReadBlockOpen(
          order: const [22],
          opened: [OpenedReadNote(height: 22, nanos: nanos, verified: true, commit: commit, dest: home)],
          unspendable: const [],
          catchingUp: false,
          deferredUntilSync: false,
          spendableNanos: nanos,
          ibd: false,
          liveTip: 22,
        ),
        blocks: [
          {
            'height': 22,
            'hash': hash,
            'txs': [
              {'kind': 'send', 'vout': [{...compactSealedVout(note)..remove('kind'), 'valueProof': note['valueProof'], 'height': 22}]},
            ],
          },
        ],
        dest: home,
      );
    }

    Map<String, dynamic> row(Map<String, dynamic> note) =>
        ledger.notes.firstWhere((n) => n['commit'] is List && _hx(n['commit'] as List<int>) == _hx(note['commit'] as List<int>));
    final stale = claimNote();
    final honest = claimNote();
    // Header 23 links to the real block 22: its prev hash is block 22's hash.
    final real22 = _hx(rows.firstWhere((r) => r.height == 23).header.sublist(4, 36));
    page(stale, 1, 'ee' * 32);
    page(honest, 2, real22);
    expect(row(stale)['height'], 22, reason: 'no checked header at 22 yet');
    expect(row(stale)['claimPeriod'], 1);
    expect(row(stale)['kind'], 'reward-claim', reason: 'the page vout names no kind: the row stays the claim note it was');
    expect(row(honest)['kind'], 'reward-claim');
    expect(row(honest)['height'], 22);
    // The checked chain reaches 22: its block 22 is not the one the stale page named.
    expect(await walk(24), 24);
    // No settlePageHeights call: the Reserve view and the GUI gate read the book as it is.
    expect(row(stale)['height'], isNull, reason: 'the checked block 22 is not the one the page named');
    expect(row(honest)['height'], 22, reason: 'the page that named the checked block keeps it');
    final lock = vaultClaimLocks(ledger).single;
    expect(lock.claimed, isNot(contains(1)), reason: 'a disproved height never marks period 1 claimed');
    expect(lock.claimed, contains(2));
    expect(lock.unmined.keys, contains(1), reason: 'period 1 is re-posted');
    // Sealed above the checked tip and inside period 1's claim window (two
    // regtest epochs of 64 blocks).
    final sealed = 8 * vaultPeriodBlocksFor(kRegtestBookMagic);
    ledger.noteLiveHeight(sealed);
    ledger.settleTo(sealed);
    final plan = vaultClaimPlan(ledger, seed: seed, dest: home);
    expect(plan?.period, 1, reason: 'the GUI gate and the claim card offer period 1 again');
    expect(plan!.repost, isNotNull);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
