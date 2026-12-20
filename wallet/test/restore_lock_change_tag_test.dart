import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_pack.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/scanned_book.dart';
import 'support/she.dart';

// R01b stage 6 red (regtest e2e): a lock's change note is owned by the
// one-time key lockChangeSeedOf(seed, lockIndex), and the FS-1 spend signs it
// with that key (proveFs1SpendWire uses the row's spendSeed). The spend tag
// the chain lists is therefore the change key's tag. A wallet restored from
// its seed finds the change note (scanSealedVouts stores changeSeed on it),
// but stamped its spend tag with the wallet seed, so a change note that was
// spent before the backup read as unspent and Spendable grew by its value.

const _changeNanos = 1665740734642;

void main() {
  _staleStampTest();
  _stampRebuildTest();

  // C-463 follow-up: the spent mark reads only what changed. A one-time
  // note first stamped under the wallet seed is stamped again under its own
  // key; when the set holds that key's tag, the note is marked spent, as a
  // walk of the whole book marked it.
  test('a note the stamp tags again under its own key is marked spent when the set holds that tag', () async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final seed = ledger.spendSeed!;
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final changeSeed = lockChangeSeedOf(seed, 0)!;
    final own = _changeNote(dest, changeSeed);
    own['spendTag'] = _tagHex(seed, own);
    ledger.rememberNote(own);
    _readAndScanned(ledger);
    ledger.debugMarkSpent();
    expect(_noteOf(ledger, own)['spent'], isNot(true));
    await ledger.debugFollowSpentTags([_tagHex(changeSeed, own)]);
    expect(_noteOf(ledger, own)['spendTag'], _tagHex(changeSeed, own), reason: 'tagged again under its own key');
    expect(_noteOf(ledger, own)['spent'], isTrue, reason: 'the set holds its tag: spent');
    expect(ledger.debugUnmarkedSpentNotes(), 0);
  });

  test('a lock change note is tagged under the key the spend signs with', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final seed = ledger.spendSeed!;
    final changeSeed = lockChangeSeedOf(seed, 0)!;
    final note = _changeNote('dest', changeSeed);
    expect(spendTagHexOf(seed, note), _tagHex(changeSeed, note));
    // A note with no seed of its own keeps the wallet seed.
    final plain = Map<String, dynamic>.from(note)
      ..remove('spendSeed')
      ..remove('changeSeed');
    expect(spendTagHexOf(seed, plain), _tagHex(seed, plain));
  });

  test('every one-time note role is tagged under its own key', () {
    // Sweep of the same class: scanSealedVouts stores a vote change or a
    // withdraw change as changeSeed (and spendSeed), a withdraw payout as
    // payoutSeed (and spendSeed). The spend signs with the first of
    // spendSeed, changeSeed, payoutSeed; the tag must use the same key.
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final seed = ledger.spendSeed!;
    final base = _changeNote('dest', lockChangeSeedOf(seed, 0)!)
      ..remove('spendSeed')
      ..remove('changeSeed');
    final vote = voteChangeSeedOf(seed, Uint8List.fromList(List<int>.filled(32, 3)))!;
    final payout = lockChangeSeedOf(seed, 5)!;
    for (final role in <String, Uint8List>{'changeSeed': vote, 'payoutSeed': payout}.entries) {
      final only = Map<String, dynamic>.from(base)..[role.key] = role.value;
      expect(spendTagHexOf(seed, only), _tagHex(role.value, only), reason: role.key);
    }
  });

  test('a restored lock change note spent on chain leaves Spendable', () async {
    final book = await _liveBook();
    addTearDown(() async => book.close());
    final changeSeed = lockChangeSeedOf(book.ledger.spendSeed!, 0)!;
    // The row as scanSealedVouts stores a restored lock change (role change).
    final note = _changeNote(book.dest, changeSeed);
    book.ledger.noteLiveHeight(40);
    book.ledger.settleTo(40);
    book.ledger.rememberNote(note);
    book.ledger.recheckRestFrameSpendableNanos(
      book.id.address,
      paymentCode: book.id.paymentCode,
    );
    expect(
      book.ledger.displayedSpendableNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.from(_changeNanos),
    );
    // The chain lists the tag the FS-1 spend of this note posted.
    book.hold.spendTags.add(_tagHex(changeSeed, note));
    await _remember(book);
    await book.ledger.followOffUiNanos(
      restFrame: book.id.address,
      paymentCode: book.id.paymentCode,
      full: false,
      chain: true,
      spendableFirst: true,
      sessionPath: book.session.store.path,
      sessionPassword: book.session.password,
    );
    expect(
      book.ledger.displayedSpendableNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.zero,
    );
  });
}

// A wallet that read the chain before the fix saved its one-time notes with
// the wallet-seed tag. The stamp is not re-derived once set, so that stale
// tag must not survive: such a note is stamped again under its own key.
void _staleStampTest() {
  test('a one-time note saved with a wallet-seed tag is stamped again', () async {
    final book = await _liveBook();
    addTearDown(() async => book.close());
    final seed = book.ledger.spendSeed!;
    final changeSeed = lockChangeSeedOf(seed, 0)!;
    final note = _changeNote(book.dest, changeSeed);
    note['spendTag'] = _tagHex(seed, note);
    book.ledger.noteLiveHeight(40);
    book.ledger.settleTo(40);
    book.ledger.rememberNote(note);
    book.hold.spendTags.add(_tagHex(changeSeed, note));
    await _remember(book);
    await book.ledger.followOffUiNanos(
      restFrame: book.id.address,
      paymentCode: book.id.paymentCode,
      full: false,
      chain: true,
      spendableFirst: true,
      sessionPath: book.session.store.path,
      sessionPassword: book.session.password,
    );
    expect(
      book.ledger.displayedSpendableNanos(
        book.id.address,
        paymentCode: book.id.paymentCode,
      ),
      BigInt.zero,
    );
  });
}

// Review round 1 (WH P2-2): the stamp wrote its tags back by list index after
// its isolate returned. A follow that rebuilt the book in that gap put the
// one-time note's tag, and its own-key mark, on another note.
void _stampRebuildTest() {
  test('a stamp that resolves after the book is rebuilt tags each note by its commit', () async {
    // LAG-6 stamps a batch of 32 or fewer on the caller; the race this case
    // pins is the isolate path a larger batch (a restore) still takes.
    debugSpendTagInlineBatch = 0;
    addTearDown(() => debugSpendTagInlineBatch = kSpendTagInlineBatch);
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final seed = ledger.spendSeed!;
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final changeSeed = lockChangeSeedOf(seed, 0)!;
    final own = _changeNote(dest, changeSeed);
    own['spendTag'] = _tagHex(seed, own);
    final plain = _plainNote(dest);
    ledger.rememberNote(own);
    ledger.rememberNote(plain);
    _readAndScanned(ledger);
    final rebuilt = ledger.exportNotesForSession().reversed.toList();
    // The quote stamps first; its isolate cannot answer before this turn ends.
    final quote = ledger.quoteSendLevyUnits(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      nanos: she('1'),
    );
    expect(_noteOf(ledger, own)['spendTag'], _tagHex(seed, own), reason: 'the stamp is still in its isolate');
    // A follow lands in the gap and rebuilds the book in another order.
    final adopted = ledger.adoptCreditFollow({'notes': rebuilt, 'restFrame': id.address});
    await adopted;
    await quote;
    final gotOwn = _noteOf(ledger, own);
    final gotPlain = _noteOf(ledger, plain);
    expect(gotOwn['spendTag'], _tagHex(changeSeed, own), reason: 'the one-time note under its own key');
    expect(gotOwn['spendTagOwnKey'], isTrue);
    expect(gotPlain['spendTag'], _tagHex(seed, plain), reason: 'the plain note under the wallet seed');
    expect(gotPlain['spendTagOwnKey'], isNot(true));
  });

  // Review round 2 (CA P3-3, WH-R2-P3-1): a follow that names only some
  // commits drops the others from the book. A stamp whose isolate answers
  // after that writes nothing for a dropped note, does not throw, and puts
  // no tag of it on a note still held.
  test('a stamp that resolves after a follow dropped a stamped note tags only rows still held', () async {
    // LAG-6 stamps a batch of 32 or fewer on the caller; the race this case
    // pins is the isolate path a larger batch (a restore) still takes.
    debugSpendTagInlineBatch = 0;
    addTearDown(() => debugSpendTagInlineBatch = kSpendTagInlineBatch);
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final seed = ledger.spendSeed!;
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final changeSeed = lockChangeSeedOf(seed, 0)!;
    final own = _changeNote(dest, changeSeed);
    own['spendTag'] = _tagHex(seed, own);
    final plain = _plainNote(dest);
    ledger.rememberNote(own);
    ledger.rememberNote(plain);
    _readAndScanned(ledger);
    // Both rows are verified, so the session export lists them in book order.
    final at = ledger.notes.indexWhere((n) => _hexOf(n['commit']) == _hexOf(plain['commit']));
    final exported = ledger.exportNotesForSession();
    expect(exported, hasLength(2));
    final plainRow = [exported[at]];
    final quote = ledger.quoteSendLevyUnits(
      restFrame: id.address,
      paymentCode: id.paymentCode,
      nanos: she('1'),
    );
    expect(_noteOf(ledger, own)['spendTag'], _tagHex(seed, own), reason: 'the stamp is still in its isolate');
    // The follow lists only the plain note: the one-time note leaves the book.
    await ledger.adoptCreditFollow({
      'notes': plainRow,
      'listedCommits': [_hexOf(plain['commit'])],
      'restFrame': id.address,
    });
    expect(ledger.notes, hasLength(1), reason: 'the follow dropped the one-time note');
    await quote;
    expect(ledger.notes, hasLength(1), reason: 'the stamp adds no row');
    final gotPlain = _noteOf(ledger, plain);
    expect(gotPlain['spendTag'], _tagHex(seed, plain), reason: 'the plain note under the wallet seed');
    expect(gotPlain['spendTag'], isNot(_tagHex(changeSeed, own)), reason: 'not the dropped note\'s tag');
    expect(gotPlain['spendTagOwnKey'], isNot(true));
    expect(gotPlain['spent'], isNot(true));
  });

  // Review round 1 (WH P3-3): a one-time note with a stale wallet-seed tag is
  // stamped again once; the own-key mark stops every later stamp from
  // deriving it again.
  test('a one-time note is stamped again only once', () async {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final seed = ledger.spendSeed!;
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final changeSeed = lockChangeSeedOf(seed, 0)!;
    final own = _changeNote(dest, changeSeed);
    own['spendTag'] = _tagHex(seed, own);
    ledger.rememberNote(own);
    _readAndScanned(ledger);
    await ledger.quoteSendLevyUnits(restFrame: id.address, paymentCode: id.paymentCode, nanos: she('1'));
    expect(_noteOf(ledger, own)['spendTag'], _tagHex(changeSeed, own));
    expect(ledger.exportNotesForSession().single['spendTagOwnKey'], isTrue, reason: 'the mark is saved');
    // A later stamp leaves a marked tag as it is: it is not derived again.
    ledger.rememberNote({...own, 'spendTag': 'kept'});
    await ledger.quoteSendLevyUnits(restFrame: id.address, paymentCode: id.paymentCode, nanos: she('1'));
    expect(_noteOf(ledger, own)['spendTag'], 'kept', reason: 'no second stamp');
  });
}

/// W6/W12: a wallet that quotes a send read the chain in this process and
/// scanned its bodies to the verified tip; its notes at height 1 sit below a
/// settled tip of 16. A book with no read plans nothing (design 5.8).
void _readAndScanned(ShearLedger ledger) {
  const tip = 16;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  ledger.scanToTip();
}

Map<String, dynamic> _noteOf(ShearLedger ledger, Map<String, dynamic> note) {
  final want = note['commit'] as Uint8List;
  return ledger.notes.singleWhere((n) {
    final c = n['commit'];
    if (c is! List || c.length != want.length) return false;
    for (var i = 0; i < want.length; i++) {
      if (c[i] != want[i]) return false;
    }
    return true;
  });
}

String _hexOf(Object? v) =>
    (v as List).map((b) => (b as int).toRadixString(16).padLeft(2, '0')).join();

/// A note of the wallet seed (no one-time key), with its sealed spend bytes.
Map<String, dynamic> _plainNote(String dest) => {
      'address': dest,
      'dest': dest,
      'kind': 'send',
      'commit': Uint8List.fromList(List<int>.filled(32, 17)),
      'noteCommit': Uint8List.fromList(List<int>.filled(32, 18)),
      'r': Uint8List.fromList(List<int>.filled(32, 19)),
      'nanos': _changeNanos,
      'height': 1,
      'verified': true,
      'spent': false,
    };

Map<String, dynamic> _changeNote(String dest, Uint8List changeSeed) => {
      'address': dest,
      'dest': dest,
      'kind': 'send',
      'commit': Uint8List.fromList(List<int>.filled(32, 7)),
      'noteCommit': Uint8List.fromList(List<int>.filled(32, 8)),
      'r': Uint8List.fromList(List<int>.filled(32, 9)),
      'nanos': _changeNanos,
      'height': 1,
      'verified': true,
      'spent': false,
      'spendSeed': changeSeed,
      'changeSeed': changeSeed,
    };

/// The tag an FS-1 spend of [note] under [seed] posts.
String _tagHex(Uint8List seed, Map<String, dynamic> note) {
  final x = admitScalarFromSeed(seed, {
    'kind': note['kind'],
    'commit': note['commit'],
    'noteCommit': note['noteCommit'],
  });
  final raw = pointBytes(spendTagPoint(x, admitPub(x)));
  return raw.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
}

class _Hold {
  final List<String> spendTags = [];
  final Map<String, dynamic> stats = {'ok': true, 'height': 40};
}

class _Book {
  _Book(this.server, this.hold, this.ledger, this.session, this.id, this.dest);
  final HttpServer server;
  final _Hold hold;
  final ShearLedger ledger;
  final ShearSession session;
  final ShearIdentity id;
  final String dest;

  Future<void> close() async {
    ledger.pool?.close();
    await server.close(force: true);
  }
}

Future<_Book> _liveBook() async {
  final hold = _Hold();
  final server = await _bind(hold);
  final dir = Directory.systemTemp.createTempSync('shear-lock-change-tag-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await session.loadOrCreate();
  await session.setPassword('test-pass-1');
  final id = session.identity!;
  final http = HttpClient()..idleTimeout = const Duration(milliseconds: 50);
  final pool = ShearPoolClient(
    baseUrl: 'http://127.0.0.1:${server.port}',
    http: http,
  );
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  return _Book(server, hold, ledger, session, id, dest);
}

Future<void> _remember(_Book book) async {
  book.session.rememberedNotes = book.ledger.exportNotesForSession();
  book.session.rememberedNotesCovered = 40;
  book.session.rememberedSealedHeight = 40;
  book.session.rememberedDests = [book.dest];
  await book.session.persist();
}

Future<HttpServer> _bind(_Hold hold) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    try {
      final path = req.uri.path;
      req.response.headers.contentType = ContentType.json;
      if (path.contains('notes')) {
        req.response.write(jsonEncode({'ok': true, 'notes': const <Object>[]}));
      } else if (path.contains('fluxset')) {
        req.response.write(jsonEncode({'ok': true, 'spendTags': hold.spendTags}));
      } else if (path.contains('stats')) {
        req.response.write(jsonEncode(hold.stats));
      } else {
        req.response.write('{"ok":true,"balance":0,"height":40}');
      }
      await req.response.close();
    } catch (_) {}
  });
  return server;
}
