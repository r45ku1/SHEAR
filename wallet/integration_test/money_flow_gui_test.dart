// Money-flow matrix, GUI leg: the real app shell (ShearWalletApp) on the
// platform the test runs on (Linux desktop under Xvfb, Windows desktop, an
// Android phone), against a live regtest net served by
// node/tests/real_path/fixtures/money_flow_serve.mjs on the pool. The node RPC
// reaches this device through a loopback tunnel (ssh -L, plus adb reverse on
// a phone); nothing here names a host. The test makes no HTTP call through
// the wallet's port: its own reads (/stats, /compactblocks) go to the
// fixture's unrecorded probe port.
//
// Run it in profile (the runners use `flutter drive --profile`): the frame
// gate judges profile and release builds only. A debug build prints
// `FRAME GATE: debug build, not measured` and fails the frame part; the money
// checks still run and report.
//
// Flows, each timed frame by frame (build + raster, FrameTiming):
//   login         a sealed session holding Alice's seed, opened on the real
//                 unlock screen;
//   sync          to the node's tip (0 behind); a Send tapped on the way must
//                 show the waiting copy (kErrHeaderSync / kErrChangePending);
//   follow        idle at the tip while the fixture mines (own-node mode), or
//   light-follow  the same window on a Connect bare follow (bare mode);
//   send          Spendable truth (shown == plannerSelectableNanos ==
//                 sendAllQuote.spendableNanos, units), Send all fills the
//                 amount, send-all + 1 unit shows the levy line, Spendable + 1
//                 unit shows notEnoughSpendableCopy exactly, then a fixed
//                 small send to Bob shows 'sent';
//   receive       the send's change coming back: sealed, the node's fee for
//                 each tx id read from /compactblocks, and Spendable after ==
//                 before - amount - fee, to the unit;
//   vault-lock    Lock π through the Vortex tab (Deposit, Sign);
//   vault-withdraw  EXPECTED-RED: the withdraw slot is wall-clock (C-668).
//
// C-519: every Spendable figure painted from unlock through sync and the
// follow is sampled on every pump. Each must be no figure (a hold-off) or
// the chain-proven value (the planner figure at the node tip, and the
// fixture's aliceSpendable when given); the first figure painted must be it.
//
// Config (--dart-define; no secret on argv: the seed comes from a file):
//   MONEY_FLOW_RPC        node RPC base URL the wallet uses (loopback)
//   MONEY_FLOW_PROBE      node RPC base URL this test's own reads use;
//                         defaults to MONEY_FLOW_RPC
//   MONEY_FLOW_SEED_FILE  file holding Alice's 32-byte seed hex
//   MONEY_FLOW_SEED_DELETE=yes  delete that file once read (phone runner)
//   MONEY_FLOW_BOB        Bob's receive dest (ssa1)
//   MONEY_FLOW_MODE       own-node or bare
//   MONEY_FLOW_SEND_SHE   the fixed send, default 0.1
//   MONEY_FLOW_ALICE_SPENDABLE  the fixture's aliceSpendable (units), optional
//   MONEY_FLOW_FOLLOW_S   seconds of the follow window, default 75
//   MONEY_FLOW_EXPECT_HZ  the refresh rate the runner forced (e.g. 60), optional
//   MONEY_FLOW_CHECKPOINT_B64  base64 of the fixture's checkpoint pin JSON;
//                         required in bare mode (installed before the app
//                         starts, as a release build carries its pin)
//   MONEY_FLOW_MAGIC      the book, default the regtest book
//
// Output: `MONEY_FLOW_CHECK PASS|FAIL <name>` per check, `EXPECTED-RED
// <name>: <reason>` and `PENDING <name>: <reason>` for checks that cannot run
// green yet (never skipped silently), one `MONEY_FLOW_FRAMES <json>` line per
// flow plus a human table, and one `MONEY_FLOW_GUI <json>` line with the
// figures in units (no dest, no seed, only a tx id prefix). The same lines go
// into the driver's response data. The test fails if any hard check failed.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_biometrics.dart';
import 'package:shear_wallet/shear_checkpoint.dart';
import 'package:shear_wallet/shear_eip712.dart' show hexToBytes;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_range_isolate.dart' show debugFlowCryptoOnCaller, rangeOnUiIsolate;
import 'package:shear_wallet/shear_read_sync.dart';
import 'package:shear_wallet/shear_ristretto.dart' show ristrettoNativeLoaded;
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_theme.dart' show shearDarkTheme, shearLightTheme;

const _rpc = String.fromEnvironment('MONEY_FLOW_RPC');
const _probeDefine = String.fromEnvironment('MONEY_FLOW_PROBE');
const _seedFile = String.fromEnvironment('MONEY_FLOW_SEED_FILE');
const _seedDelete = String.fromEnvironment('MONEY_FLOW_SEED_DELETE') == 'yes';
const _bob = String.fromEnvironment('MONEY_FLOW_BOB');
const _mode = String.fromEnvironment('MONEY_FLOW_MODE', defaultValue: 'own-node');
const _sendShe = String.fromEnvironment('MONEY_FLOW_SEND_SHE', defaultValue: '0.1');
const _aliceSpendable = String.fromEnvironment('MONEY_FLOW_ALICE_SPENDABLE');
const _followSeconds = int.fromEnvironment('MONEY_FLOW_FOLLOW_S', defaultValue: 75);
const _expectHz = int.fromEnvironment('MONEY_FLOW_EXPECT_HZ');
const _checkpointB64 = String.fromEnvironment('MONEY_FLOW_CHECKPOINT_B64');
const _magic = String.fromEnvironment('MONEY_FLOW_MAGIC', defaultValue: kRegtestBookMagic);

const _gatePassword = 'money-flow-gate';
const _toLabel = 'To (she1, ssa1, or shear1)';

/// Frame budget: the owner's ruling of 5 Dec 2026 ("no frame over 2x the
/// device's display interval, p99 at or under 1x, none over 100 ms, per-flow
/// table every run. Measure on profile/release builds only, never debug.").
/// A frame's cost is build + raster (FrameTiming). The display interval is
/// 1000 ms / the refresh rate the device reports (60 Hz when it reports
/// none, and the run says so).
class MoneyFlowFrameBudget {
  /// No frame over this many display intervals.
  static const double maxFrameIntervals = 2.0;

  /// The 99th percentile of build + raster at or under this many intervals.
  static const double p99Intervals = 1.0;

  /// No frame over this many milliseconds, whatever the display.
  static const double hardCapMs = 100.0;

  /// The refresh rate used when the display reports none.
  static const double fallbackHz = 60.0;

  /// The gate judges only these builds; debug is never measured.
  static bool get measuredBuild => kProfileMode || kReleaseMode;
}

final _results = <String>[];
final _failures = <String>[];
final _expectedRed = <String>[];
final _pending = <String>[];
final _out = <String>[];

String get _probe => _probeDefine.isEmpty ? _rpc : _probeDefine;

void _say(String line) {
  _out.add(line);
  // ignore: avoid_print
  print(line);
}

void _check(String name, bool ok, [String detail = '']) {
  final line = '${ok ? 'PASS' : 'FAIL'} $name${detail.isEmpty ? '' : ' ($detail)'}';
  _results.add(line);
  if (!ok) _failures.add(line);
  _say('MONEY_FLOW_CHECK $line');
}

/// A named check that may be red until a fix elsewhere lands. Green prints
/// PASS; red prints EXPECTED-RED with the reason and does not fail the run.
void _expectRed(String name, bool ok, String reason, [String detail = '']) {
  if (ok) {
    _check(name, true, detail);
    return;
  }
  final line = '$name: $reason${detail.isEmpty ? '' : ' ($detail)'}';
  _expectedRed.add(line);
  _say('EXPECTED-RED $line');
}

/// A named step that could not run here, with why. Never silent.
void _pendingStep(String name, String reason) {
  _pending.add('$name: $reason');
  _say('PENDING $name: $reason');
}

// ---- Frame timings per flow.

class _FlowFrames {
  _FlowFrames(this.name);
  final String name;
  final costsMs = <double>[];
  // The two halves of each cost, reported beside it (the gate judges the
  // sum): build is the UI isolate's own work, raster the GPU thread's.
  final buildMs = <double>[];
  final rasterMs = <double>[];
  bool ran = false;
}

final _flows = <String, _FlowFrames>{};

/// The ledger's follow steps from the follow window to the send (last 120).
final _followTrace = <String>[];
bool _followTraceOn = false;
DateTime _followT0 = DateTime.now();
// C-705: per flow, per shell build part: [count, sum us, max us].
final _buildParts = <String, Map<String, List<int>>>{};
String? _currentFlow;
double _refreshHz = MoneyFlowFrameBudget.fallbackHz;
bool _refreshFallback = true;

String get _buildMode => kReleaseMode
    ? 'release'
    : kProfileMode
        ? 'profile'
        : 'debug';

void _onTimings(List<FrameTiming> timings) {
  final f = _currentFlow;
  if (f == null) return;
  final into = _flows[f]!;
  for (final t in timings) {
    into.costsMs.add((t.buildDuration + t.rasterDuration).inMicroseconds / 1000.0);
    into.buildMs.add(t.buildDuration.inMicroseconds / 1000.0);
    into.rasterMs.add(t.rasterDuration.inMicroseconds / 1000.0);
  }
}

void _readRefreshRate() {
  try {
    final hz = WidgetsBinding.instance.platformDispatcher.views.first.display.refreshRate;
    if (hz.isFinite && hz > 1) {
      _refreshHz = hz;
      _refreshFallback = false;
    }
  } catch (_) {}
  _say('MONEY_FLOW display refresh ${_refreshHz.toStringAsFixed(1)} Hz'
      '${_refreshFallback ? ' (the display reported none: fell back to ${MoneyFlowFrameBudget.fallbackHz} Hz)' : ''}'
      ' build mode $_buildMode');
  if (_expectHz > 0) {
    _check('display refresh is about the forced $_expectHz Hz', !_refreshFallback && (_refreshHz - _expectHz).abs() <= 2,
        '${_refreshHz.toStringAsFixed(1)} Hz');
  }
}

Future<void> _beginFlow(WidgetTester tester, String name) async {
  await _endFlow(tester);
  _flows.putIfAbsent(name, () => _FlowFrames(name)).ran = true;
  _currentFlow = name;
  // The block rate is timed from the first money step, past the catch-up
  // sync, whose many blocks a second would make it look fast.
  if (name == 'send') _obsFirstBook = null;
}

/// Ends the open flow. The engine hands timings over in batches, so a short
/// settle lets the flow's last frames arrive before the next flow opens.
Future<void> _endFlow(WidgetTester tester) async {
  if (_currentFlow == null) return;
  await _settle(tester, 1200);
  _currentFlow = null;
}

double _p99(List<double> xs) {
  if (xs.isEmpty) return 0;
  final s = [...xs]..sort();
  final i = (s.length * 0.99).ceil() - 1;
  return s[i.clamp(0, s.length - 1)];
}

/// One parseable line and one table row per flow, every run. The gate (a
/// FAIL per flow over budget) judges profile and release builds only.
void _reportFrames(List<String> order) {
  final interval = 1000.0 / _refreshHz;
  final frameCap = [interval * MoneyFlowFrameBudget.maxFrameIntervals, MoneyFlowFrameBudget.hardCapMs]
      .reduce((a, b) => a < b ? a : b);
  final p99Cap = interval * MoneyFlowFrameBudget.p99Intervals;
  final measured = MoneyFlowFrameBudget.measuredBuild;
  final rows = <String>[];
  for (final name in order) {
    final f = _flows[name];
    final ran = f?.ran ?? false;
    final xs = f?.costsMs ?? const <double>[];
    final worst = xs.isEmpty ? 0.0 : xs.reduce((a, b) => a > b ? a : b);
    final p99 = _p99(xs);
    final over = xs.where((x) => x > frameCap).length;
    final bs = f?.buildMs ?? const <double>[];
    final rs = f?.rasterMs ?? const <double>[];
    double worstOf(List<double> v) => v.isEmpty ? 0.0 : v.reduce((a, b) => a > b ? a : b);
    double r2(double v) => double.parse(v.toStringAsFixed(2));
    _say('MONEY_FLOW_FRAMES ${jsonEncode({
          'flow': name,
          'ran': ran,
          'frames': xs.length,
          'worstMs': double.parse(worst.toStringAsFixed(2)),
          'p99Ms': double.parse(p99.toStringAsFixed(2)),
          'overBudget': over,
          'frameCapMs': double.parse(frameCap.toStringAsFixed(2)),
          'p99CapMs': double.parse(p99Cap.toStringAsFixed(2)),
          'buildP99Ms': r2(_p99(bs)),
          'buildWorstMs': r2(worstOf(bs)),
          'rasterP99Ms': r2(_p99(rs)),
          'rasterWorstMs': r2(worstOf(rs)),
          'refreshHz': _refreshHz,
          'refreshFallback': _refreshFallback,
          'buildMode': _buildMode,
          'platform': Platform.operatingSystem,
        })}');
    rows.add('${name.padRight(15)} ${(ran ? '${xs.length}' : 'not run').padLeft(7)} '
        '${worst.toStringAsFixed(1).padLeft(9)} ${p99.toStringAsFixed(1).padLeft(8)} ${'$over'.padLeft(11)}');
    if (!ran || !measured) continue;
    if (xs.isEmpty) {
      _check('frames $name: timings recorded', false, 'no FrameTiming reported for this flow');
      continue;
    }
    _check('frames $name: within budget', over == 0 && p99 <= p99Cap,
        '$over over ${frameCap.toStringAsFixed(1)} ms, p99 ${p99.toStringAsFixed(1)} ms (cap ${p99Cap.toStringAsFixed(1)})');
  }
  _say('MONEY_FLOW frame table (build + raster, ms; budget: owner ruling 5 Dec; build $_buildMode)');
  _say('flow             frames  worst ms   p99 ms  over-budget');
  for (final r in rows) {
    _say(r);
  }
  if (!measured) {
    _say('FRAME GATE: debug build, not measured');
    _check('frames: the gate ran on a profile or release build', false, 'debug build');
  }
}

// ---- Spendable as painted (C-519).

/// Placeholders a hold-off may show instead of a figure.
final _holdOffTexts = <String>{kSpendableSyncing, kSpendableNotSyncing, kSheUnknown, '<missing>', ''};

class _Paint {
  _Paint(this.phase, this.text, this.units);
  final String phase;
  final String text;
  final BigInt? units;
}

final _paints = <_Paint>[];
String? _samplePhase;
WidgetTester? _sampleTester;

/// Called after every pump: notes the Spendable text whenever it changes.
void _sample() {
  final phase = _samplePhase;
  final tester = _sampleTester;
  if (phase == null || tester == null) return;
  if (!_has(find.byKey(const Key('continuum-spendable'), skipOffstage: false))) return;
  final text = _textOf(tester, 'continuum-spendable');
  if (_paints.isNotEmpty && _paints.last.text == text && _paints.last.phase == phase) return;
  _paints.add(_Paint(phase, text, _unitsOfFigure(text)));
}

bool _has(Finder f) => f.evaluate().isNotEmpty;

// ---- Every wallet line as painted (owner, 6 Dec 2026: a full observational
// run, the same on every platform, so a figure bug seen on one is caught on
// all). After every pump the Continuum lines (Spendable, Unconfirmed,
// Pending, In Reserve) and the pending rows (kind, height, confirmations,
// units) are read; a change is one `MONEY_FLOW_OBS <json>` record. No dest,
// no tx id: the records compare across platforms height by height
// (tool/compare_money_flow_obs.dart).

ShearLedger? _obsLedger;
ShearIdentity? _obsIdent;
final _obs = <String>[];
String _obsLast = '';
final _obsT0 = DateTime.now();
// Anchoring (owner card, 6 Dec 2026): faults seen live, checked at the end.
// A coin coming in past its confirmations must read "Anchoring ... n blocks"
// on its row, and its row may leave only on the paint that moves Spendable.
final _obsAnchorFaults = <String>[];
Map<String, int> _obsPrevIncoming = {};
// The first book height the trace saw and when: the block rate the settle
// wait is sized from.
int? _obsFirstBook;
DateTime? _obsFirstAt;
String? _obsPrevSpendable;

String? _lineOrNull(WidgetTester tester, String key) =>
    _has(find.byKey(Key(key), skipOffstage: false)) ? _textOf(tester, key) : null;

void _observe() {
  final ledger = _obsLedger;
  final ident = _obsIdent;
  final tester = _sampleTester;
  if (ledger == null || ident == null || tester == null) return;
  final state = _state(tester);
  final pendingRows = ledger.pendingTxs(ident.address);
  final rows = [
    for (final t in pendingRows)
      '${t.kind}@${t.height ?? 0}:${ledger.confirmationsOf(t.height ?? 0)}:${t.units ?? '?'}'
          '${ledger.anchoringBlocksLeft(t.height ?? 0) == null ? '' : ':anchoring${ledger.anchoringBlocksLeft(t.height ?? 0)}'}',
  ];
  final spendable = _lineOrNull(tester, 'continuum-spendable');
  final onContinuum = kTabs[state.tab] == 'Continuum';
  final incoming = <String, int>{
    for (final t in pendingRows)
      if (kIncomingTxKinds.contains(t.kind) && !ledger.isOutgoingTx(ident.address, t) && (t.height ?? 0) >= 1)
        '${t.kind}@${t.height}:${t.units}': ledger.confirmationsOf(t.height!),
  };
  if (onContinuum) {
    for (final t in pendingRows) {
      final h = t.height ?? 0;
      if (!incoming.containsKey('${t.kind}@$h:${t.units}')) continue;
      if (ledger.confirmationsOf(h) < ShearLedger.spendableConfirmations) continue;
      // A row the list has not built (scrolled away) is not read.
      if (!_has(find.byKey(ValueKey('pending-row-${t.id}'), skipOffstage: false))) continue;
      final left = ledger.anchoringBlocksLeft(h);
      final painted = _has(find.byKey(ValueKey('anchoring-row-${t.id}'), skipOffstage: false))
          ? tester.widget<Text>(find.byKey(ValueKey('anchoring-row-${t.id}'), skipOffstage: false)).data
          : null;
      if (left == null || painted == null || !painted.endsWith('· $left ${left == 1 ? 'block' : 'blocks'}')) {
        _obsAnchorFaults.add('book ${ledger.bookTip}: ${t.kind}@$h left $left painted "$painted"');
      }
    }
    // A row 9 or more deep that leaves the list is a coin turning Spendable:
    // the same paint must move the Spendable line.
    for (final e in _obsPrevIncoming.entries) {
      if (incoming.containsKey(e.key) || e.value < ShearLedger.spendableConfirmations) continue;
      if (spendable == _obsPrevSpendable) {
        _obsAnchorFaults.add('book ${ledger.bookTip}: ${e.key} left the list with Spendable unmoved ("$spendable")');
      }
    }
    _obsPrevIncoming = incoming;
    _obsPrevSpendable = spendable;
  } else {
    // Off the Continuum no row is painted: the same-paint rule starts again
    // on the next Continuum paint.
    _obsPrevIncoming = {};
  }
  if (_obsFirstBook == null && ledger.bookTip >= 1) {
    _obsFirstBook = ledger.bookTip;
    _obsFirstAt = DateTime.now();
  }
  final rec = <String, Object?>{
    'tab': kTabs[state.tab],
    'book': ledger.bookTip,
    'scan': ledger.bodyScanTo,
    'spendable': spendable,
    'unconfirmed': _lineOrNull(tester, 'continuum-unconfirmed'),
    'anchoring': _lineOrNull(tester, 'continuum-anchoring'),
    'pending': _lineOrNull(tester, 'continuum-pending-change'),
    'reserve': _lineOrNull(tester, 'continuum-in-reserve'),
    'rows': rows,
  };
  final key = jsonEncode(rec);
  if (key == _obsLast) return;
  _obsLast = key;
  final line = jsonEncode({'ms': DateTime.now().difference(_obsT0).inMilliseconds, 'flow': _currentFlow ?? '-', ...rec});
  _obs.add(line);
  // Printed as it happens, so a run stopped part way still has its trace.
  _say('MONEY_FLOW_OBS $line');
}

Future<void> _pump(WidgetTester tester, Duration d) async {
  await tester.pump(d);
  _sample();
  _observe();
}

/// After the money steps: idle on Continuum until every coin this run moved
/// is past its depth (Spendable confirmations plus the anchor's 7 blocks),
/// then nothing may be left on the Unconfirmed or Pending lines, no pending
/// row may be past its confirmations, and Spendable is the planner figure.
/// (Owner, 6 Dec 2026, watching the Windows run: after the confirmations the
/// whole sum stayed on the Unconfirmed line and never reached Spendable.)
Future<void> _settleChecks(WidgetTester tester, ShearLedger ledger, ShearIdentity ident) async {
  await _beginFlow(tester, 'settle');
  await _goTab(tester, 'Continuum');
  final from = ledger.bookTip;
  final want = from + ShearLedger.spendableConfirmations + 8;
  // The wait is the blocks needed at the block rate this run has seen, twice
  // over (the 6 Dec Windows run gave up at 8 min with a 30 s fixture block:
  // 17 blocks take 8.5 min). The check is unchanged: the book must get there.
  final seen = _obsFirstBook == null ? 0 : ledger.bookTip - _obsFirstBook!;
  final perBlockMs = seen >= 3 ? DateTime.now().difference(_obsFirstAt!).inMilliseconds ~/ seen : kTargetBlockIntervalMs;
  final within = Duration(milliseconds: 2 * (want - from) * perBlockMs + 60000);
  _say('MONEY_FLOW settle: waiting up to ${within.inSeconds} s for book $want (${perBlockMs ~/ 1000} s a block seen)');
  final reached = await _waitUntil(tester, () => ledger.bookTip >= want && ledger.bodyScanTo >= want,
      within: within, stepMs: 500);
  await _settle(tester, 3000);
  _check('settle: the book moved past every coin\'s depth', reached,
      'from $from want $want book ${ledger.bookTip} scan ${ledger.bodyScanTo}');
  final unconfirmed = _lineOrNull(tester, 'continuum-unconfirmed');
  _check('settle: nothing confirmed is left on the Unconfirmed line', unconfirmed == null, 'shown "$unconfirmed"');
  final pending = _lineOrNull(tester, 'continuum-pending-change');
  _check('settle: nothing confirmed is left on the Pending line', pending == null, 'shown "$pending"');
  final anchoring = _lineOrNull(tester, 'continuum-anchoring');
  _check('settle: every coin is anchored, so the Anchoring line is gone', anchoring == null, 'shown "$anchoring"');
  _check('trace: a coin past its confirmations read Anchoring with the exact blocks left, and its row left only on the paint that moved Spendable',
      _obsAnchorFaults.isEmpty, '${_obsAnchorFaults.length} fault(s): ${_obsAnchorFaults.take(4).join(' | ')}');
  final deep = [
    for (final t in ledger.pendingTxs(ident.address))
      if (ledger.confirmationsOf(t.height ?? 0) >= ShearLedger.continuumConfirmations)
        '${t.kind}@${t.height}:${ledger.confirmationsOf(t.height ?? 0)}',
  ];
  _check('settle: no pending row is past its confirmations', deep.isEmpty, deep.take(4).join(' '));
  final shown = _unitsOfFigure(_spendableText(tester));
  final planner = ledger.plannerSelectableNanos(ident.address, paymentCode: ident.paymentCode);
  _check('settle: Spendable shown is the planner figure', shown == planner, 'shown $shown planner $planner');
}

Future<void> _settle(WidgetTester tester, [int ms = 600]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await _pump(tester, const Duration(milliseconds: 50));
  }
}

Future<bool> _waitUntil(WidgetTester tester, bool Function() ok, {required Duration within, int stepMs = 200}) async {
  final end = DateTime.now().add(within);
  while (DateTime.now().isBefore(end)) {
    if (ok()) return true;
    await _pump(tester, Duration(milliseconds: stepMs));
  }
  return ok();
}

ShearWalletAppState _state(WidgetTester tester) => tester.state<ShearWalletAppState>(find.byType(ShearWalletApp));

Future<void> _goTab(WidgetTester tester, String label) async {
  await tester.tap(find.byType(NavigationDestination).at(kTabs.indexOf(label)));
  await _settle(tester);
}

String _textOf(WidgetTester tester, String key) {
  final f = find.byKey(Key(key), skipOffstage: false);
  if (!_has(f)) return '<missing>';
  final w = tester.widget(f.first);
  if (w is Text) return w.data ?? w.textSpan?.toPlainText() ?? '';
  // RichText, not Text: SheText (every SHE figure and line, C-590) renders
  // no Text widget, so a Text search read the Send-all line as '' (6 Dec).
  // Every Text ends in one RichText, so this reads both.
  return tester
      .widgetList<RichText>(find.descendant(of: f.first, matching: find.byType(RichText), skipOffstage: false))
      .map((r) => r.text.toPlainText(includePlaceholders: false))
      .join(' ');
}

/// Types [text] into [f] (a tap focuses it first, as a user does).
Future<void> _type(WidgetTester tester, Finder f, String text, String what) async {
  await tester.ensureVisible(f);
  await _settle(tester, 200);
  final edit = find.descendant(of: f, matching: find.byType(EditableText), matchRoot: true).first;
  String now() => tester.widget<EditableText>(edit).controller.text;
  for (var attempt = 0; attempt < 2 && now() != text; attempt++) {
    await tester.tap(f);
    await _settle(tester, 200);
    await tester.enterText(f, text);
    await _settle(tester, 300);
  }
  if (now() != text) _check('typed into $what', false, 'length ${now().length}');
}

Finder get _toField =>
    find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == _toLabel, skipOffstage: false);

Finder get _amountField => find.byKey(const Key('flow-amount'), skipOffstage: false);

/// Taps Send and waits until the send is over; returns the advisory line.
Future<String> _tapSend(WidgetTester tester, {Duration within = const Duration(minutes: 2)}) async {
  final send = find.byKey(const Key('flow-send'), skipOffstage: false);
  await tester.ensureVisible(send);
  await _settle(tester, 200);
  await tester.tap(send);
  await _settle(tester, 500);
  await _waitUntil(tester, () => !_state(tester).debugFlowSending, within: within, stepMs: 250);
  await _settle(tester, 500);
  return _textOf(tester, 'flow-send-advisory');
}

/// Exact units of a figure text (a decimal followed by ' SHE'), or null when
/// it names no figure.
BigInt? _unitsOfFigure(String shown) {
  if (!shown.endsWith(' SHE')) return null;
  final raw = parseSheDecimalToNanos(shown.substring(0, shown.length - 4).trim());
  return raw == null ? null : BigInt.tryParse(raw);
}

String _spendableText(WidgetTester tester) => _textOf(tester, 'continuum-spendable');

/// One GET on the probe URL, JSON decoded. The test's own reads, not the wallet's.
Future<Object?> _getJson(String path) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await http.getUrl(Uri.parse('$_probe$path')).timeout(const Duration(seconds: 15));
    final res = await req.close().timeout(const Duration(seconds: 30));
    final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode} on ${Uri.parse(path).path}');
    return jsonDecode(body);
  } finally {
    http.close(force: true);
  }
}

Future<int> _nodeHeight() async {
  final body = await _getJson('/stats');
  return body is Map ? (body['height'] as num?)?.toInt() ?? 0 : 0;
}

Future<int> _nodeHeightOrZero() async {
  try {
    return await _nodeHeight();
  } catch (_) {
    return 0;
  }
}

/// The fee the node reports for each of [ids] once sealed, searching heights
/// [from]..tip. Returns id -> (fee units, height); missing ids are absent.
Future<Map<String, ({BigInt fee, int height})>> _sealedFees(Set<String> ids, int from) async {
  final out = <String, ({BigInt fee, int height})>{};
  final tip = await _nodeHeight();
  for (var h = from; h <= tip; h += 64) {
    final to = h + 63 < tip ? h + 63 : tip;
    final body = await _getJson('/compactblocks?from=$h&to=$to');
    final blocks = body is Map && body['blocks'] is List ? body['blocks'] as List : const [];
    for (final b in blocks) {
      if (b is! Map) continue;
      for (final tx in (b['txs'] as List?) ?? const []) {
        if (tx is! Map) continue;
        final id = '${tx['id'] ?? ''}';
        if (!ids.contains(id)) continue;
        final fee = BigInt.tryParse('${tx['fee'] ?? ''}');
        if (fee != null) out[id] = (fee: fee, height: (b['height'] as num).toInt());
      }
    }
  }
  return out;
}

/// The waiting line: kErrHeaderSync, or a checkpoint-pending line that starts
/// with it and a colon (kErrCheckpointPending, kErrSpendGenesis), or
/// kErrChangePending.
bool _isWaitingCopy(String s) =>
    s == kErrChangePending || s == kErrHeaderSync || s.startsWith('$kErrHeaderSync: ');

bool _namesShortfallOrFigure(String s) =>
    s.toLowerCase().contains('insufficient') || s.contains('Not enough') || RegExp(r'\d+(\.\d+)?\s*SHE').hasMatch(s);

Future<String> _readSeed() async {
  if (_seedFile.isEmpty) throw StateError('MONEY_FLOW_SEED_FILE is not set');
  final f = File(_seedFile);
  // The phone runner writes the file after the app is installed: wait for it.
  final end = DateTime.now().add(const Duration(minutes: 3));
  while (!f.existsSync() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  final hex = f.readAsStringSync().trim().toLowerCase();
  if (_seedDelete) {
    try {
      f.deleteSync();
    } catch (_) {}
  }
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) {
    throw const FormatException('the seed file does not hold a 32-byte hex seed');
  }
  return hex;
}

/// C-519 checks over the figures painted in [phases]: the first figure is
/// [proven], every figure is a hold-off or [proven], nothing else is shown.
void _checkPaints(Set<String> phases, BigInt? proven, String label) {
  final seen = _paints.where((p) => phases.contains(p.phase)).toList();
  final figures = seen.where((p) => p.units != null).toList();
  final strange = seen.where((p) => p.units == null && !_holdOffTexts.contains(p.text)).map((p) => p.text).toSet();
  _check('$label: only hold-offs or figures are painted', strange.isEmpty, strange.take(3).join(' | '));
  if (proven == null) {
    _check('$label: no figure painted while nothing is proven', figures.isEmpty,
        '${figures.length} figure(s), first ${figures.isEmpty ? '-' : figures.first.units}');
    return;
  }
  final wrong = figures.where((p) => p.units != proven).map((p) => '${p.units}').toSet();
  _check('$label: the first figure painted is the proven value', figures.isNotEmpty && figures.first.units == proven,
      'first ${figures.isEmpty ? '-' : figures.first.units} proven $proven');
  _check('$label: every figure painted is the proven value', wrong.isEmpty,
      '${figures.length} paints, wrong ${wrong.take(3).join(',')}');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The integration binding leaves registerTestTextInput false
  // (integration_test.dart), so on a device tester.enterText reached no
  // text-input client and the unlock field stayed empty (phone run, 5 Dec).
  // Register the test text input once for the whole run.
  binding.testTextInput.register();

  testWidgets('money flow, GUI leg: login, sync, follow, send, receive, vault; frames and Spendable truth',
      (tester) async {
    _say('MONEY_FLOW platform=${Platform.operatingSystem} mode=$_mode build=$_buildMode');
    expect(_mode == 'own-node' || _mode == 'bare', isTrue, reason: 'MONEY_FLOW_MODE is own-node or bare');
    expect(_rpc.startsWith('http://127.0.0.1:'), isTrue, reason: 'MONEY_FLOW_RPC is a loopback tunnel URL');
    expect(_bob.startsWith('ssa1'), isTrue, reason: 'MONEY_FLOW_BOB is an ssa1 dest');
    final amount = BigInt.parse(parseSheDecimalToNanos(_sendShe) ?? '0');
    expect(amount > BigInt.zero, isTrue, reason: 'MONEY_FLOW_SEND_SHE is a positive SHE amount');
    final fixtureFigure = _aliceSpendable.isEmpty ? null : BigInt.tryParse(_aliceSpendable);
    _readRefreshRate();
    // Every pack ships libsodium beside the app. Without it ristretto runs in
    // pure Dart and each scan isolate rebuilds the base-point table (~7 s), so
    // the wallet falls behind its tip after every block.
    _check('libsodium ristretto is loaded (not the pure-Dart field)', ristrettoNativeLoaded(),
        'platform ${Platform.operatingSystem}');
    final followName = _mode == 'bare' ? 'light-follow' : 'follow';
    final order = ['login', 'sync', followName, 'send', 'receive', 'vault-lock', 'vault-withdraw'];
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _sampleTester = tester;

    // ---- A sealed session holding Alice's seed, pointed at the node.
    final dir = Directory.systemTemp.createTempSync('shear-money-flow-');
    final store = File('${dir.path}/session.json');
    final ident = createIdentity(hexToBytes(await _readSeed()));
    final sealer = ShearSession(store: store)..identity = ident;
    if (_mode == 'own-node') {
      // Connect bare with an own node on loopback: no public-node consent asked.
      sealer.ownNodeUrl = _rpc;
      sealer.publicNodeChoiceMade = true;
    } else {
      // Connect bare to a remote node, consented once (design 5.7).
      sealer.publicNodeConsent = true;
      sealer.publicNodeChoiceMade = true;
      sealer.remoteWarningAck = true;
    }
    await sealer.setPassword(_gatePassword);

    // The read seeds are the tunnel only: no public seed is ever dialled.
    final ShearPoolClient client = _mode == 'own-node'
        ? (ShearPoolClient(userUrl: _rpc)..useOwnNode(_rpc))
        : ShearPoolClient(sync: ShearReadSync(seeds: const <String>[], userUrl: _rpc));
    final ledger = ShearLedger(pool: client)..bookMagic = _magic;
    // Background merges would move notes and pay fees between the figures
    // compared below (the R27 harness turns them off the same way).
    ledger.autoConsolidate = false;
    // Bare mode: the pin a release build carries for its book, here built by
    // the fixture from its own chain (node/tests/support/wallet_pin.mjs).
    // Own-node mode carries none: the pin-less walk of the regtest book.
    if (_mode == 'bare') {
      CheckpointPin? pin;
      var why = _checkpointB64.isEmpty ? 'not set' : 'not base64 of a JSON object';
      try {
        final j = Map<String, dynamic>.from(jsonDecode(utf8.decode(base64.decode(_checkpointB64.trim()))) as Map);
        pin = checkpointPinFromJson(j);
        // The wallet's well-formed rule includes the consensus ASERT anchor
        // (kConsensusAnchorBits): name it when that is what refused the pin.
        if (pin == null) {
          why = 'not well formed (checkpointPinWellFormed): anchorBits ${j['anchorBits']} '
              '(wallet wants $kConsensusAnchorBits), height ${j['height']}, bits ${j['bits']}';
        }
      } catch (_) {
        pin = null;
      }
      _check('bare: the fixture checkpoint pin parses (MONEY_FLOW_CHECKPOINT_B64)', pin != null,
          pin == null ? why : 'height ${pin.height}');
      if (pin == null) fail('bare mode needs MONEY_FLOW_CHECKPOINT_B64: ${_failures.join('; ')}');
      ledger.installCheckpoint(pin);
      _say('MONEY_FLOW checkpoint pin installed at height ${pin.height}');
    } else if (_checkpointB64.isNotEmpty) {
      _say('MONEY_FLOW NOTE own-node mode ignores MONEY_FLOW_CHECKPOINT_B64 (the pin-less walk)');
    }
    final session = ShearSession(store: store);
    _obsLedger = ledger;
    _obsIdent = ident;
    // C-705: one sink for the whole run. Shell build parts (gui.build.*) are
    // summed per flow; follow steps go to the follow trace while it is on.
    debugFollowStepSink = (step, micros, more) {
      if (step.startsWith('gui.build.')) {
        final f = _currentFlow;
        if (f == null) return;
        final parts = _buildParts.putIfAbsent(f, () => {});
        final p = parts.putIfAbsent(step.substring('gui.build.'.length), () => [0, 0, 0]);
        p[0]++;
        p[1] += micros;
        if (micros > p[2]) p[2] = micros;
        return;
      }
      if (!_followTraceOn) return;
      _followTrace.add('+${DateTime.now().difference(_followT0).inMilliseconds}ms $step ${micros ~/ 1000}ms '
          'book ${ledger.bookTip} scan ${ledger.bodyScanTo} sealed ${ledger.sealedHeight}'
          '${more.isEmpty ? '' : ' ${jsonEncode(more)}'}');
      if (_followTrace.length > 120) _followTrace.removeAt(0);
    };
    final summary = <String, Object?>{'platform': Platform.operatingSystem, 'mode': _mode, 'build': _buildMode};

    Future<void> finish() async {
      await _endFlow(tester);
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      _obsLedger = null;
      debugFollowStepSink = null;
      for (final name in order) {
        final parts = _buildParts[name];
        if (parts == null) continue;
        // The UI thread's whole frame time in this flow, beside the parts:
        // what the parts leave out is layout and paint.
        final ui = _flows[name]?.buildMs ?? const <double>[];
        _say('MONEY_FLOW_BUILD_PARTS ${jsonEncode({
              'flow': name,
              'uiFrames': ui.length,
              'uiSumMs': ui.fold<double>(0, (s, v) => s + v).round(),
              'parts': {
                for (final e in parts.entries)
                  e.key: {'n': e.value[0], 'sumMs': e.value[1] ~/ 1000, 'avgUs': e.value[1] ~/ e.value[0], 'maxUs': e.value[2]},
              },
            })}');
      }
      _reportFrames(order);
      final passed = _results.where((r) => r.startsWith('PASS')).length;
      summary
        ..['pass'] = passed
        ..['fail'] = _failures.length
        ..['expectedRed'] = _expectedRed.length
        ..['pending'] = _pending.length;
      _say('MONEY_FLOW_GUI ${jsonEncode(summary)}');
      // The driver writes these to its response data (profile runs on a
      // device may not forward the app's print lines).
      binding.reportData = <String, dynamic>{...?binding.reportData, 'money_flow': _out};
    }

    // ---- login.
    await _beginFlow(tester, 'login');
    _samplePhase = 'login';
    await tester.pumpWidget(ShearWalletApp(session: session, ledger: ledger, biometrics: const NoBiometrics()));
    final unlockShown = await _waitUntil(tester, () => _has(find.text('Unlock')), within: const Duration(seconds: 60));
    _check('login: the unlock screen is shown', unlockShown);
    await _type(tester, find.byType(TextField).first, _gatePassword, 'the unlock field');
    await tester.tap(find.text('Unlock'));
    final shell =
        await _waitUntil(tester, () => _has(find.byType(NavigationBar)), within: const Duration(seconds: 120));
    _check('login: the seed opens the wallet shell', shell);
    _check('login: the opened identity is the seed\'s', session.identity?.address == ident.address);
    if (!shell) {
      await finish();
      fail('the wallet shell never opened: ${_failures.join('; ')}');
    }

    // ---- sync, with a Send tapped before the tip.
    await _beginFlow(tester, 'sync');
    _samplePhase = 'sync';
    final spendEarly = _spendableText(tester);
    await _goTab(tester, 'Flow');
    await _type(tester, _toField, _bob, 'the To field');
    await _type(tester, _amountField, '0.01', 'flow-amount');
    final early = await _tapSend(tester);
    if (_unitsOfFigure(spendEarly) != null) {
      _expectRed('waiting copy before the tip', false,
          'not exercised: the wallet showed a figure before Send was tapped', 'shown "$spendEarly"');
    } else {
      _check('waiting copy before the tip', _isWaitingCopy(early) && !_namesShortfallOrFigure(early),
          'advisory "$early"');
    }
    _check('no tx posted before the tip', early != 'sent', 'advisory "$early"');
    await _type(tester, _amountField, '', 'flow-amount');
    await _goTab(tester, 'Continuum');

    // At the tip: 0 behind a fresh read of the node's height (the fixture
    // mines a block every ~30 s). Both modes, the same check.
    var nodeTip = 0;
    var reached = false;
    final tipBy = DateTime.now().add(const Duration(minutes: 30));
    while (!reached && DateTime.now().isBefore(tipBy)) {
      nodeTip = await _nodeHeightOrZero();
      reached = await _waitUntil(
          tester,
          () =>
              nodeTip > 0 &&
              _unitsOfFigure(_spendableText(tester)) != null &&
              ledger.bookTip >= nodeTip &&
              ledger.bodyScanTo >= nodeTip,
          within: const Duration(seconds: 5),
          stepMs: 250);
    }
    final behind = nodeTip - (ledger.bookTip < ledger.bodyScanTo ? ledger.bookTip : ledger.bodyScanTo);
    summary['nodeTip'] = nodeTip;
    // Every reason the wallet holds, so a stall names its cause (6 Dec: a
    // refused prover library stalled the body scan with none of this shown).
    final why = [
      if (ledger.headerSyncError.isNotEmpty) ', header sync: ${ledger.headerSyncError}',
      if (ledger.bodyScanError.isNotEmpty) ', body scan: ${ledger.bodyScanError}',
      ', book ${ledger.bookTip} scan ${ledger.bodyScanTo}',
      ', Spendable shows "${_spendableText(tester)}"',
    ].join();
    _check('wallet at the node tip (0 behind)', reached && behind <= 0, 'node $nodeTip behind $behind$why');
    // The proven value: what the planner selects at the node tip.
    final proven = reached ? ledger.plannerSelectableNanos(ident.address, paymentCode: ident.paymentCode) : null;
    summary['proven'] = proven?.toString();
    if (proven != null && fixtureFigure != null) {
      _check('the proven value is the fixture\'s aliceSpendable', proven == fixtureFigure,
          'planner $proven fixture $fixtureFigure');
    }

    // ---- follow / light-follow: idle at the tip while blocks arrive.
    await _beginFlow(tester, followName);
    _samplePhase = 'follow';
    await _goTab(tester, 'Continuum');
    await _settle(tester, _followSeconds * 1000);
    if (reached) {
      final h = await _nodeHeightOrZero();
      await _waitUntil(tester, () => ledger.bookTip >= h && ledger.bodyScanTo >= h,
          within: const Duration(seconds: 30), stepMs: 250);
      _check('$followName: still at the node tip after the window', h > 0 && ledger.bookTip >= h && ledger.bodyScanTo >= h,
          'node $h book ${ledger.bookTip} scan ${ledger.bodyScanTo}');
    }
    _samplePhase = null;
    // From here to the send, the ledger's follow steps (with the book and
    // scan heights at each) are kept, and printed if the send is refused.
    _followT0 = DateTime.now();
    _followTraceOn = true;
    _checkPaints({'login', 'sync', 'follow'}, proven, 'Spendable (C-519) from unlock through the follow');
    if (reached) await _buildProbe(tester, ledger, ident);

    if (reached) {
      await _moneySteps(tester, ledger, ident, amount, summary);
      await _settleChecks(tester, ledger, ident);
    } else {
      for (final step in ['send', 'receive', 'vault-lock']) {
        _expectRed(step, false, 'not run: the wallet never reached the tip');
      }
    }
    await _endFlow(tester);
    _expectRed('vault-withdraw', false,
        'the withdraw slot is wall-clock (C-668): it opens at the next reserve-epoch close, which mining regtest '
            'blocks does not reach');

    await finish();
    await tester.pumpWidget(const SizedBox());
    await _settle(tester, 500);
    _sampleTester = null;
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
    expect(_failures, isEmpty, reason: _failures.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 150)));
}

/// What one shell build costs at the tip, and which ledger reads it makes
/// cost the most (6 Dec: build p99 77-95 ms on a phone, 8 shell builds a
/// second). Each read is timed alone (median of 7, microseconds); then the
/// Continuum and Flow tabs are rebuilt 24 times each with no ledger change,
/// and the frames' build times are reported. A diagnostic: the frame gate
/// judges the flows, never these lines.
Future<void> _buildProbe(WidgetTester tester, ShearLedger ledger, ShearIdentity ident) async {
  int medianMicros(void Function() f) {
    final xs = <int>[];
    for (var i = 0; i < 7; i++) {
      final sw = Stopwatch()..start();
      f();
      xs.add(sw.elapsedMicroseconds);
    }
    xs.sort();
    return xs[xs.length ~/ 2];
  }

  final a = ident.address;
  final code = ident.paymentCode;
  final full0 = debugSpendableFullRuns;
  final reads = <String, int>{
    'spendableOwnedNanos': medianMicros(() => ledger.spendableOwnedNanos(a, paymentCode: code)),
    'spendableFigureReady': medianMicros(() => ledger.spendableFigureReady(a, paymentCode: code)),
    'unconfirmedIncomingSum': medianMicros(() => ledger.unconfirmedIncomingSum(a, paymentCode: code)),
    'unminedChangeNanos': medianMicros(() => ledger.unminedChangeNanos(a, paymentCode: code)),
    'pendingTxs': medianMicros(() => ledger.pendingTxs(a)),
    'path1Observation': medianMicros(ledger.path1Observation),
    'plannerSelectableNanos': medianMicros(() => ledger.plannerSelectableNanos(a, paymentCode: code)),
    'shearLightTheme+shearDarkTheme': medianMicros(() {
      shearLightTheme();
      shearDarkTheme();
    }),
  };
  final themeEqual = shearLightTheme() == shearLightTheme();
  final tabs = <String, Map<String, double>>{};
  final timeline = <String, List<Map<String, Object>>>{};
  for (final tab in ['Continuum', 'Flow']) {
    await _goTab(tester, tab);
    final name = 'probe-${tab.toLowerCase()}';
    await _beginFlow(tester, name);
    final state = _state(tester);
    // Every widget build, layout and paint as a timeline block, collected in
    // this process (profile builds keep these hooks; release does not).
    debugProfileBuildsEnabled = true;
    debugProfileLayoutsEnabled = true;
    debugProfilePaintsEnabled = true;
    FlutterTimeline.debugCollectionEnabled = true;
    FlutterTimeline.debugReset();
    for (var i = 0; i < 24; i++) {
      // ignore: invalid_use_of_protected_member
      state.setState(() {});
      await _pump(tester, const Duration(milliseconds: 40));
    }
    final agg = FlutterTimeline.debugCollect();
    FlutterTimeline.debugCollectionEnabled = false;
    debugProfileBuildsEnabled = false;
    debugProfileLayoutsEnabled = false;
    debugProfilePaintsEnabled = false;
    await _endFlow(tester);
    final blocks = [...agg.aggregatedBlocks]..sort((x, y) => y.duration.compareTo(x.duration));
    // The frame phases first (each is one block per frame, not nested in
    // another phase), then the heaviest named blocks (inclusive).
    const phases = {
      'BUILD', 'LAYOUT', 'UPDATING COMPOSITING BITS', 'PAINT', 'COMPOSITING', 'SEMANTICS', 'FINALIZE TREE',
    };
    timeline[tab] = [
      for (final b in blocks)
        if (phases.contains(b.name)) {'phase': b.name, 'ms': double.parse(b.duration.toStringAsFixed(2)), 'count': b.count},
      for (final b in blocks.take(30)) {'name': b.name, 'ms': double.parse(b.duration.toStringAsFixed(2)), 'count': b.count},
    ];
    final bs = [..._flows[name]!.buildMs]..sort();
    double at(double q) => bs.isEmpty ? 0 : bs[((bs.length * q).ceil() - 1).clamp(0, bs.length - 1)];
    tabs[tab] = {'frames': bs.length.toDouble(), 'buildP50Ms': at(0.5), 'buildP99Ms': at(0.99)};
  }
  for (final e in timeline.entries) {
    _say('MONEY_FLOW_BUILD_TIMELINE ${e.key} ${jsonEncode(e.value)}');
  }
  await _goTab(tester, 'Continuum');
  _say('MONEY_FLOW_BUILD_PROBE ${jsonEncode({
        'readsMicros': reads,
        'tabs': tabs,
        'notes': ledger.notes.length,
        'themeEqual': themeEqual,
        'semanticsEnabled': SemanticsBinding.instance.semanticsEnabled,
        'fullSpendableRunsDuringProbe': debugSpendableFullRuns - full0,
      })}');
}

Future<void> _moneySteps(
  WidgetTester tester,
  ShearLedger ledger,
  ShearIdentity ident,
  BigInt amount,
  Map<String, Object?> summary,
) async {
  // ---- send: Spendable truth first.
  await _beginFlow(tester, 'send');
  await _goTab(tester, 'Continuum');
  final shownText = _spendableText(tester);
  final shown = _unitsOfFigure(shownText);
  final planner = ledger.plannerSelectableNanos(ident.address, paymentCode: ident.paymentCode);
  final quote = await ledger.sendAllQuote(ident.address, paymentCode: ident.paymentCode);
  _check('Spendable truth: shown == planner selectable == send-all spendable',
      shown != null && quote != null && shown == planner && planner == quote.spendableNanos,
      'shown $shown planner $planner quote ${quote?.spendableNanos}');
  summary['spendableBefore'] = shown?.toString();
  if (shown == null || quote == null) {
    _check('a send-all quote exists for a funded wallet', false, 'shown "$shownText"');
    return;
  }
  summary['sendAllPay'] = quote.payNanos.toString();
  summary['sendAllFee'] = quote.feeNanos.toString();
  _check('send all: pay + fee + rest == Spendable', quote.payNanos + quote.feeNanos + quote.restNanos == shown,
      'pay ${quote.payNanos} fee ${quote.feeNanos} rest ${quote.restNanos}');

  // Send all fills flow-amount with the quote's pay.
  await _goTab(tester, 'Flow');
  await _type(tester, _amountField, '', 'flow-amount');
  final sendAll = find.byKey(const Key('flow-send-all'), skipOffstage: false);
  final line = await _waitUntil(tester, () => _has(sendAll), within: const Duration(seconds: 60));
  _check('Send all line shown', line);
  if (line) {
    _check('Send all line names the quote', _textOf(tester, 'flow-send-all') == sendAllLine(quote.payNanos),
        _textOf(tester, 'flow-send-all'));
    await tester.ensureVisible(sendAll);
    await tester.tap(sendAll);
    await _settle(tester);
    final filled = _state(tester).flowAmt.text;
    _check('Send all fills flow-amount with sheText(pay)', filled == sheText(quote.payNanos),
        'field "$filled" want "${sheText(quote.payNanos)}"');
  }
  final txsBefore = ledger.transactions.map((t) => t.id).toSet();

  // Within Spendable, above send-all: the fee shortfall copy.
  final overSendAll = quote.payNanos + BigInt.one;
  if (overSendAll <= shown) {
    await _type(tester, _amountField, sheText(overSendAll), 'flow-amount');
    final got = await _tapSend(tester);
    // C-706a: the levy line names what the send needs, the levy, the most.
    final want = 'Not enough Spendable to pay the levy. This send needs ${sheText(overSendAll + quote.feeNanos)} SHE '
        '(levy ${sheText(quote.feeNanos)} SHE). The most you can send is ${sheText(quote.payNanos)} SHE.';
    _check('send-all + 1 unit shows the levy line (C-706a)', got == want, 'advisory "$got" want "$want"');
  } else {
    _check('send-all + 1 unit is within Spendable (fee >= 1 unit)', false, 'pay ${quote.payNanos} shown $shown');
  }

  // Above Spendable: the exact over-Spendable copy.
  await _type(tester, _amountField, sheText(shown + BigInt.one), 'flow-amount');
  final over = await _tapSend(tester);
  final want = notEnoughSpendableCopy(sendAllNanos: quote.payNanos, feeNanos: quote.feeNanos);
  _check('Spendable + 1 unit shows the over-Spendable copy', over == want, 'advisory "$over" want "$want"');
  _check('no tx posted by the refused sends', ledger.transactions.map((t) => t.id).toSet().length == txsBefore.length);

  // A fixed small send to Bob.
  await _type(tester, _amountField, sheText(amount), 'flow-amount');
  await _settle(tester, 1500);
  final quotedFee = _textOf(tester, 'flow-send-fee');
  final from = await _nodeHeightOrZero();
  final atTap = 'node $from book ${ledger.bookTip} scan ${ledger.bodyScanTo}';
  final sent = await _tapSend(tester, within: const Duration(minutes: 20));
  // A refused send names the wallet's state at the tap and after it, so a
  // wait reads as a scan gap (a block landed) or a stuck read.
  final refusedState = sent == 'sent'
      ? ''
      : ', at the tap $atTap; after: node ${await _nodeHeightOrZero()} book ${ledger.bookTip} '
          'scan ${ledger.bodyScanTo} read failed ${ledger.spendableReadFailed}'
          '${ledger.headerSyncError.isEmpty ? '' : ' header sync: ${ledger.headerSyncError}'}'
          '${ledger.bodyScanError.isEmpty ? '' : ' body scan: ${ledger.bodyScanError}'}';
  _check('send to Bob shows sent', sent == 'sent', 'advisory "$sent"$refusedState');
  if (sent != 'sent') {
    _say('MONEY_FLOW_SEND_REFUSED flags: notesBehindSealedTip ${ledger.notesBehindSealedTip} '
        'openCollated ${ledger.openCollated} notesLag ${ledger.notesLagSpendable} '
        'historyBehind ${ledger.historyBehindTip} inPlaceRefusal "${ledger.inPlaceRefusal()}"');
    _say('MONEY_FLOW_SEND_REFUSED where scans run: FLUTTER_TEST=${Platform.environment['FLUTTER_TEST']} '
        'SHEAR_FLOW_OFF_UI=${Platform.environment['SHEAR_FLOW_OFF_UI']} sealFlowOnCaller $sealFlowOnCaller '
        'debugFlowCryptoOnCaller $debugFlowCryptoOnCaller uiIsolate ${rangeOnUiIsolate()} '
        'scansOffUi $debugScanOffUiCount aheadOpens ${ledger.debugBodyAheadOpens} aheadHeld ${ledger.debugBodyAheadHeld} '
        'inPlaceFollows $debugInPlaceFollows lastPath $debugLastFollowPath');
    for (final line in _followTrace) {
      _say('MONEY_FLOW_FOLLOW_TRACE $line');
    }
  } else {
    // The read-ahead's time per row, sent or not: a slow row shows as the gap.
    for (final line in _followTrace.where((l) => l.contains('noteOpenAhead') || l.contains('bodyAhead'))) {
      _say('MONEY_FLOW_FOLLOW_TRACE $line');
    }
  }
  _followTraceOn = false;
  final newIds =
      ledger.transactions.where((t) => t.kind != 'receive' && !txsBefore.contains(t.id)).map((t) => t.id).toSet();
  _check('the send added this wallet\'s tx ids', newIds.isNotEmpty, '${newIds.length} new');
  summary['amount'] = amount.toString();
  summary['quotedFeeLine'] = quotedFee.startsWith('Fee ') ? _unitsOfFigure(quotedFee.substring(4))?.toString() : null;
  summary['txIdPrefix'] =
      newIds.isEmpty ? null : newIds.first.substring(0, newIds.first.length < 8 ? newIds.first.length : 8);
  summary['txCount'] = newIds.length;
  if (sent != 'sent' || newIds.isEmpty || from <= 0) {
    _expectRed('receive', false, 'not run: the send did not post');
    _pendingStep('vault-lock', 'not run: the send did not post, so the figures before the lock are not known');
    return;
  }

  // ---- receive: the change comes back. Sealed, the node's fee, the figure.
  await _beginFlow(tester, 'receive');
  _samplePhase = 'receive';
  var fees = <String, ({BigInt fee, int height})>{};
  final sealedBy = DateTime.now().add(const Duration(minutes: 20));
  while (fees.length < newIds.length && DateTime.now().isBefore(sealedBy)) {
    await _settle(tester, 5000);
    try {
      fees = await _sealedFees(newIds, from);
    } catch (_) {}
  }
  _check('the node sealed every tx id of the send and reports its fee', fees.length == newIds.length,
      '${fees.length}/${newIds.length}');
  if (fees.length != newIds.length) {
    _samplePhase = null;
    _pendingStep('vault-lock', 'not run: the send was not sealed');
    return;
  }
  final nodeFee = fees.values.fold<BigInt>(BigInt.zero, (a, f) => a + f.fee);
  summary['nodeFee'] = nodeFee.toString();
  summary['sealedAt'] = fees.values.map((f) => f.height).reduce((a, b) => a > b ? a : b);
  final expectAfter = shown - amount - nodeFee;
  summary['expectedAfter'] = expectAfter.toString();
  await _goTab(tester, 'Continuum');
  BigInt? after;
  await _waitUntil(tester, () {
    after = _unitsOfFigure(_spendableText(tester));
    return after == expectAfter;
  // At most 16 blocks after the seal (9 confirmations on an anchor every 8
  // blocks): a few minutes on the fixture, so 10 minutes names a stall.
  }, within: const Duration(minutes: 10), stepMs: 1000);
  _samplePhase = null;
  summary['spendableAfter'] = after?.toString();
  _check('Spendable after == before - amount - node fee (units)', after == expectAfter,
      'after $after want $expectAfter (before $shown amount $amount fee $nodeFee)');
  // The change is Spendable at 9 confirmations once an anchor holds it, up
  // to 7 blocks later (the Continuum's own copy): by depth 16 at the latest.
  // The depth is read from the first record that painted the new figure.
  final sealedAt = summary['sealedAt'] as int;
  final landed = _obs.map((o) => jsonDecode(o) as Map<String, dynamic>).where((o) =>
      o['flow'] == 'receive' && o['spendable'] is String && _unitsOfFigure(o['spendable'] as String) == expectAfter);
  final landedBook = landed.isEmpty ? null : landed.first['book'] as int;
  final depth = landedBook == null ? null : landedBook - sealedAt + 1;
  summary['changeSpendableAtDepth'] = depth;
  _check('the change reaches Spendable by depth ${ShearLedger.spendableConfirmations + 7}',
      depth != null && depth <= ShearLedger.spendableConfirmations + 7,
      'sealed at $sealedAt, Spendable at book $landedBook, depth $depth');
  final above = _paints.where((p) => p.phase == 'receive' && p.units != null && p.units! > shown).length;
  _check('Spendable never rose above the figure before the send', above == 0, '$above paints above');
  final plannerAfter = ledger.plannerSelectableNanos(ident.address, paymentCode: ident.paymentCode);
  final quoteAfter = await ledger.sendAllQuote(ident.address, paymentCode: ident.paymentCode);
  _check('Spendable truth after the send',
      after != null && after == plannerAfter && plannerAfter == quoteAfter?.spendableNanos,
      'shown $after planner $plannerAfter quote ${quoteAfter?.spendableNanos}');
  _pendingStep('receive-from-another-wallet',
      'the fixture\'s Bob sends nothing back yet; the receive flow times the send\'s change returning');

  // ---- vault-lock: Lock π through the Vortex tab.
  await _beginFlow(tester, 'vault-lock');
  await _goTab(tester, 'Vortex');
  final deposit = find.byKey(const Key('reserve-send'), skipOffstage: false);
  if (!_has(deposit)) {
    _pendingStep('vault-lock', 'the Vortex tab shows no Deposit button (reserve-send)');
    return;
  }
  await tester.ensureVisible(deposit);
  await _settle(tester, 300);
  if (tester.widget<FilledButton>(deposit).onPressed == null) {
    _pendingStep('vault-lock', 'Deposit (Lock π) is greyed: the reserve is not ready on this node');
    return;
  }
  await tester.tap(deposit);
  bool dialogOrSnack() =>
      _has(find.byKey(const Key('reserve-sign'))) ||
      _has(find.byKey(const Key('reserve-unprivate-confirm'))) ||
      _has(find.byType(SnackBar));
  await _waitUntil(tester, dialogOrSnack, within: const Duration(minutes: 2));
  if (_has(find.byKey(const Key('reserve-unprivate-confirm')))) {
    await tester.tap(find.byKey(const Key('reserve-unprivate-accept')));
    await _waitUntil(tester, () => _has(find.byKey(const Key('reserve-sign'))) || _has(find.byType(SnackBar)),
        within: const Duration(minutes: 2));
  }
  if (!_has(find.byKey(const Key('reserve-sign')))) {
    final snack = _plainTexts(tester, find.byType(SnackBar));
    _check('vault-lock: the Sign dialog opens', false, snack.isEmpty ? 'no dialog' : 'snack "$snack"');
    return;
  }
  final snackBefore = _plainTexts(tester, find.byType(SnackBar));
  await tester.tap(find.byKey(const Key('reserve-sign-accept')));
  // The product asks the public-IP consent after Sign when the lock leaves
  // this device (_reserveLockPosted), so it is answered whenever it shows.
  // Done when the sent line shows or the wallet says why not (a new snack).
  final lockSent = find.text(kReserveLockSent, findRichText: true);
  bool doneOrSaid() {
    if (_has(lockSent)) return true;
    final snack = _plainTexts(tester, find.byType(SnackBar));
    return snack.isNotEmpty && snack != snackBefore;
  }
  final until = DateTime.now().add(const Duration(minutes: 20));
  var posted = false;
  while (DateTime.now().isBefore(until)) {
    if (_has(find.byKey(const Key('reserve-unprivate-accept')))) {
      await tester.tap(find.byKey(const Key('reserve-unprivate-accept')));
      await _settle(tester, 300);
    }
    if (await _waitUntil(tester, doneOrSaid, within: const Duration(seconds: 5))) {
      posted = _has(lockSent);
      break;
    }
  }
  _check('vault-lock: the lock is accepted', posted,
      posted ? '' : 'on screen: "${_plainTexts(tester, find.byType(SnackBar))}" dialogs: "${_plainTexts(tester, find.byType(AlertDialog))}"');
  summary['lockPosted'] = posted;
}

/// Every text under [of], as it reads: RichText, so SheText (which renders no
/// Text widget) and Text.rich are read too.
String _plainTexts(WidgetTester tester, Finder of) {
  if (!_has(of)) return '';
  return tester
      .widgetList<RichText>(find.descendant(of: of, matching: find.byType(RichText), skipOffstage: false))
      .map((r) => r.text.toPlainText(includePlaceholders: false))
      .where((s) => s.trim().isNotEmpty)
      .join(' | ');
}
