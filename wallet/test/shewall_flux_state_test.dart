// shewall.bin gives a like-for-like reinstall (Owner order C-1240): everything Flux and the new
// chain's wallet keep on the device goes into the backup and comes back from it as it was. The
// worker tag (the wallet's own when none was set, else the one the user pasted), the answer to
// "Has this wallet mined?", the pool, where the wallet stands in its
// pickup box, the nodes the user named, and the new chain's wallet state with its notes and the
// shares brought in by hand. An import never blanks a tag and never makes a new random one.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_worker_tag.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'correct-horse';

String _own(ShearIdentity id) => qrSeedWorkerTag(id.seedBytes, network: 'shear-testnet-q1');

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('shewall-flux-'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  ShearSession session(String name) => ShearSession(store: File('${dir.path}/$name.json'));

  Future<ShearSession> roundTrip(ShearSession from, ShearIdentity id, String name) async {
    final file = await exportEncryptedShewall(
      identity: id,
      ledger: ShearLedger()..bindIdentity(id),
      password: _pw,
      dest: File('${dir.path}/$name-shewall.bin'),
      flux: from.fluxBackup(),
    );
    final to = session('$name-new');
    final back = await importEncryptedShewall(src: file, password: _pw, ledger: ShearLedger(), onFlux: to.applyFluxBackup);
    expect(back.seedHex, id.seedHex);
    return to;
  }

  test('a pasted worker tag and every Flux answer come back as they were', () async {
    final id = createIdentity();
    final a = session('a')
      ..fluxWorkerTag = 'A1H33P8sPH3mJUx-kyL42MMa'
      ..fluxMined = true
      ..poolAddress = 'https://pool.example'
      ..remoteWarningAck = true
      ..publicNodeConsent = true
      ..publicNodeChoiceMade = true
      ..launchpadCreator = 'ab' * 48
      ..fluxPickup = {'name': 'https://pool.example|A1H33P8sPH3mJUx-kyL42MMa', 'box': '00000000000000e0', 'next': 134}
      ..qrNodes = ['node.example:30404']
      ..qrState = {
        'v': 1,
        'chain': 'ab' * 48,
        'ledger': {
          'height': 7,
          'notes': [
            {'height': 0, 'position': 0, 'value': '14400000000000000'},
          ],
          'shares': [
            {'commitment': 'cd' * 48, 'nullifier': 'ef' * 48, 'secret': '01' * 48},
          ],
        },
      };
    final b = await roundTrip(a, id, 'pasted');
    expect(b.fluxWorkerTag, 'A1H33P8sPH3mJUx-kyL42MMa', reason: 'the tag the miners run under, verbatim');
    expect(b.fluxMined, isTrue);
    expect(b.poolAddress, 'https://pool.example');
    // Owner ruling C-1243: a yes to hosts off the device is this device's yes. It does not
    // travel in a backup, so a restored device asks once before it contacts a pool or a public
    // node, and the old and the new device are not shown to them as one by the restore.
    expect(b.remoteWarningAck, isFalse);
    final written = a.fluxBackup();
    expect(written.containsKey('remoteWarningAck'), isFalse);
    expect(written.containsKey('publicNodeConsent'), isFalse);
    expect(written.containsKey('publicNodeChoiceMade'), isFalse);
    expect(b.fluxPickup, a.fluxPickup, reason: 'where the wallet stands in its box');
    expect(b.qrNodes, ['node.example:30404']);
    expect(jsonEncode(b.qrState), jsonEncode(a.qrState), reason: 'the new chain state: its notes and the shares brought in by hand');
    expect(qrEffectiveWorkerTag(set: b.fluxWorkerTag, own: _own(id)), 'A1H33P8sPH3mJUx-kyL42MMa');
    expect(b.publicNodeConsent, isFalse);
    expect(b.publicNodeChoiceMade, isFalse, reason: 'the new device asks');
    expect(b.launchpadCreator, 'ab' * 48, reason: 'a key no seed gives back');
  });

  test('with no tag set the reinstall is on the wallet\'s own tag, the same as before; nothing random is made', () async {
    final id = createIdentity();
    final a = session('a2')..fluxMined = true;
    expect(a.fluxWorkerTag, isEmpty);
    final own = qrEffectiveWorkerTag(set: a.fluxWorkerTag, own: _own(id));
    expect(own, _own(id));
    final b = await roundTrip(a, id, 'own');
    expect(b.fluxWorkerTag, isEmpty, reason: 'no tag is written where none was set');
    expect(qrEffectiveWorkerTag(set: b.fluxWorkerTag, own: _own(id)), own);
    expect(b.fluxMined, isTrue);
    expect(b.launchpadCreator, isEmpty);
    expect(b.publicNodeConsent, isFalse);
    expect(b.fluxPickup, isNull);
    expect(b.qrState, isNull);
  });

  test('a backup written before this holds no Flux state: the import leaves the new wallet as it is', () async {
    final id = createIdentity();
    final file = await exportEncryptedShewall(identity: id, ledger: ShearLedger()..bindIdentity(id), password: _pw, dest: File('${dir.path}/old-shewall.bin'));
    final to = session('old-new');
    var called = false;
    await importEncryptedShewall(src: file, password: _pw, ledger: ShearLedger(), onFlux: (j) {
      called = true;
      to.applyFluxBackup(j);
    });
    expect(called, isFalse);
    expect(to.fluxWorkerTag, isEmpty);
    expect(qrEffectiveWorkerTag(set: to.fluxWorkerTag, own: _own(id)), _own(id), reason: 'the seed\'s own tag');
  });

  test('a backup is read with care: a text that is no worker tag is not taken, an unknown form changes nothing', () {
    final s = session('care')..fluxWorkerTag = 'rig-01';
    s.applyFluxBackup({'v': 2, 'workerTag': 'other'});
    expect(s.fluxWorkerTag, 'rig-01', reason: 'an unknown form is left alone');
    for (final bad in ['she1qxz768sal0h2n6', 'has space', 'a' * 33, '../x']) {
      s.applyFluxBackup({'v': 1, 'workerTag': bad});
      expect(s.fluxWorkerTag, isEmpty, reason: 'refused: $bad');
    }
    s.applyFluxBackup({'v': 1, 'workerTag': ' rig-02 ', 'mined': 'yes', 'remoteWarningAck': 1, 'pickup': 'x', 'qrState': 7, 'qrNodes': 'n', 'launchpadCreator': 'AB' * 48, 'publicNodeConsent': 'true'});
    expect(s.launchpadCreator, isEmpty, reason: 'not 96 small hex digits');
    expect(s.publicNodeConsent, isFalse);
    // A backup that names a yes (one written before the ruling, or by another hand) gives none.
    s.applyFluxBackup({'v': 1, 'workerTag': 'rig-02', 'remoteWarningAck': true, 'publicNodeConsent': true, 'publicNodeChoiceMade': true});
    expect(s.remoteWarningAck, isFalse);
    expect(s.publicNodeConsent, isFalse);
    expect(s.publicNodeChoiceMade, isFalse);
    s.applyFluxBackup({'v': 1, 'workerTag': 'rig-02', 'fluxPoolAck': true, 'poolAck': true});
    expect(s.fluxPoolAck, isFalse, reason: 'the yes to a pool is the device\'s own too');
    expect(session('w').fluxBackup().keys.where((k) => k.toLowerCase().contains('ack') || k.toLowerCase().contains('consent')), isEmpty);
    // And an import never takes away a yes given on this device.
    final here = session('here')
      ..remoteWarningAck = true
      ..publicNodeConsent = true
      ..publicNodeChoiceMade = true;
    here.applyFluxBackup({'v': 1, 'workerTag': 'rig-02'});
    expect(here.remoteWarningAck, isTrue);
    expect(here.publicNodeConsent, isTrue);
    expect(here.publicNodeChoiceMade, isTrue);
    expect(s.fluxWorkerTag, 'rig-02');
    expect(s.fluxMined, isFalse, reason: 'only a true is a yes');
    expect(s.remoteWarningAck, isFalse);
    expect(s.fluxPickup, isNull);
    expect(s.qrState, isNull);
    expect(s.qrNodes, isEmpty);
  });

  test('a wallet file never hands the wallet a tag no pool takes, and a new wallet in the folder starts on its own tag', () async {
    final s = session('plain')
      ..fluxWorkerTag = 'she1qxz768sal0h2n6'
      ..fluxPoolAck = true;
    s.identity = createIdentity();
    await s.setPassword(_pw);
    final again = ShearSession(store: s.store);
    await again.loadOrCreate();
    await again.unlock(_pw);
    expect(again.fluxPoolAck, isTrue, reason: 'the yes to a pool is kept in the wallet file of this device');
    expect(again.fluxWorkerTag, isEmpty, reason: 'read from the file with the pool\'s own rule');

    final src = File('lib/shear_session.dart').readAsStringSync();
    final reset = src.substring(src.indexOf('resetForNewBook'));
    expect(reset.substring(0, reset.indexOf('fluxMined = false;')), contains("fluxWorkerTag = '';"), reason: 'a tag set for the old wallet is not carried to a new one');
  });

  test('the command line writes and reads the same backup as the app', () {
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    expect(RegExp(r'flux: session\.fluxBackup\(\),').allMatches(cli).length, RegExp(r'exportEncryptedShewall\(').allMatches(cli).length);
    expect(RegExp(r'onFlux: \(j\) => flux = j,').allMatches(cli).length, RegExp(r'importEncryptedShewall\(').allMatches(cli).length);
    expect(RegExp(r'exportEncryptedShewall\(').allMatches(cli).length, greaterThan(0));
  });

  test('what the user sets is saved when it is set, so a backup made next holds it', () {
    // On the new chain a changed pool address was kept in memory only, until something else
    // happened to save: a close before the next block lost it, and a backup held the old pool.
    final app = File('lib/main.dart').readAsStringSync();
    final at = app.indexOf('onAddress: (addr) {');
    final body = app.substring(at, app.indexOf('},', at));
    expect(body, contains('session.poolAddress = addr;'));
    expect(body, contains('if (widget.newChain || !widget.skipPoolSync) unawaited(_persistQuiet());'));
    expect(body.contains('_v12Quiet'), isFalse);
    // The pool check on the new chain asks the pool's own question.
    expect(app, contains('askRemoteConsent: widget.newChain ? _askFluxPoolConsent : _askFluxRemoteConsent,'));
    // The yes is this device's yes to ask a pool, the one set now or later (the question says
    // so). A change of pool does not take it away behind a switch that still reads on.
    expect(body.contains('fluxPoolAck'), isFalse);
  });

  test('an import that fails leaves nothing of the backup in the wallet', () {
    // The Flux state is taken only once the import has gone through, in the app and on the
    // command line: a failed import followed by another file must not run on the first one's tag.
    final app = File('lib/main.dart').readAsStringSync();
    final imp = app.substring(app.indexOf('Future<void> _importShewall()'));
    expect(imp.indexOf('onFlux: (j) => flux = j,'), greaterThan(0));
    expect(imp.indexOf('if (flux != null) session.applyFluxBackup(flux!);'), greaterThan(imp.indexOf('session.rememberedTxs = [')));
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    expect(cli.indexOf('if (flux != null) session.applyFluxBackup(flux!);'), greaterThan(cli.indexOf('onFlux: (j) => flux = j,')));
    // And when the last step of the app's import fails, what was taken is put down again.
    expect(imp, contains("if (flux != null) session.applyFluxBackup(const {'v': 1});"));
    expect(imp, contains('session.deployedVortices = const [];'), reason: 'nor the vortices of the file that failed');
  });

  test('the app writes the Flux state into every export and reads it on every import', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(RegExp(r'flux: session\.fluxBackup\(\),').allMatches(src).length, 1);
    expect(RegExp(r'onFlux: \(j\) => flux = j,').allMatches(src).length, 1);
    expect(RegExp(r'exportShewall(OffUi)?\(').allMatches(src).length, 1, reason: 'one export in the app, and it carries the Flux state');
    expect(RegExp(r'importEncryptedShewall\(').allMatches(src).length, 1, reason: 'one import in the app, and it reads the Flux state');
  });
}
