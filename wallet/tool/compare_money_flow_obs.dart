// Compares the money-flow observation traces of several platforms (owner, 6
// Dec 2026: "compare platform versions so these bugs don't spread across
// platforms"). Each trace is the `MONEY_FLOW_OBS <json>` records that
// integration_test/money_flow_gui_test.dart prints as it runs.
//
//   dart run tool/compare_money_flow_obs.dart windows=<log> android=<log> linux=<log>
//
// Heights and timings differ from run to run, so platforms are compared by the
// shape of what the Continuum showed, flow by flow: which lines were painted,
// and each pending row's kind and phase (confirming, anchoring). Every trace is
// also checked on its own: a row 9 or more deep must be anchoring, with the
// exact blocks left to its anchor (crypto/admit_v3.js readyHeight), and no
// figure may be painted that names no units. Exit code 1 on any fault.
import 'dart:convert';
import 'dart:io';

const _confirmations = 9;
const _quantum = 8;

int _readyHeight(int h) => ((h + _quantum - 1) ~/ _quantum) * _quantum + _confirmations;

class ObsRecord {
  ObsRecord(this.json);
  final Map<String, dynamic> json;
  String get flow => '${json['flow'] ?? '-'}';
  int get book => (json['book'] as num?)?.toInt() ?? 0;
  List<String> get rows => [for (final r in (json['rows'] as List? ?? const [])) '$r'];
  bool line(String k) => json[k] != null;
}

/// The `MONEY_FLOW_OBS` records in [log], in order.
List<ObsRecord> parseObs(String log) {
  final out = <ObsRecord>[];
  for (final raw in const LineSplitter().convert(log)) {
    final at = raw.indexOf('MONEY_FLOW_OBS ');
    if (at < 0) continue;
    final body = raw.substring(at + 'MONEY_FLOW_OBS '.length).trim();
    try {
      final j = jsonDecode(body);
      if (j is Map<String, dynamic>) out.add(ObsRecord(j));
    } on FormatException {
      continue;
    }
  }
  return out;
}

/// One row as `kind@h:confs:units[:anchoringN]`.
({String kind, int h, int confs, int? anchoring})? _row(String r) {
  final m = RegExp(r'^([^@]+)@(\d+):(\d+):([^:]+)(?::anchoring(\d+))?$').firstMatch(r);
  if (m == null) return null;
  return (
    kind: m[1]!,
    h: int.parse(m[2]!),
    confs: int.parse(m[3]!),
    anchoring: m[5] == null ? null : int.parse(m[5]!),
  );
}

/// Faults one trace has on its own.
List<String> traceFaults(List<ObsRecord> recs) {
  final faults = <String>[];
  for (final r in recs) {
    for (final raw in r.rows) {
      final row = _row(raw);
      if (row == null) {
        faults.add('book ${r.book} ${r.flow}: unreadable row "$raw"');
        continue;
      }
      if (row.confs >= _confirmations && row.h >= 1) {
        final want = _readyHeight(row.h) - (r.book + 1);
        if (row.anchoring == null) {
          faults.add('book ${r.book} ${r.flow}: $raw is $_confirmations+ deep but not anchoring');
        } else if (row.anchoring != want) {
          faults.add('book ${r.book} ${r.flow}: $raw shows ${row.anchoring} blocks left, the anchor is $want away');
        }
      } else if (row.anchoring != null) {
        faults.add('book ${r.book} ${r.flow}: $raw anchoring under $_confirmations confirmations');
      }
    }
    for (final k in const ['spendable', 'unconfirmed', 'anchoring', 'pending', 'reserve']) {
      final v = r.json[k];
      if (v is String && v.contains('<missing>')) faults.add('book ${r.book} ${r.flow}: $k line "$v"');
    }
  }
  return faults;
}

/// What the Continuum showed, without heights or timings: per flow, the
/// distinct shapes in order, repeats collapsed.
Map<String, List<String>> shapes(List<ObsRecord> recs) {
  final out = <String, List<String>>{};
  for (final r in recs) {
    if (r.json['tab'] != 'Continuum') continue;
    final lines = [
      for (final k in const ['spendable', 'unconfirmed', 'anchoring', 'pending', 'reserve'])
        if (r.line(k)) k,
    ];
    final rows = <String>[
      for (final raw in r.rows)
        if (_row(raw) case final row?) '${row.kind}:${row.anchoring == null ? 'confirming' : 'anchoring'}',
    ]..sort();
    final shape = '[${lines.join(',')}] rows{${rows.toSet().join(',')}}';
    final seq = out.putIfAbsent(r.flow, () => []);
    if (seq.isEmpty || seq.last != shape) seq.add(shape);
  }
  return out;
}

/// Every difference between the platforms' shapes, flow by flow.
List<String> compareShapes(Map<String, Map<String, List<String>>> byPlatform) {
  final diffs = <String>[];
  final flows = {for (final s in byPlatform.values) ...s.keys}.toList()..sort();
  final names = byPlatform.keys.toList();
  for (final flow in flows) {
    final ref = names.first;
    final a = byPlatform[ref]![flow];
    for (final other in names.skip(1)) {
      final b = byPlatform[other]![flow];
      if (a == null || b == null) {
        diffs.add('$flow: ${a == null ? ref : other} has no Continuum records');
        continue;
      }
      // Two platforms may sample a short-lived shape on one and not the other
      // (frame timing); the shapes each one passed through must still be the
      // same set, in the same order.
      final sa = a.toSet(), sb = b.toSet();
      final only = [...sa.difference(sb).map((s) => '$ref only: $s'), ...sb.difference(sa).map((s) => '$other only: $s')];
      for (final o in only) {
        diffs.add('$flow: $o');
      }
      if (only.isEmpty) {
        // The order in which each shape first appeared.
        String firsts(List<String> l) => l.toSet().join(' > ');
        if (firsts(a) != firsts(b)) diffs.add('$flow: order differs: $ref ${firsts(a)} | $other ${firsts(b)}');
      }
    }
  }
  return diffs;
}

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: compare_money_flow_obs.dart <platform>=<log> ...');
    exit(2);
  }
  final traces = <String, List<ObsRecord>>{};
  for (final a in args) {
    final eq = a.indexOf('=');
    if (eq < 1) {
      stderr.writeln('not <platform>=<log>: $a');
      exit(2);
    }
    traces[a.substring(0, eq)] = parseObs(File(a.substring(eq + 1)).readAsStringSync());
  }
  var bad = false;
  for (final e in traces.entries) {
    final faults = traceFaults(e.value);
    stdout.writeln('${e.key}: ${e.value.length} records, ${faults.length} fault(s)');
    for (final f in faults.take(40)) {
      stdout.writeln('  FAULT $f');
    }
    if (e.value.isEmpty || faults.isNotEmpty) bad = true;
  }
  if (traces.length > 1) {
    final diffs = compareShapes({for (final e in traces.entries) e.key: shapes(e.value)});
    stdout.writeln('cross-platform: ${diffs.length} difference(s)');
    for (final d in diffs.take(60)) {
      stdout.writeln('  DIFF $d');
    }
    if (diffs.isNotEmpty) bad = true;
  }
  stdout.writeln(bad ? 'MONEY_FLOW_OBS_COMPARE FAIL' : 'MONEY_FLOW_OBS_COMPARE PASS');
  exit(bad ? 1 : 0);
}
