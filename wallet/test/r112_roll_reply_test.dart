import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';

import 'support/sealed_book.dart';

/// R112 follow-on: a roll that did not reach the chain is not a roll. The
/// vault row stays as it was.
///
/// R1 (combined-1120 round 8, owner GO 22 Nov "Hide roll now"): no v12 node
/// takes a roll this wallet builds, so no roll is sent at all: a roll send
/// refuses with [kReserveRollNotAvailable] before any post, whatever the node
/// would answer, and the vault row stays.

({ShearLedger ledger, SealedNotePool pool, ShearReserve reserve, String dest, int now}) _setup() {
  final id = createIdentity();
  final pool = SealedNotePool();
  addTearDown(pool.close);
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  final dest = vaultDest(id.address, viewKey: id.viewKey)!;
  final now = DateTime.now().millisecondsSinceEpoch;
  final reserve = ShearReserve()
    ..currentEpoch = 1
    ..epochStartMs = now - 2 * kReserveEpochMs;
  reserve.portal(dest)
    ..staked = kPiSheNanos
    ..joined = true;
  return (ledger: ledger, pool: pool, reserve: reserve, dest: dest, now: now);
}

/// A roll as the removed roll path sent it: kind roll from the vault portal
/// to itself, to the node.
Future<Object?> _roll(({ShearLedger ledger, SealedNotePool pool, ShearReserve reserve, String dest, int now}) w) async {
  try {
    return await w.ledger.send(
      from: w.dest,
      to: w.dest,
      nanos: BigInt.zero,
      kind: 'roll',
      programId: kReserveProgram,
      allowPublicHttp: true,
      publicConsent: true,
    );
  } catch (e) {
    return e;
  }
}

void main() {
  test('R1: a roll the node would refuse is never sent; it is shown as not available and leaves the vault row', () async {
    final w = _setup();
    final before = w.reserve.publicJson(w.now).toString();
    final staked = w.reserve.portal(w.dest).staked;
    w.pool.postRawAnswer = (body, nth) => {'ok': false, 'reason': 'roll refused for ${w.dest} at /var/lib/r112pathmarker/db'};
    final got = await _roll(w);
    expect(w.pool.posts, isEmpty, reason: 'no roll reaches the node');
    expect(got, isA<StateError>(), reason: 'a roll is refused on the device: $got');
    final shown = shownFailure((got as StateError).message);
    expect(shown, kReserveRollNotAvailable);
    expect(shown.contains(w.dest), isFalse, reason: shown);
    expect(w.reserve.portal(w.dest).staked, staked, reason: 'the row is not settled');
    expect(w.reserve.currentEpoch, 1, reason: 'the epoch is not rolled');
    expect(w.reserve.publicJson(w.now).toString(), before);
  });

  test('R1: a roll the node would refuse with a named reason is never sent; the line names roll as not available', () async {
    final w = _setup();
    w.pool.postRawAnswer = (body, nth) => {'ok': false, 'reason': 'stake_reward'};
    final got = await _roll(w);
    expect(w.pool.posts, isEmpty, reason: 'no roll reaches the node');
    expect(got, isA<StateError>());
    expect((got as StateError).message, kReserveRollNotAvailable);
    expect(w.reserve.currentEpoch, 1);
  });

  test('R1: a roll the node would accept is never sent and settles nothing', () async {
    final w = _setup();
    final got = await _roll(w);
    expect(w.pool.posts, isEmpty, reason: 'no roll reaches the node');
    expect(got, isA<StateError>().having((e) => e.message, 'message', kReserveRollNotAvailable), reason: '$got');
    expect(w.reserve.currentEpoch, 1, reason: 'the epoch is not rolled');
  });

  // R1: the reserve seal is public (tools and tests call it directly); it
  // refuses a roll itself, before it seals or signs anything.
  test('R1: the reserve seal refuses kind roll before it seals or signs', () {
    final w = _setup();
    expect(
      () => sealSignReserveWire(<String, dynamic>{
        'kind': 'roll',
        'to': w.dest,
        'from': w.dest,
        'nanos': 0,
        'vouts': const <Map<String, dynamic>>[],
        'vin': const <Map<String, dynamic>>[],
      }),
      throwsA(isA<StateError>().having((e) => e.message, 'message', kReserveRollNotAvailable)),
    );
  });
}
