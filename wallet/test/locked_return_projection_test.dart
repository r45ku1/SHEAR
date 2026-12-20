// r46f ME46f-2 / VS46f-3 (owner rule C-519): the Reserve pane's "Projected for
// this epoch" and `shear rewards` "projected" are what the chain pays this
// wallet's pi leaves for the epoch, in integer units, or no figure.
//
// The chain pays one stake claim per period per pi leaf, each floored on its
// own, and the period a lock is mined in pro rata inside the withdraw
// (specs/law.md, Reserve; crypto/vault_accrual.js). The wallet showed the
// single whole-epoch floor, floor(pi * bps / 10000) = 8_827_875_356 at 281
// bps, a figure the chain never pays: 16 claims are 8_827_875_344, and a lock
// mined at height 250 is paid 496_567_988 + 14 claims = 8_220_958_914.
//
// Red at the code before the fix, by assertion: `rewards` took no ledger and
// returned the whole-epoch floor for any staked portal (the probe below calls
// it the old way when the new named argument does not exist), so the three
// figure cases read 8_827_875_356 and the "no figure" cases read a figure.
//
// Every expected figure is worked out here from the constants read as text
// from crypto/vault_accrual.js and crypto/pot_sched.js, and checked against
// the vector in specs/law.md. Integer units only. Short lane; no mining.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart' show reserveRewardsBody;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';

const int _pi = 314159265358;
const int _bps = 281;
const int _t0 = 1700000000000;

String _read(String rel) {
  for (final p in ['../$rel', rel]) {
    final f = File(p);
    if (f.existsSync()) return f.readAsStringSync();
  }
  throw StateError('$rel not found');
}

int _jsInt(String src, String name) {
  final m = RegExp('export const $name = ([0-9_]+);').firstMatch(src);
  expect(m, isNotNull, reason: 'no integer $name in the JS');
  return int.parse(m!.group(1)!.replaceAll('_', ''));
}

/// The testnet book's block counts, from the JS text.
({int epochBlocks, int periodBlocks, int day, int periods}) _book() {
  final accrual = _read('crypto/vault_accrual.js');
  final sched = _read('crypto/pot_sched.js');
  final dayBlocks = RegExp(r'export const VAULT_DAY_BLOCKS = VAULT_DAY_MS / VAULT_BLOCK_MS;').hasMatch(accrual)
      ? _jsInt(accrual, 'VAULT_DAY_MS') ~/ _jsInt(accrual, 'VAULT_BLOCK_MS')
      : -1;
  expect(dayBlocks, 960, reason: 'VAULT_DAY_BLOCKS');
  final periods = _jsInt(accrual, 'VAULT_PERIODS_PER_EPOCH');
  final epochBlocks = _jsInt(sched, 'EPOCH_DAYS_TESTNET') * dayBlocks;
  expect(epochBlocks % periods, 0);
  return (
    epochBlocks: epochBlocks,
    periodBlocks: epochBlocks ~/ periods,
    day: _jsInt(accrual, 'VAULT_TESTNET_DAY_BLOCKS'),
    periods: periods,
  );
}

/// vault_accrual.js vaultAccrualNanos: one floor over the whole product.
int _floor(int held, int epochBlocks) =>
    (BigInt.from(_pi) * BigInt.from(_bps) * BigInt.from(held) ~/ (BigInt.from(epochBlocks) * BigInt.from(10000))).toInt();

/// vault_accrual.js arrivalStubNanos for a lock mined at [h].
int _arrival(int h) {
  final b = _book();
  final start = (h ~/ b.periodBlocks) * b.periodBlocks;
  final end = start + b.periodBlocks;
  if (h == start) return 0;
  final from = h % b.day == 0 ? h : h + (b.day - h % b.day);
  if (from >= end) return 0;
  return _floor(end - from, b.epochBlocks);
}

Uint8List _bytes(int len, int salt) => Uint8List.fromList(List<int>.generate(len, (i) => (i * 7 + salt) & 0xff));

/// One pi lock row as the wallet keeps it. [height] null: posted, not mined.
Map<String, dynamic> _lockRow({required int salt, required int? height, required int unlock, int lockEpoch = 0}) => <String, dynamic>{
      'kind': 'lock',
      'note': _bytes(64, salt),
      'scalar': _bytes(32, salt + 1),
      'blind': _bytes(32, salt + 2),
      'commit': _bytes(32, salt + 3),
      if (height != null) 'height': height,
      'unlock': unlock,
      'amount': _pi,
      'epochs': <int>[lockEpoch],
      'lockIndex': salt,
    };

({ShearLedger ledger, ShearReserve reserve, String dest}) _wallet({
  required int epoch,
  required List<Map<String, dynamic>> locks,
  String magic = kBookMagic,
}) {
  final id = createIdentity();
  final ledger = ShearLedger()
    ..bindIdentity(id)
    ..bookMagic = magic;
  for (final row in locks) {
    ledger.rememberNote(row);
  }
  final dest = id.address;
  final reserve = ShearReserve();
  reserve.applyRemotePortal(dest, {
    'dest': dest,
    'staked': _pi * locks.length,
    'joined': true,
    'currentEpoch': epoch,
    'epochStartMs': _t0,
    'epochBps': _bps,
  });
  expect(reserve.epochKnown, isTrue, reason: 'the read names the epoch');
  expect(reserve.epochBps, _bps);
  expect(reserve.currentEpoch, epoch);
  expect(reserve.portal(dest).staked, _pi * locks.length);
  return (ledger: ledger, reserve: reserve, dest: dest);
}

/// The projected figure through the wallet's own entry, [ShearReserve.rewards].
/// The code before the fix has no `ledger:` argument: it is then called the
/// way it was, so this file compiles and fails there by assertion.
int? _projected(ShearReserve reserve, String dest, ShearLedger ledger) {
  final dynamic r = reserve;
  dynamic got;
  try {
    got = r.rewards(dest, _t0 + 1000, ledger: ledger);
  } on NoSuchMethodError {
    got = r.rewards(dest, _t0 + 1000);
  }
  return got.projected as int?;
}

/// "Locked return this epoch" through [ShearReserve.rewards], with the clock
/// at [atMs]. Same fallback as [_projected]: fails by assertion before the fix.
int? _accrued(ShearReserve reserve, String dest, ShearLedger ledger, int atMs) {
  final dynamic r = reserve;
  dynamic got;
  try {
    got = r.rewards(dest, atMs, ledger: ledger);
  } on NoSuchMethodError {
    got = r.rewards(dest, atMs);
  }
  return got.accrued as int?;
}

void main() {
  // The figure beside "Locked return this epoch" was a share of the
  // whole-epoch floor by elapsed clock time (accruedNanos), or a node's
  // figure: it grew inside a period and reached 8_827_875_356, which the
  // chain never pays. It is now the stake claims of the periods the sealed
  // tip has completed, plus the arrival part once its period is complete.
  // Red before the fix, by assertion.
  test('locked return this epoch is the completed periods\' stake claims and does not grow inside a period', () {
    final b = _book();
    final claim = _floor(b.periodBlocks, b.epochBlocks);
    final w = _wallet(epoch: 1, locks: [
      _lockRow(salt: 1, height: b.epochBlocks, unlock: 2 * b.periods, lockEpoch: 1),
    ]);
    // Two periods of epoch 1 are complete; the tip is 100 blocks into the third.
    w.ledger.restoreSealedTip(b.epochBlocks + 2 * b.periodBlocks + 100);
    const hour = 3600 * 1000;
    expect(_accrued(w.reserve, w.dest, w.ledger, _t0 + hour), 2 * claim);
    expect(_accrued(w.reserve, w.dest, w.ledger, _t0 + 9 * hour), 2 * claim, reason: 'the clock does not move it');
    expect(2 * claim, 2 * 551742209);
    // The last block of the third period is sealed: one claim more.
    w.ledger.restoreSealedTip(b.epochBlocks + 3 * b.periodBlocks);
    expect(_accrued(w.reserve, w.dest, w.ledger, _t0 + 9 * hour), 3 * claim);
    // The whole epoch: its 16 claims, never the whole-epoch floor.
    w.ledger.restoreSealedTip(2 * b.epochBlocks + 5);
    expect(_accrued(w.reserve, w.dest, w.ledger, _t0 + 9 * hour), 8827875344);
  });

  test('the arrival part counts once the period the lock was mined in is complete', () {
    final b = _book();
    final w = _wallet(epoch: 0, locks: [
      _lockRow(salt: 1, height: 250, unlock: b.periods),
    ]);
    w.ledger.restoreSealedTip(2 * b.periodBlocks - 1);
    expect(_accrued(w.reserve, w.dest, w.ledger, _t0 + 1000), 0, reason: 'inside the arrival period');
    w.ledger.restoreSealedTip(2 * b.periodBlocks + 7);
    expect(_accrued(w.reserve, w.dest, w.ledger, _t0 + 1000), 496567988);
    w.ledger.restoreSealedTip(3 * b.periodBlocks);
    expect(_accrued(w.reserve, w.dest, w.ledger, _t0 + 1000), 496567988 + 551742209);
  });

  test('locked return this epoch has no figure while the tip or a leaf height is not read', () {
    final b = _book();
    const later = 40 * 3600 * 1000;
    final noTip = _wallet(epoch: 0, locks: [_lockRow(salt: 1, height: 250, unlock: b.periods)]);
    expect(_accrued(noTip.reserve, noTip.dest, noTip.ledger, _t0 + later), isNull);
    final unmined = _wallet(epoch: 0, locks: [_lockRow(salt: 1, height: null, unlock: b.periods)]);
    unmined.ledger.restoreSealedTip(3 * b.periodBlocks);
    expect(_accrued(unmined.reserve, unmined.dest, unmined.ledger, _t0 + later), isNull);
    final src = File('lib/shear_reserve.dart').readAsStringSync();
    expect(src, isNot(contains('accruedNanos')), reason: 'no time share of a whole-epoch floor');
    expect(src, isNot(contains('accrued: p.remoteAccrued')), reason: 'no node figure');
  });

  test('the vector of specs/law.md is the one the JS constants give', () {
    final b = _book();
    expect(b.epochBlocks, 3840);
    expect(b.periodBlocks, 240);
    expect(b.day, 24);
    final claim = _floor(b.periodBlocks, b.epochBlocks);
    expect(claim, 551742209);
    expect(claim * b.periods, 8827875344);
    expect(_floor(b.epochBlocks, b.epochBlocks), 8827875356, reason: 'the whole-epoch floor the chain does not pay');
    expect(_arrival(250), 496567988, reason: 'height 264 to 480, 216 blocks');
    final law = _read('specs/law.md');
    for (final figure in const ['551_742_209', '8_827_875_344', '8_827_875_356', '496_567_988']) {
      expect(law, contains(figure), reason: 'specs/law.md states $figure');
    }
  });

  test('one pi leaf held a whole epoch is projected its 16 stake claims, not the whole-epoch floor', () {
    final b = _book();
    // Mined on the first block of epoch 1 (a period boundary: no arrival
    // part, and the leaf is in that period's frozen root), unlocking at the
    // end of epoch 1.
    final w = _wallet(epoch: 1, locks: [
      _lockRow(salt: 1, height: b.epochBlocks, unlock: 2 * b.periods, lockEpoch: 1),
    ]);
    final claim = _floor(b.periodBlocks, b.epochBlocks);
    expect(_projected(w.reserve, w.dest, w.ledger), 16 * claim);
    expect(_projected(w.reserve, w.dest, w.ledger), 8827875344);
  });

  test('a lock mined at height 250 is projected its arrival part and 14 stake claims', () {
    final b = _book();
    final w = _wallet(epoch: 0, locks: [
      _lockRow(salt: 1, height: 250, unlock: b.periods),
    ]);
    final claim = _floor(b.periodBlocks, b.epochBlocks);
    expect(_projected(w.reserve, w.dest, w.ledger), _arrival(250) + 14 * claim);
    expect(_projected(w.reserve, w.dest, w.ledger), 496567988 + 14 * 551742209);
  });

  test('two leaves are summed leaf by leaf, each claim floored on its own', () {
    final b = _book();
    // The last block of period 11, the last block before the cutoff (the
    // last quarter, from period 12): the day boundary after it is the period
    // end, so no arrival part, and four claims (periods 12 to 15).
    final edge = 12 * b.periodBlocks - 1;
    expect(edge, b.epochBlocks - b.epochBlocks ~/ 4 - 1);
    final w = _wallet(epoch: 0, locks: [
      _lockRow(salt: 1, height: 250, unlock: b.periods),
      _lockRow(salt: 9, height: edge, unlock: b.periods),
    ]);
    final claim = _floor(b.periodBlocks, b.epochBlocks);
    expect(_arrival(edge), 0);
    expect(_projected(w.reserve, w.dest, w.ledger), _arrival(250) + 14 * claim + 4 * claim);
    // C-820 item 2: a lock mined in the cutoff (the last block of period 14)
    // belongs to the next epoch; it adds nothing to this epoch's figure.
    final late = _wallet(epoch: 0, locks: [
      _lockRow(salt: 1, height: 250, unlock: b.periods),
      _lockRow(salt: 9, height: 15 * b.periodBlocks - 1, unlock: 2 * b.periods),
    ]);
    expect(_projected(late.reserve, late.dest, late.ledger), _arrival(250) + 14 * claim);
  });

  test('a leaf whose lock is not mined yet has no projected figure', () {
    final b = _book();
    final w = _wallet(epoch: 0, locks: [
      _lockRow(salt: 1, height: null, unlock: b.periods),
    ]);
    expect(_projected(w.reserve, w.dest, w.ledger), isNull, reason: 'no mined height: what the chain pays is not known');
  });

  test('a stake the wallet holds no mined leaf for has no projected figure', () {
    final w = _wallet(epoch: 0, locks: const []);
    w.reserve.applyRemotePortal(w.dest, {'dest': w.dest, 'staked': _pi, 'joined': true});
    expect(w.reserve.portal(w.dest).staked, _pi);
    expect(_projected(w.reserve, w.dest, w.ledger), isNull);
  });

  test('`shear rewards` names the same figure, or none', () {
    final b = _book();
    final w = _wallet(epoch: 0, locks: [
      _lockRow(salt: 1, height: 250, unlock: b.periods),
    ]);
    final dynamic body = reserveRewardsBody;
    Map<String, dynamic> read() {
      try {
        return Function.apply(body as Function, [w.reserve, w.dest, _t0 + 1000], {#claimDue: null, #ledger: w.ledger})
            as Map<String, dynamic>;
      } on NoSuchMethodError {
        return Function.apply(body as Function, [w.reserve, w.dest, _t0 + 1000], {#claimDue: null}) as Map<String, dynamic>;
      }
    }

    expect(read()['projected'], formatSheFromNanos(496567988 + 14 * 551742209));
    final none = reserveRewardsBody(w.reserve, w.dest, _t0 + 1000, claimDue: null);
    expect(none['projected'], isNull, reason: 'no ledger named: no figure');
  });

  test('no user text or identifier of the projection says interest', () {
    final src = File('lib/shear_reserve.dart').readAsStringSync();
    expect(src, isNot(contains('reserveInterestNanos')));
    expect(src, isNot(contains('Full-epoch interest')));
    final gui = File('lib/main.dart').readAsStringSync();
    expect(gui, isNot(contains('reserveInterestNanos')));
  });
}
