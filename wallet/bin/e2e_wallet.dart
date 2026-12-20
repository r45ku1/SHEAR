import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shear_wallet/shear_checkpoint.dart' show CheckpointPin;
import 'package:shear_wallet/shear_eip712.dart' show hexToBytes;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_note.dart' show debugVerifyValueTiming;
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';

/// The real wallet library, driven one JSON command per line, for the
/// multi-process e2e harness (node/tests/e2e/net.js). The harness listens on
/// SHEAR_E2E_CTL (host:port); this program connects, reads commands and
/// answers each with one line starting `E2E `. The calls are the ones the
/// GUI makes, in its order: its own node client (SHEAR_E2E_RPC), the credit
/// follow and history read, the portal read, postReserveDeposit,
/// postReserveVaultClaim, a Continuum send, and the shewall export and
/// import. Nothing here is a fixture: every figure comes from the node.
///
/// SHEAR_E2E_MAGIC names the node's book; the ledger binds every digest to it
/// (ShearLedger.bookMagic). The harness runs the regtest book.
///
/// Run by wallet/e2e/e2e_wallet_test.dart under `flutter test` (the library
/// needs the Flutter test binding's toolchain, as the emitters do).
Future<void> main([List<String> args = const []]) async {
  final env = Platform.environment;
  final ctl = env['SHEAR_E2E_CTL'] ?? '';
  final rpc = env['SHEAR_E2E_RPC'] ?? '';
  final magic = env['SHEAR_E2E_MAGIC'] ?? kBookMagic;
  final at = ctl.lastIndexOf(':');
  if (at <= 0 || rpc.isEmpty) throw StateError('e2e_wallet needs SHEAR_E2E_CTL and SHEAR_E2E_RPC');
  final sock = await Socket.connect(ctl.substring(0, at), int.parse(ctl.substring(at + 1)));
  final driver = _Driver(rpc, magic, pinFromJson(env['SHEAR_E2E_CHECKPOINT']));
  try {
    await for (final line in utf8.decoder.bind(sock).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      Map<String, dynamic> reply;
      try {
        final cmd = Map<String, dynamic>.from(jsonDecode(line) as Map);
        reply = await driver.run(cmd);
      } catch (e, st) {
        reply = {'ok': false, 'error': e.toString(), 'stack': st.toString().split('\n').take(8).join(' | ')};
      }
      sock.write('E2E ${jsonEncode(reply)}\n');
      await sock.flush();
      if (reply['bye'] == true) break;
    }
  } finally {
    driver.close();
    await sock.close();
  }
}

/// The checkpoint a private test chain on a production book verifies
/// against (money-flow leg 2: the real testnet book, mined in the test from
/// genesis). A shipped build installs the release pin itself; the pin-less
/// walk is for the regtest book only, so a testnet-book test chain names its
/// own pin, built by the harness from that chain's headers. Null when unset.
CheckpointPin? pinFromJson(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final m = Map<String, dynamic>.from(jsonDecode(raw) as Map);
  return CheckpointPin(
    network: '${m['network']}',
    height: (m['height'] as num).toInt(),
    hashHex: '${m['hashHex']}',
    timeMs: (m['timeMs'] as num).toInt(),
    bits: (m['bits'] as num).toInt(),
    anchorHeight: (m['anchorHeight'] as num).toInt(),
    anchorTimeMs: (m['anchorTimeMs'] as num).toInt(),
    anchorBits: (m['anchorBits'] as num).toInt(),
    priorTimesMs: [for (final t in (m['priorTimesMs'] as List)) (t as num).toInt()],
    genesisHashHex: '${m['genesisHashHex'] ?? ''}',
  );
}

class _Driver {
  _Driver(this.rpc, this.magic, [this.pin]);

  final String rpc;
  final String magic;
  final CheckpointPin? pin;
  ShearPoolClient? client;
  ShearLedger? ledger;
  bool autoMerge = true;
  ShearReserve reserve = ShearReserve();
  ShearIdentity? id;

  ShearPoolClient _client() {
    if (client != null) return client!;
    // The GUI's own-node path: reads and posts go to this node only.
    final c = ShearPoolClient(userUrl: rpc);
    c.useOwnNode(rpc);
    return client = c;
  }

  void _fresh(ShearIdentity ident) {
    final l = ShearLedger(pool: _client());
    // LAG-6 side-by-side: header checks on the hash isolate, as the GUI follow worker.
    l.headerHashService = true;
    l.bookMagic = magic;
    l.bindIdentity(ident);
    if (pin != null) l.installCheckpoint(pin!);
    ledger = l;
    reserve = ShearReserve();
    id = ident;
  }

  String get _dest => ledger!.currentDest(id!.address, paymentCode: id!.paymentCode);

  // ---- LAG-5 (owner ruling, 24 Nov 2026): an open, online wallet is always
  // at the tip. The driver follows its node by itself, as the GUI follows each
  // tip its node announces: a new sealed block starts the chain follow
  // (headers and bodies to the tip) at once. Nothing waits in front of it:
  // history, re-posts, the merge round and the portal read run beside it, and
  // the merge's crypto runs off this isolate (net.js WALLET_DRIVER_ENV).
  bool _closed = false;
  Future<void>? _tipLoop;
  Future<BigInt>? _chainRun;
  bool _sideBusy = false;

  /// LAG-6 STEP A: one `E2E_TIMING` line per step this driver runs (stderr,
  /// kept in the harness's wallet log): the step, its milliseconds, and the
  /// sizes it may grow with. No dest, key or id.
  void _timing(String step, int ms, [Map<String, Object?> more = const {}]) {
    final l = ledger;
    stderr.writeln('E2E_TIMING ${jsonEncode({
          'step': step,
          'ms': ms,
          'notes': l?.notes.length ?? 0,
          'merges': l?.pendingMerges.length ?? 0,
          'bookTip': l?.bookTip ?? 0,
          'bodyScanTo': l?.bodyScanTo ?? 0,
          'at': DateTime.now().toUtc().toIso8601String(),
          ...more,
        })}');
  }

  Future<T> _timed<T>(String step, Future<T> Function() run, [Map<String, Object?> more = const {}]) async {
    final sw = Stopwatch()..start();
    try {
      return await run();
    } finally {
      _timing(step, sw.elapsedMilliseconds, more);
    }
  }

  /// LAG-6: when this wallet's tip read first saw each height, and when its
  /// checked tip and body scan were on it (wall clock, ms). The harness reads
  /// them with `tips` and splits each block's wait into arrival and the
  /// wallet's own processing.
  final Map<int, int> _tipSeenMs = {};
  final Map<int, int> _tipDoneMs = {};
  int _tipSeenTo = 0;
  int _tipDoneTo = 0;

  void _noteTipSeen(int tip) {
    if (tip <= _tipSeenTo) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Only the newest 4096 heights are kept.
    for (var h = tip - _tipSeenTo > 4096 ? tip - 4095 : _tipSeenTo + 1; h <= tip; h++) {
      _tipSeenMs[h] = now;
    }
    _tipSeenTo = tip;
  }

  void _noteTipDone() {
    final l = ledger;
    if (l == null || l.spendableReadFailed) return;
    final at = l.bookTip < l.bodyScanTo ? l.bookTip : l.bodyScanTo;
    if (at <= _tipDoneTo) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var h = at - _tipDoneTo > 4096 ? at - 4095 : _tipDoneTo + 1; h <= at; h++) {
      _tipSeenMs.putIfAbsent(h, () => now);
      _tipDoneMs[h] = now;
    }
    _tipDoneTo = at;
    if (at > _tipSeenTo) _tipSeenTo = at;
  }

  /// The heights done since the last call (drained), and where the wallet is.
  Map<String, dynamic> _tips() {
    final l = ledger;
    final done = _tipDoneMs.keys.toList()..sort();
    final out = [
      for (final h in done) {'h': h, 'seenMs': _tipSeenMs[h] ?? _tipDoneMs[h], 'doneMs': _tipDoneMs[h]},
    ];
    for (final h in done) {
      _tipDoneMs.remove(h);
      _tipSeenMs.remove(h);
    }
    return {
      'ok': true,
      'tips': out,
      'bookTip': l?.bookTip ?? 0,
      'bodyScanTo': l?.bodyScanTo ?? 0,
      'readFailed': l?.spendableReadFailed,
      'nowMs': DateTime.now().millisecondsSinceEpoch,
    };
  }

  /// How often the driver reads its node's tip while it is at the tip.
  static const _kTipPoll = Duration(milliseconds: 150);

  /// LAG-6: the tip watch. It reads the node's tip every [_kTipPoll]
  /// whatever the follow is doing, so the time a block waits behind a running
  /// follow is the wallet's own processing in the report, never arrival.
  Future<void>? _tipWatch;

  Future<void> _tipWatchLoop() async {
    while (!_closed) {
      final c = ledger?.pool;
      if (c != null && id != null) {
        try {
          final tip = ((await c.stats().timeout(const Duration(seconds: 2)))['height'] as num?)?.toInt() ?? 0;
          if (tip > 0) _noteTipSeen(tip);
        } catch (_) {}
      }
      await Future<void>.delayed(_kTipPoll);
    }
  }

  void _startTipFollow() {
    _tipWatch ??= _tipWatchLoop();
    // LAG-6 profile: the ledger's follow steps, as E2E_TIMING lines.
    debugVerifyValueTiming = true;
    debugFollowStepSink ??= (step, micros, more) => _timing('follow.$step', (micros / 1000).round(), {'us': micros, ...more});
    _tipLoop ??= _tipFollowLoop();
  }

  Future<void> _tipFollowLoop() async {
    while (!_closed) {
      final l = ledger;
      final c = l?.pool;
      if (l == null || c == null || id == null) {
        await Future<void>.delayed(_kTipPoll);
        continue;
      }
      // The tip the watch last saw (it reads the node beside this loop).
      final tip = _tipSeenTo;
      if (_closed) break;
      if (tip > 0 && (tip > l.bookTip || tip > l.bodyScanTo || l.spendableReadFailed)) {
        try {
          await _chainFollow();
        } catch (_) {}
        _sideWork();
        // A read that failed is not retried in a tight loop.
        if (identical(ledger, l) && l.spendableReadFailed) await Future<void>.delayed(const Duration(milliseconds: 500));
        continue;
      }
      await Future<void>.delayed(_kTipPoll);
    }
  }

  /// One chain follow at a time on the ledger; a caller that finds one
  /// running waits for it, then runs its own (the tip may have moved).
  Future<BigInt> _chainFollow() async {
    while (_chainRun != null) {
      try {
        await _chainRun;
      } catch (_) {}
    }
    final l = ledger!;
    final from = l.bodyScanTo;
    final run = _timed('chainFollow', () => l.populateSpendableFromNodeNanos(id!.address, paymentCode: id!.paymentCode), {'from': from});
    _chainRun = run;
    try {
      return await run;
    } finally {
      if (identical(_chainRun, run)) _chainRun = null;
      if (identical(ledger, l)) _noteTipDone();
    }
  }

  /// The GUI's after-follow work (re-post merges in flight, start one capped
  /// merge round), beside the tip follow, never in front of it.
  void _sideWork() {
    if (_sideBusy) return;
    final l = ledger;
    if (l == null || id == null) return;
    _sideBusy = true;
    unawaited(() async {
      try {
        l.spendSeed ??= hexToBytes(id!.seedHex);
        await _timed('side.repostMerges', () => l.repostPendingMerges());
        if (autoMerge) {
          final sw = Stopwatch()..start();
          l.startPayoutConsolidate(id!.address, paymentCode: id!.paymentCode);
          _timing('side.mergeStartCall', sw.elapsedMilliseconds);
          unawaited(_timed('side.mergeRound', () => l.finishPayoutConsolidate()));
        }
      } catch (_) {
      } finally {
        _sideBusy = false;
      }
    }());
  }

  Future<Map<String, dynamic>> run(Map<String, dynamic> cmd) async {
    switch (cmd['cmd']) {
      case 'create':
        final seedHex = cmd['seed'] as String?;
        final ident = createIdentity(seedHex == null ? null : hexToBytes(seedHex));
        _fresh(ident);
        _startTipFollow();
        // The seed never leaves the wallet process: the harness keeps every reply in its log.
        return _who();
      case 'sync':
        return _sync();
      case 'autoMerge':
        // The harness pauses background merging where it compares two wallets
        // at one merge schedule (the restore stage), and resumes it after.
        autoMerge = cmd['on'] == true;
        ledger?.autoConsolidate = autoMerge;
        return {'ok': true, 'autoMerge': autoMerge};
      case 'state':
        return _state();
      case 'tips':
        return _tips();
      case 'lock':
        return _lock();
      case 'claim':
        return _claim(cmd);
      case 'send':
        return _send(cmd);
      case 'receive':
        // A fresh receive address of this wallet, as the Receive screen
        // allocates one (money-flow: a send to self goes to a new one).
        return {'ok': true, 'dest': ledger!.allocateReceiveDest(id!.address, paymentCode: id!.paymentCode)};
      case 'sendAll':
        // The Send-all quote the button fills (pay) with its fee, in units.
        final q = await ledger!.sendAllQuote(id!.address, paymentCode: id!.paymentCode, memo: cmd['memo'] == true);
        return {
          'ok': q != null,
          'pay': q == null ? null : _wire(q.payNanos),
          'fee': q == null ? null : _wire(q.feeNanos),
          'rest': q == null ? null : _wire(q.restNanos),
          'spendable': q == null ? null : _wire(q.spendableNanos),
        };
      case 'withdraw':
        return _withdraw();
      case 'backup':
        final file = File(cmd['file'] as String);
        await exportEncryptedShewall(
          identity: id!,
          ledger: ledger!,
          password: cmd['password'] as String,
          dest: file,
          reserveSnapshot: _reserveSnap(),
        );
        return {'ok': true, 'file': file.path, 'bytes': file.lengthSync()};
      case 'restore':
        final l = ShearLedger(pool: _client());
        // LAG-6 side-by-side: header checks on the hash isolate, as the GUI follow worker.
        l.headerHashService = true;
        l.bookMagic = magic;
        l.autoConsolidate = autoMerge;
        final r = ShearReserve();
        final ident = await importEncryptedShewall(
          src: File(cmd['file'] as String),
          password: cmd['password'] as String,
          ledger: l,
          reserve: r,
        );
        l.bindIdentity(ident);
        if (pin != null) l.installCheckpoint(pin!);
        ledger = l;
        reserve = r;
        id = ident;
        _startTipFollow();
        return {..._who(), 'state': _state()};
      case 'notes':
        return {
          'ok': true,
          'notes': [
            for (final n in ledger!.notes)
              {
                'kind': '${n['kind']}',
                'spent': n['spent'] == true,
                'locked': n['locked'] == true,
                'height': n['height'],
                'nanos': _unitsOrNull(n['nanos']),
                'verified': n['verified'] == true,
                // Diagnostics for the restore stage: a public commitment prefix and
                // the last six characters of the own dest (the full one is not logged).
                'commit': n['commit'] is Uint8List ? _hex(n['commit'] as Uint8List).substring(0, 16) : '',
                'dest': () {
                  final d = '${n['address'] ?? n['dest'] ?? ''}';
                  return d.length > 6 ? d.substring(d.length - 6) : d;
                }(),
                'bodyProven': n['bodyProven'] == true,
                'mergeOf': n['mergeOf'] != null,
              },
          ],
        };
      case 'history':
        // The history the wallet shows, without ids or dests: what kind of
        // row, at which height, for how much, and whether it names change.
        return {
          'ok': true,
          'rows': [
            for (final t in ledger!.ownerHistory(id!.address))
              {
                'kind': t.kind,
                'height': t.height,
                'amount': _wireOrNull(t.units),
                'confirmed': t.confirmed,
                'change': t.change != null,
                'toSelf': t.toSelf,
              },
          ],
        };
      case 'bye':
        _closed = true;
        return {'ok': true, 'bye': true};
    }
    throw ArgumentError('unknown cmd ${cmd['cmd']}');
  }

  /// An amount as the harness reads it: a decimal digit string of integer
  /// units (1 SHE = 10^11 units). node/tests read it with BigInt, exactly.
  static String _wire(BigInt units) => units.toString();

  /// [_wire] of a row's units, or null when the row's units are unknown.
  static String? _wireOrNull(BigInt? units) => units == null ? null : _wire(units);

  /// A note's stored `nanos` field as units on the wire: an int, a BigInt or
  /// a digit string; anything else (a pot leaves it null) is unknown, null.
  static String? _unitsOrNull(Object? raw) {
    if (raw is int) return _wire(BigInt.from(raw));
    if (raw is BigInt) return _wire(raw);
    if (raw is String && RegExp(r'^-?\d+$').hasMatch(raw)) return _wire(BigInt.parse(raw));
    return null;
  }

  String _hex(Uint8List b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

  Map<String, dynamic> _who() => {
        'ok': true,
        'she1': id!.paymentCode,
        'address': id!.address,
        'dest': ledger!.homeDest(id!.address, paymentCode: id!.paymentCode),
        // R01a D2: the wallet mines to its dedicated mining dest, with the
        // certificate the pool needs before the chain registers it.
        'miningDest': ledger!.miningDest(id!.address, paymentCode: id!.paymentCode) ?? '',
        'mineBase': () {
          final c = ledger!.miningCertificate(ledger!.bookMagic, id!.address, paymentCode: id!.paymentCode);
          return c == null ? '' : _hex(c);
        }(),
        'magic': ledger!.bookMagic,
      };

  /// The GUI's sync: the credit follow and history from its own node, then the portal read.
  Future<Map<String, dynamic>> _sync() async {
    final l = ledger!;
    // The GUI's credit follow (main.dart _followCredits): headers and compact
    // blocks from its own node, with the chain rows. Full is what the GUI
    // picks once its own node is honest and caught up.
    // The GUI's own-node read (main.dart _followCredits with spendableFirst
    // runs populateSpendableFromNode in its worker): the body scan of every
    // block up to the verified tip, then the history read.
    final opened = await _chainFollow();
    await _timed('sync.history', () => l.syncHistory(id!.address));
    // The own-node path merges small notes in the background as they mature
    // (R59, Raskul 2 Nov 2026): merges in flight are re-posted and settled from
    // chain data, then one capped merge round runs if more than a send's worth
    // of notes is mature. A send then draws on a few large notes.
    l.spendSeed ??= hexToBytes(id!.seedHex);
    await _timed('sync.repostMerges', () => l.repostPendingMerges());
    // As the GUI's follow does: the merge runs in the background, never inside the
    // sync. Awaiting every round here (each proves a send's worth of inputs) held
    // the header walk back 90 blocks on a 4-core host (devnet-core run, stage 5).
    if (autoMerge) l.startPayoutConsolidate(id!.address, paymentCode: id!.paymentCode);
    // The GUI's _syncVaults: the portal read is best effort and a failure
    // leaves the reserve as it was. Its error is reported, not hidden.
    final read = await _timed('sync.portalRead', () => readVaultPortal(l.pool!, _dest));
    if (read.portal != null) reserve.applyRemotePortal(_dest, read.portal!);
    ownPortalFigures(reserve, l, _dest);
    return {..._state(), 'opened': _wire(opened), 'portalError': read.error};
  }

  Map<String, dynamic> _state() {
    final sw = Stopwatch()..start();
    try {
      return _stateNow();
    } finally {
      _timing('state', sw.elapsedMilliseconds);
    }
  }

  /// Why each unspent note is or is not usable now, with counts and units per
  /// reason (diagnostics for the e2e log; not a wallet figure). The first
  /// reason that applies, in this order: locked, reserved, usable, unmined,
  /// notBodyProven, shortOfAnchor (split by merge output or not), other.
  Map<String, Map<String, Object>> _noteReasons(ShearLedger l) {
    final count = <String, int>{};
    final units = <String, BigInt>{};
    void add(String k, Map<String, dynamic> n) {
      count[k] = (count[k] ?? 0) + 1;
      units[k] = (units[k] ?? BigInt.zero) + (noteNanosExact(n) ?? BigInt.zero);
    }

    for (final n in l.notes) {
      if (n['spent'] == true) continue;
      if ('${n['kind']}' == 'lock' || isVaultLockNote(n)) {
        add('locked', n);
      } else if (n['reservedBy'] != null) {
        add('reserved', n);
      } else if (l.usableNote(n)) {
        add('usable', n);
      } else if (n['height'] is! num || (n['height'] as num) < 1) {
        add(n['mergeOf'] != null ? 'unmined.mergeOutput' : 'unmined', n);
      } else if (l.bodyProofRequired && n['bodyProven'] != true) {
        add('notBodyProven', n);
      } else if (!l.spendReadyAt((n['height'] as num).toInt())) {
        add(n['mergeOf'] != null ? 'shortOfAnchor.mergeOutput' : 'shortOfAnchor', n);
      } else {
        add('other', n);
      }
    }
    return {
      for (final k in count.keys) k: <String, Object>{'n': count[k]!, 'nanos': _wire(units[k]!)},
    };
  }

  Map<String, dynamic> _stateNow() {
    final l = ledger!;
    final p = reserve.portal(_dest);
    // W4: the period the chain plan has due, or null; never an amount.
    l.settlePageHeights();
    final claimDue = vaultClaimPlan(l, seed: hexToBytes(id!.seedHex), dest: _dest)?.period;
    return {
      'ok': true,
      'sealed': l.sealedHeight,
      'spendable': _wire(l.spendableOwnedNanos(id!.address, paymentCode: id!.paymentCode)),
      'pending': _wire(l.pendingNanos(id!.address, paymentCode: id!.paymentCode)),
      'painted': _wire(l.spendableOwnedNanos(id!.address, paymentCode: id!.paymentCode)),
      // The Send button's planner figure, in units: what a send can draw now.
      'selectable': _wire(l.plannerSelectableNanos(id!.address, paymentCode: id!.paymentCode)),
      'readFailed': l.spendableReadFailed,
      'bookTip': l.bookTip,
      'bodyScanTo': l.bodyScanTo,
      'headerReadTimeouts': l.headerReadTimeouts,
      'bodyProofRequired': l.bodyProofRequired,
      'noteCount': l.notes.length,
      // Merges (R59): records by state, reserved inputs, and the mature note
      // count a send would draw from against the one-send cap and against the
      // line the background merge stops at (Jacob's Ladder, C-708/C-717: the
      // ladder keeps more coins than one send takes).
      'merges': () {
        final byState = <String, int>{};
        for (final m in l.pendingMerges) {
          final st = '${m['state']}';
          byState[st] = (byState[st] ?? 0) + 1;
        }
        var reserved = 0;
        var mature = 0;
        for (final n in l.notes) {
          if (n['reservedBy'] != null) reserved += 1;
          if (l.usableNote(n) && (n['kind'] ?? '').toString() != 'lock') mature += 1;
        }
        return {
          'byState': byState,
          'inFlight': (byState['posting'] ?? 0) + (byState['posted'] ?? 0),
          'reserved': reserved,
          'mature': mature,
          'cap': kMaxInputsPerSend,
          'line': l.backgroundMergeLine(id!.address, paymentCode: id!.paymentCode),
        };
      }(),
      'bodyScanError': l.bodyScanError,
      'noteReasons': _noteReasons(l),
      'headerSyncError': l.headerSyncError,
      'portal': {
        'staked': _wire(BigInt.from(p.staked)),
        'idle': _wire(BigInt.from(p.idle)),
        'joined': p.joined,
        'claimDue': claimDue,
        'lockEpoch': p.lockEpoch,
        'lockIndex': p.lockIndex,
      },
      'epochStartMs': reserve.epochStartMs,
      'locks': [
        for (final n in l.notes)
          if ('${n['kind']}' == 'lock') {'spent': n['spent'] == true, 'height': n['height'], 'portalId': '${n['portalId'] ?? ''}'},
      ],
      'remark': l.reserveRemark,
      'waitMs': l.reserveWaitMs,
      'waitHeight': l.reserveWaitHeight,
      'leaves': l.vaultLeavesBefore(1 << 40).length,
      // The period rewards this wallet holds (its claim notes).
      'rewards': [
        for (final n in l.notes)
          if ('${n['kind']}' == 'reward-claim')
            {
              'nanos': _wireOrNull(noteNanosExact(n)),
              'height': n['height'],
              'spent': n['spent'] == true,
              'period': n['claimPeriod'],
            },
      ],
      // Units in this wallet's spent notes (lock rows aside): what its own
      // posts took out of Spendable, whatever matured meanwhile.
      'spentNanos': () {
        var nanos = BigInt.zero;
        for (final n in l.notes) {
          if (n['spent'] != true || '${n['kind']}' == 'lock') continue;
          nanos += noteNanosExact(n) ?? BigInt.zero;
        }
        return _wire(nanos);
      }(),
      'claim': () {
        l.settlePageHeights();
        final plan = vaultClaimPlan(l, seed: hexToBytes(id!.seedHex), dest: _dest);
        return plan == null ? null : {'period': plan.period, 'slot': plan.slot, 'lockHeight': plan.lock.height, 'claimed': plan.lock.claimed.toList()};
      }(),
    };
  }

  /// One π lock, as the vault Deposit button posts it.
  Future<Map<String, dynamic>> _lock() async {
    final result = await postReserveDeposit(
      ledger: ledger!,
      reserve: reserve,
      restFrame: id!.address,
      paymentCode: id!.paymentCode,
      dest: _dest,
      nanos: BigInt.from(kPiSheNanos),
      depth: 0,
      spendSeed: hexToBytes(id!.seedHex),
      local: false,
      publicIpConsent: true,
    );
    return {'ok': result.posted, 'posted': result.posted, 'remark': result.remark, 'id': result.tx?.id};
  }

  /// The claim the GUI posts.
  Future<Map<String, dynamic>> _claim(Map<String, dynamic> cmd) async {
    final posted = await postReserveVaultClaim(
      ledger!,
      reserve: reserve,
      dest: _dest,
      payout: _dest,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      spendSeed: hexToBytes(id!.seedHex),
      local: false,
      publicIpConsent: true,
    );
    if (posted == null) {
      return {'ok': false, 'posted': false, 'remark': ledger!.reserveRemark, 'waitMs': ledger!.reserveWaitMs};
    }
    return {'ok': true, 'posted': true, 'id': posted.tx.id, 'nanos': _wireOrNull(posted.tx.units)};
  }

  /// A Continuum send of `she` to `to`, as the Send button posts it
  /// (main.dart calls submitContinuumSend). One Flow input spends one note, so
  /// a send of more than one note posts the planned batches (sendSpendableSum);
  /// ledger.send alone is the single-note path and refuses a larger send.
  /// The wallet's own node is loopback, so it is not a public node.
  Future<Map<String, dynamic>> _send(Map<String, dynamic> cmd) async {
    final l = ledger!;
    // As the Send button: the typed text is the amount, sent as its exact
    // units (main.dart parseSheDecimalToNanos). Text that is not an exact
    // amount above zero is refused before anything is posted.
    final typed = typedSendNanos(cmd['she'].toString());
    if (typed == null) return {'ok': false, 'error': 'bad_amount', 'she': cmd['she'].toString()};
    // `toSpendDest`: the money-flow same_dest guard sends to the dest this
    // wallet would spend the amount from (flowSpendFrom), which the wallet
    // must refuse. The dest is not echoed.
    final to = cmd['toSpendDest'] == true
        ? flowSpendFrom(l, restFrame: id!.address, paymentCode: id!.paymentCode, nanos: typed)
        : cmd['to'] as String;
    // What the send costs the user: the notes it starts from, the proofs and
    // the transactions it posts, and the wall time (the e2e stage budgets it).
    final notesHeld = l.notes.where((n) => n['spent'] != true).length;
    // The notes free before the send (by commit): those spent or reserved
    // after it are its inputs. C-744: a send that needs k txs (more inputs
    // than one tx takes) has k x the budget, so the e2e checks k against them.
    String keyOf(Map n) {
      final c = n['commit'];
      return c is List ? c.map((b) => (b as int).toRadixString(16).padLeft(2, '0')).join() : '$c';
    }
    final freeBefore = <String>{
      for (final n in l.notes)
        if (n['spent'] != true && n['reservedBy'] == null && n['commit'] != null) keyOf(n),
    };
    final sendsBefore = l.transactions.where((t) => t.kind == 'send').length;
    // r46c N2-d (CA P3-3): the ids of the send rows held before this send, so
    // the ones it posts can be named (the e2e checks each of them is mined).
    final sendIdsBefore = <String>{
      for (final t in l.transactions)
        if (t.kind == 'send') t.id,
    };
    final progress = SendProgress();
    var proofs = 0;
    int? firstProveMs;
    final clock = Stopwatch()..start();
    progress.onChange = () {
      if (progress.phase == 'prove') {
        firstProveMs ??= clock.elapsedMilliseconds;
        if (progress.total > proofs) proofs = progress.total;
      }
    };
    final result = await submitContinuumSend(
      ledger: l,
      restFrame: id!.address,
      paymentCode: id!.paymentCode,
      startTo: to,
      enteredTo: to,
      nanos: typed,
      spendSeed: hexToBytes(id!.seedHex),
      local: false,
      allowPublicHttp: true,
      publicNode: false,
      publicIpConsent: true,
      progress: progress,
    );
    clock.stop();
    final ms = clock.elapsedMilliseconds;
    final txs = l.transactions.where((t) => t.kind == 'send').length - sendsBefore;
    final proveMs = firstProveMs == null ? 0 : ms - firstProveMs!;
    final inputs = <String>{
      for (final n in l.notes)
        if (n['commit'] != null &&
            (n['spent'] == true || n['reservedBy'] != null) &&
            freeBefore.contains(keyOf(n)))
          keyOf(n),
    }.length;
    final cost = {
      'notesHeld': notesHeld,
      'inputs': inputs,
      'maxInputsPerTx': kMaxInputsPerSend,
      'proofs': proofs,
      'txs': txs,
      'txIds': [
        for (final t in l.transactions)
          if (t.kind == 'send' && !sendIdsBefore.contains(t.id)) t.id,
      ],
      'ms': ms,
      'proveMs': proveMs,
      'perProofMs': proofs > 0 ? proveMs ~/ proofs : null,
    };
    final tx = result.tx;
    if (!result.posted || tx == null) {
      // The copy the user sees is generic; the cause is kept for the record.
      final cause = debugLastContinuumSendError?.toString();
      return {'ok': false, 'posted': false, 'remark': result.remark, 'error': cause, 'cost': cost, 'state': _state()};
    }
    return {'ok': true, 'id': tx.id, 'nanos': _wireOrNull(tx.units), 'cost': cost, 'state': _state()};
  }

  /// A vault withdraw, as the Withdraw button posts it (postReserveWithdraw:
  /// one matured portal per run). Money-flow: posted after the run epoch,
  /// then spent. The slot clock is the wallet's own (vaultWithdrawSlotMs);
  /// a wait is answered with its milliseconds and height, not posted.
  Future<Map<String, dynamic>> _withdraw() async {
    final l = ledger!;
    final posted = await postReserveWithdraw(
      l,
      reserve: reserve,
      dest: _dest,
      payout: _dest,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      spendSeed: hexToBytes(id!.seedHex),
      local: false,
      restFrame: id!.address,
      paymentCode: id!.paymentCode,
      publicIpConsent: true,
    );
    if (posted == null) {
      return {
        'ok': false,
        'posted': false,
        'remark': l.reserveRemark,
        'waitMs': l.reserveWaitMs,
        'waitHeight': l.reserveWaitHeight,
        'nowMs': DateTime.now().millisecondsSinceEpoch,
      };
    }
    return {'ok': true, 'posted': true, 'id': posted.tx.id, 'nanos': _wireOrNull(posted.tx.units)};
  }

  /// The snapshot the GUI keeps for the shewall (main.dart rememberedReserve).
  Map<String, dynamic> _reserveSnap() {
    final p = reserve.portal(_dest);
    return {
      'dest': _dest,
      'staked': p.staked,
      'idle': p.idle,
      'joined': p.joined,
      'vote': p.vote,
      'voteEpoch': p.voteEpoch,
      'claimDue': vaultClaimPlan(ledger!, seed: hexToBytes(id!.seedHex), dest: _dest)?.period,
    };
  }

  void close() {
    _closed = true;
    client?.close();
  }
}
