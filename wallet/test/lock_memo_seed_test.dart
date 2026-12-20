// Round 11 (WH11-6): the lock portal memos are process-wide. Their keys must
// not be the raw spend seed, and a wallet that is forgotten (a watch-only
// bind, another identity) leaves nothing of its seed in them, nor in the
// note book's tag index.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart' show debugFs1LeafEvals, noteIsFs1Leaf;
import 'package:shear_wallet/shear_ctf.dart' show debugDestDerives;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart'
    show debugArchiveHydrateFirst, debugArchiveHydrateFirstFrom, debugArchiveHydrateFirstUnits;
import 'package:shear_wallet/shear_view_key.dart';

import 'support/sealed_book.dart';

void main() {
  test('the lock portal memos never hold the spend seed as a key, and a forgotten wallet empties them', () {
    final id = createIdentity();
    final Uint8List seed = seedOf(id);
    final raw = String.fromCharCodes(seed);
    // A known portal id makes the index walk derive ids from the seed.
    lockChangeIndexEnd(spendSeed: seed, portalIds: {'ab' * 32});
    final keys = debugLockMemoKeys();
    expect(keys, isNotEmpty, reason: 'the walk derived and remembered portal ids');
    for (final k in keys) {
      expect(k.contains(raw), isFalse, reason: 'a memo key is the raw spend seed');
    }
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.bindViewOnly(importViewKey(exportViewKey(id, acknowledgeWarning: true)!));
    expect(debugLockMemoKeys(), isEmpty, reason: 'a watch-only bind forgot the wallet but kept what its seed derived');
  });

  // Round 12 (WH12-3): forgetting a wallet clears every process-wide or
  // book-level copy of what its seed derived: the lock portal memos, the
  // note book's tag index key (the seed object itself) and the spend tags.
  List<String> leftOf(ShearLedger ledger, Uint8List seedA) {
    final misses = <String>[];
    final prefix = sha256.convert(seedA).toString();
    final memo = debugLockMemoKeys().where((k) => k.startsWith(prefix)).length;
    if (memo != 0) misses.add('$memo lock memo rows of the first seed stayed');
    if (ledger.debugNoteBookTagKeyHeld) misses.add('the note book still holds the first seed as its tag key');
    if (ledger.debugSpendTagMemoSize != 0) misses.add('${ledger.debugSpendTagMemoSize} spend tags of the first seed stayed');
    return misses;
  }

  ({ShearLedger ledger, Uint8List seed}) boundA(ShearIdentity idA) {
    final seedA = seedOf(idA);
    lockChangeIndexEnd(spendSeed: seedA, portalIds: {'ab' * 32});
    final ledger = ShearLedger()..bindIdentity(idA);
    final dest = ledger.allocateReceiveDest(idA.address, paymentCode: idA.paymentCode);
    ledger.rememberNote(sealedNoteOn(dest, seedA, kUnitsPerShe, height: 1));
    ledger.debugIndexSpendTagsUnderSeed();
    final prefix = sha256.convert(seedA).toString();
    expect(debugLockMemoKeys().where((k) => k.startsWith(prefix)), isNotEmpty, reason: 'setup: the first seed derived lock memos');
    expect(ledger.debugNoteBookTagKeyHeld, isTrue, reason: 'setup: the book indexed tags under the first seed');
    expect(ledger.debugSpendTagMemoSize, greaterThan(0), reason: 'setup: the first seed derived a spend tag');
    return (ledger: ledger, seed: seedA);
  }

  test('a full-wallet switch forgets the first wallet\'s lock memos and seed', () {
    final idA = createIdentity();
    final a = boundA(idA);
    a.ledger.bindIdentity(createIdentity());
    final misses = leftOf(a.ledger, a.seed);
    expect(misses, isEmpty, reason: misses.join('; '));
  });

  // Round 46 (VS46-1, CA P2-2): the C-705 memos (each own dest's vault dest,
  // its indexed dests, the wallet's own full code) are keyed by the view
  // secret. Forgetting a wallet must drop them with the rest of what its keys
  // derived (WH12-3): back on the first wallet, each is derived afresh, as on
  // a ledger that never saw it.
  test('a wallet switch forgets the dests and the own code derived under the first view key', () {
    final idA = createIdentity();
    final ledger = ShearLedger();
    int derives() => debugDestDerives + debugOwnPaymentCodeDerives;
    void useA() {
      ledger.bindIdentity(idA);
      ledger.vaultDestOf(idA.address, ledger.viewSecret ?? idA.viewKey);
      ledger.destAt(idA.address, 3);
      ledger.miningDest(idA.address, paymentCode: idA.paymentCode);
    }

    var at = derives();
    useA();
    final first = derives() - at;
    expect(first, greaterThanOrEqualTo(3), reason: 'setup: the first wallet derived a vault dest, an indexed dest and its own code');
    ledger.bindIdentity(createIdentity());
    at = derives();
    useA();
    expect(derives() - at, first, reason: 'what the forgotten wallet derived stayed in the ledger');
  });

  test('a watch-only bind forgets the full wallet\'s seed in the note book', () {
    final idA = createIdentity();
    final a = boundA(idA);
    a.ledger.bindViewOnly(importViewKey(exportViewKey(idA, acknowledgeWarning: true)!));
    final misses = leftOf(a.ledger, a.seed);
    expect(misses, isEmpty, reason: misses.join('; '));
  });

  // r46b WH46b-1 (VS46-1 sibling): the mining pay memo holds the view key,
  // and the mining dest's shared point and eph seed. A watch-only session
  // binds no mining dest, so nothing overwrote it: the forgotten wallet's
  // keys stayed in the ledger. Back on the first wallet, its mining pay is
  // derived afresh, as on a ledger that never saw it.
  test('a watch-only session between two binds of one wallet derives the mining pay afresh', () {
    final idA = createIdentity();
    final ledger = ShearLedger()..bindIdentity(idA);
    ledger.bindViewOnly(importViewKey(exportViewKey(createIdentity(), acknowledgeWarning: true)!));
    ledger.prepareFullWalletUnlock();
    final before = debugMiningPayDerives;
    ledger.bindIdentity(idA);
    expect(debugMiningPayDerives - before, 1, reason: 'the mining pay memo of the forgotten wallet stayed in the ledger');
  });

  // r46c WH46c-2: the follow worker keeps what a bind derived (the view key
  // and the mining pay with it) in its own isolate for its next ledger of
  // the same wallet. A follow for a wallet with no seed (a watch-only
  // session) ends that: back on the first wallet, the worker binds afresh.
  // (follow_lag_test proves the same through the real service isolate.)
  test('a follow worker\'s kept bind does not outlive a watch-only follow in its isolate', () {
    final idA = createIdentity();
    final w = createIdentity();
    newFollowWorkerLedger(null).bindIdentity(idA);
    final kept = debugIdentityBindsDone;
    newFollowWorkerLedger(null).bindIdentity(idA);
    expect(debugIdentityBindsDone - kept, 0, reason: 'setup: a second worker ledger of the wallet used the kept bind');
    // No seedHex: the spec of a watch-only wallet's follow.
    newFollowWorkerLedger(null).installCreditFollow({'address': w.address, 'viewKey': w.viewKey, 'paymentCode': w.paymentCode});
    final before = debugIdentityBindsDone;
    newFollowWorkerLedger(null).bindIdentity(idA);
    expect(debugIdentityBindsDone - before, 1, reason: 'the worker isolate kept the first wallet\'s bind through a watch-only follow');
  });

  // r46d WH46d-2 / PA46d-1 / CA P3-1: the follow worker's isolate outlives
  // the wallet, and the kept bind was not all it held of one. Every worker
  // bind fills the isolate-wide lock portal memos (64 portal ids and lock
  // dest20s under a digest of the seed), a debug build kept the last worker
  // ledger (the spend seed, the view key, the note book), and the kept
  // header window is tagged with a MAC under the seed. A forget in that
  // isolate (a watch-only follow, or the UI ledger's forget) leaves none.

  /// The spec of a full wallet's follow that reads no chain.
  Map<String, dynamic> workerSpec(ShearIdentity id) => <String, dynamic>{
        'full': false,
        'chain': false,
        'spendableFirst': false,
        'restFrame': id.address,
        'paymentCode': id.paymentCode,
        'baseUrl': '',
        'ownNode': false,
        'bookMagic': ShearLedger().bookMagic,
        'publicConsent': false,
        'nodeSeeds': const <String>[],
        'address': id.address,
        'seedHex': id.seedHex,
        'viewKey': id.viewKey,
      };

  /// No seedHex: the spec of a watch-only wallet's follow, in a worker ledger.
  void watchOnlyFollow() {
    final w = createIdentity();
    newFollowWorkerLedger(null).installCreditFollow({'address': w.address, 'viewKey': w.viewKey, 'paymentCode': w.paymentCode});
  }

  test('r46d WH46d-2: a follow worker\'s lock portal memos do not outlive a watch-only follow in its isolate', () {
    final idA = createIdentity();
    final prefix = sha256.convert(seedOf(idA)).toString();
    newFollowWorkerLedger(null).bindIdentity(idA);
    expect(debugLockMemoKeys().where((k) => k.startsWith(prefix)), isNotEmpty,
        reason: 'setup: the worker\'s bind derived the wallet\'s lock portal names into the isolate\'s memos');
    watchOnlyFollow();
    final left = debugLockMemoKeys().where((k) => k.startsWith(prefix)).length;
    expect(left, 0, reason: '$left lock memo rows of the wallet before stayed in the worker\'s isolate through a watch-only follow');
    expect(debugFollowWorkerKept(), isNot(contains('lockMemos')));
  });

  test('r46d PA46d-1: the last worker ledger does not outlive the wallet a UI ledger forgot', () async {
    final idA = createIdentity();
    await creditFollowWorker(jsonEncode(workerSpec(idA)));
    expect(debugLastFollowWorkerLedger?.spendSeed, isNotNull, reason: 'setup: the worker\'s ledger bound the full wallet');
    // The wallet is forgotten as the import screen does it: a UI ledger
    // that held it binds a view key. No follow has run since.
    final ui = ShearLedger()..bindIdentity(idA);
    ui.bindViewOnly(importViewKey(exportViewKey(createIdentity(), acknowledgeWarning: true)!));
    expect(debugLastFollowWorkerLedger, isNull,
        reason: 'the isolate still holds the forgotten wallet\'s worker ledger (spend seed, view key, note book)');
    expect(debugFollowWorkerKept(), isEmpty, reason: 'what the UI ledger\'s forget left in its own isolate');
  });

  test('r46d PA46d-1: the same ledger goes at a watch-only follow, and that follow\'s own ledger holds no seed', () async {
    final idA = createIdentity();
    await creditFollowWorker(jsonEncode(workerSpec(idA)));
    final first = debugLastFollowWorkerLedger;
    expect(first?.spendSeed, isNotNull, reason: 'setup: the worker\'s ledger bound the full wallet');
    watchOnlyFollow();
    expect(identical(debugLastFollowWorkerLedger, first), isFalse,
        reason: 'the worker ledger of the wallet before stayed through a watch-only follow');
    // Through the worker itself: the ledger it leaves is the watch-only one.
    await creditFollowWorker(jsonEncode(workerSpec(idA)));
    final w = createIdentity();
    await creditFollowWorker(jsonEncode(<String, dynamic>{...workerSpec(w), 'seedHex': ''}));
    expect(debugLastFollowWorkerLedger?.followWorker, isTrue, reason: 'the running follow\'s own ledger is not the forgotten one');
    expect(debugLastFollowWorkerLedger?.spendSeed, isNull);
  });

  // Each thing the forget names, one assertion each (a forget that leaves
  // any one line out fails here by that name). The rows: a paired follow
  // (the UI ledger asked for the hand-off) leaves the rows both sides hold
  // in the worker's isolate. The window: a request the worker cannot pair
  // (it answers resync) has already handed it the UI ledger's window.
  test('r46d WH46d-2: a watch-only follow ends the kept bind, the kept rows, the kept window and the memos, each by name', () async {
    final dir = Directory.systemTemp.createTempSync('shear-wh46d2-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final idA = createIdentity();
    final spec = <String, dynamic>{...workerSpec(idA), 'sessionPath': '${dir.path}/session.json', 'wireOk': true};
    final out = await creditFollowWorker(jsonEncode(spec));
    expect(out['wire'], isNotNull, reason: 'setup: the follow was paired');
    var kept = debugFollowWorkerKept();
    for (final name in ['bind', 'rows', 'lockMemos', 'ledger']) {
      expect(kept, contains(name), reason: 'setup: after a paired follow of a full wallet the isolate holds its $name');
    }
    watchOnlyFollow();
    kept = debugFollowWorkerKept();
    expect(kept, isNot(contains('bind')), reason: 'the kept bind (view key, mining pay) stayed');
    expect(kept, isNot(contains('rows')), reason: 'the note rows kept for the forgotten wallet\'s UI ledger stayed');
    expect(kept, isNot(contains('lockMemos')), reason: 'the lock portal memos stayed');
    expect(kept, isNot(contains('ledger')), reason: 'the last worker ledger stayed');

    final walk = <String, dynamic>{
      'bookMagic': spec['bookMagic'],
      'pinHex': '',
      'storePath': '${dir.path}/verified-headers.json',
      'macTag': 'ab' * 32,
      'rows': [
        {'h': 1, 'hash': '11' * 32, 't': 1, 'hex': ''},
      ],
      'prunedWork': '0',
      'priorTimes': const <int>[],
    };
    final again = await creditFollowWorker(jsonEncode(<String, dynamic>{
      ...spec,
      'walk': walk,
      'wire': {'epoch': 'not-this-worker', 'round': 0},
    }));
    expect(again['resync'], isTrue, reason: 'setup: the worker holds no rows for that pairing');
    expect(debugFollowWorkerKept(), contains('walk'), reason: 'setup: the request handed the worker the UI ledger\'s window');
    watchOnlyFollow();
    expect(debugFollowWorkerKept(), isNot(contains('walk')),
        reason: 'the kept header window (a MAC under the seed, the wallet file\'s path) stayed');
    expect(debugFollowWorkerKept(), isEmpty);
  });

  // r46e CA P3-2: the last worker ledger (spend seed, view key, note book) is
  // kept for tests only. Every test runs in a debug build, so nothing above
  // fails if the assignment leaves its assert and a release build keeps the
  // ledger between follows. The source is read instead: every place lib/
  // gives the variable a ledger is the one statement of an assert closure.
  test('r46e CA P3-2: the last worker ledger is assigned only inside an assert (debug builds only)', () {
    final assigns = RegExp(r'debugLastFollowWorkerLedger\s*=(?!=)\s*([^;]*);');
    final inAssert = RegExp(r'assert\(\(\) \{\s*debugLastFollowWorkerLedger = ledger;\s*return true;\s*\}\(\)\);');
    var kept = 0;
    var guarded = 0;
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final src = f.readAsStringSync();
      kept += assigns.allMatches(src).where((m) => m.group(1)!.trim() != 'null').length;
      guarded += inAssert.allMatches(src).length;
    }
    expect(guarded, greaterThanOrEqualTo(1), reason: 'lib/ no longer keeps the last worker ledger inside an assert closure');
    expect(kept, guarded,
        reason: '$kept places in lib/ give debugLastFollowWorkerLedger a ledger, $guarded of them inside an assert: '
            'a release build would keep a wallet\'s worker ledger between follows');
  });

  // r46e PA46e-1 (sibling of PA46d-1 / WH12-3): two more isolate-wide memos
  // outlived the wallet, in the UI isolate and in the follow service. The
  // FS-1 leaf memo is keyed by the notes a wallet asked about (its own
  // admitPub and commit, and the outputs it paid); the payable-dest memo by
  // the payee texts it typed. Each case asks as the wallet does, forgets the
  // wallet through a real forget, and asks again: the predicate runs again,
  // as in an isolate that never saw the wallet. Before the fix the second
  // ask was a memo hit (0 evaluations).
  // (debugPayableDestEvals is a probe added with this fix: the red run of
  // these cases needs that counter on the old code.)

  /// A note of [id] (its admitPub and commit) and a dest text of its own.
  ({Uint8List pub, Uint8List commit, String dest}) noteOf(ShearIdentity id) {
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    final note = sealedNoteOn(dest, seedOf(id), kUnitsPerShe, height: 1);
    return (
      pub: Uint8List.fromList((note['admitPub'] as List).cast<int>()),
      commit: Uint8List.fromList((note['commit'] as List).cast<int>()),
      dest: dest,
    );
  }

  /// Leaf and payee evaluations one more ask of [n] costs: 0 while the memos hold it.
  ({int leaf, int dest}) askAgain(({Uint8List pub, Uint8List commit, String dest}) n) {
    final leaf = debugFs1LeafEvals;
    final dest = debugPayableDestEvals;
    noteIsFs1Leaf(n.pub, n.commit);
    isPayableDest(n.dest);
    return (leaf: debugFs1LeafEvals - leaf, dest: debugPayableDestEvals - dest);
  }

  test('r46e PA46e-1: a wallet a UI ledger forgot leaves no note in the FS-1 leaf memo and no payee in the dest memo', () {
    final idA = createIdentity();
    final n = noteOf(idA);
    final ui = ShearLedger()..bindIdentity(idA);
    askAgain(n);
    final held = askAgain(n);
    expect(held.leaf, 0, reason: 'setup: the leaf memo holds the wallet\'s note');
    expect(held.dest, 0, reason: 'setup: the dest memo holds the payee text');
    ui.bindViewOnly(importViewKey(exportViewKey(createIdentity(), acknowledgeWarning: true)!));
    final after = askAgain(n);
    expect(after.leaf, 1, reason: 'the forgotten wallet\'s note stayed in the isolate-wide FS-1 leaf memo');
    expect(after.dest, 1, reason: 'a payee text of the forgotten wallet stayed in the isolate-wide dest memo');
  });

  test('r46e PA46e-1: a full-wallet switch forgets them too', () {
    final idA = createIdentity();
    final n = noteOf(idA);
    final ui = ShearLedger()..bindIdentity(idA);
    askAgain(n);
    expect(askAgain(n), (leaf: 0, dest: 0), reason: 'setup: both memos hold the first wallet\'s rows');
    ui.bindIdentity(createIdentity());
    expect(askAgain(n), (leaf: 1, dest: 1), reason: 'the first wallet\'s note or payee stayed in a memo after the switch');
  });

  test('r46e PA46e-1: a watch-only follow in the worker\'s isolate ends the full wallet\'s leaf and dest memos, once', () {
    final idA = createIdentity();
    final n = noteOf(idA);
    // The full wallet's follow: a worker bind, then the asks its credit makes.
    newFollowWorkerLedger(null).bindIdentity(idA);
    askAgain(n);
    expect(askAgain(n), (leaf: 0, dest: 0), reason: 'setup: both memos hold the full wallet\'s rows');
    watchOnlyFollow();
    expect(askAgain(n), (leaf: 1, dest: 1),
        reason: 'the full wallet\'s note or payee stayed in the worker isolate\'s memos through a watch-only follow');
    // LAG-6: the watch-only wallet's own answers are not asked again at each
    // of its follows (a leaf evaluation is about 42 ms a note).
    watchOnlyFollow();
    expect(askAgain(n), (leaf: 0, dest: 0), reason: 'a second follow of the same watch-only wallet emptied the memos again');
  });

  test('r46e PA46e-1: the follow service forgets them when the UI ledger tells it to', () async {
    final idA = createIdentity();
    final n = noteOf(idA);
    // The service's own loop, in this isolate, so its memos can be read.
    final ready = ReceivePort();
    addTearDown(ready.close);
    final up = ready.first;
    unawaited(creditFollowServiceEntry(ready.sendPort));
    final service = await up as SendPort;
    newFollowWorkerLedger(null).bindIdentity(idA);
    askAgain(n);
    expect(askAgain(n), (leaf: 0, dest: 0), reason: 'setup: both memos hold the wallet\'s rows');
    expect(debugFollowWorkerKept(), contains('bind'), reason: 'setup: the service holds the wallet\'s kept bind');
    // The word _tellFollowServiceForget sends (shear_ledger.dart _kForgetWorkerWallet).
    service.send('forget-worker-wallet');
    await pumpEventQueue();
    expect(debugFollowWorkerKept(), isEmpty, reason: 'setup: the service did not run its forget');
    expect(askAgain(n), (leaf: 1, dest: 1), reason: 'the service\'s forget left the wallet\'s note or payee in its memos');
  });

  test('r46e PA46e-1: the figures the last send and history read left for tests go with the wallet', () {
    final idA = createIdentity();
    final ui = ShearLedger()..bindIdentity(idA);
    debugLastPayNanos = BigInt.from(7);
    debugLastFeeNanos = BigInt.from(1);
    debugLastChangeNanos = BigInt.from(2);
    debugSendSelectNanos = <String>['10'];
    debugLastContinuumSendError = StateError('a send error naming a dest');
    debugArchiveHydrateFirst = 'a-tx-id';
    debugArchiveHydrateFirstFrom = 'a-sender';
    debugArchiveHydrateFirstUnits = BigInt.from(3);
    ui.bindViewOnly(importViewKey(exportViewKey(createIdentity(), acknowledgeWarning: true)!));
    final left = <String>[
      if (debugLastPayNanos != null) 'pay',
      if (debugLastFeeNanos != null) 'fee',
      if (debugLastChangeNanos != null) 'change',
      if (debugSendSelectNanos.isNotEmpty) 'selection',
      if (debugLastContinuumSendError != null) 'send error',
      if (debugArchiveHydrateFirst.isNotEmpty) 'first history id',
      if (debugArchiveHydrateFirstFrom.isNotEmpty) 'first history sender',
      if (debugArchiveHydrateFirstUnits != null) 'first history amount',
    ];
    expect(left, isEmpty, reason: 'of the forgotten wallet\'s last send and history, the isolate still holds: ${left.join(', ')}');
  });
}
