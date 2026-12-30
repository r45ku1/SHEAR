// Reading the wallet's box of sealed share receipts at the pool (Owner ruling C-1174; the
// contract of 19 Dec in the channel, part 4). The wallet asks
//
//   GET <pool>/api/miner/<workerTag>/receipts?after=<seq>
//
// and gets ciphertext: receipts in the pool's own order, and the session header of each. It
// opens them with its pickup key (qr_share_pickup.dart), keeps the shares that are its own
// (qrShareCommit(claim tag, secret) == commitment) and hands them to the same import a shares
// file goes through. A receipt that does not open or is not this wallet's is passed over, never
// fatal: anyone may be handed a worker tag, and the pool is not trusted with anything but
// keeping the bytes. What only the pool can get wrong is not passed over: it gives the header
// of every session in a page, so a receipt with no header, or a header that is not its
// session's, is an answer out of form. The page is refused and the wallet stays where it
// stood, so a share is never stepped past because the pool left its header out.
//
// The wallet remembers the box's name and the last number it read. A box with another name is a
// new box (the pool started again): it is read from the start. When the pool has already dropped
// receipts the wallet never read, that is said (dropped), so the user knows to bring the miner's
// shares file in by hand.
import 'dart:convert';
import 'dart:typed_data';

import '../shear_request_guard.dart' show parseMinerPoolUrl;
import 'qr_block.dart' show qrSameBytes;
import 'qr_keys.dart';
import 'qr_miner_stats.dart';
import 'qr_note_seal.dart';
import 'qr_share_pickup.dart';
import 'qr_suite.dart';

/// The most receipts the pool gives in one answer; a full page means there may be more.
const int kQrPickupPage = 256;

/// The most an answer may weigh: a full page and the header of every session a box may hold.
const int kQrPickupAnswerMost = 1024 * 1024;

/// The most pages one read takes (a whole box is 16,384 receipts: 64 pages).
const int kQrPickupMaxPages = 80;

/// One GET for the box, on the wallet's pinned dial as the stats are asked: no redirect, a
/// bounded wait, and an answer bounded at a full page.
Future<QrMinerStatsAnswer> qrPickupFetch(Uri uri) => qrMinerStatsFetch(uri, most: kQrPickupAnswerMost);

final RegExp _boxName = RegExp(r'^[0-9a-f]{16}$');

/// Where the wallet stands in a box: the box's name and the last number read.
class QrPickupCursor {
  const QrPickupCursor(this.box, this.next);
  final String box;
  final int next;

  Map<String, Object?> toJson() => {'box': box, 'next': next};

  /// The saved cursor, or null when what is saved is not one (the box is then read from the start).
  static QrPickupCursor? fromJson(Object? j) {
    if (j is! Map) return null;
    final box = j['box'], next = j['next'];
    if (box is! String || !_boxName.hasMatch(box) || next is! int || next < 0) return null;
    return QrPickupCursor(box, next);
  }
}

/// What one read of the box did.
class QrPickupRead {
  QrPickupRead({required this.cursor, required this.shares, required this.passed, required this.dropped, required this.restarted});

  /// Where the wallet now stands.
  final QrPickupCursor cursor;

  /// This wallet's shares that went to the import, each counted once.
  final int shares;

  /// Receipts passed over: not sealed to this wallet, changed, or not this wallet's share.
  final int passed;

  /// The pool had already dropped receipts the wallet never read.
  final bool dropped;

  /// The box was a new one and was read from the start.
  final bool restarted;
}

/// The box of `tag` at `poolAddress`, after number `after`. Null when the address is no pool URL
/// or the tag no worker tag: then nothing is asked.
Uri? qrPickupUri(String poolAddress, String tag, int after) {
  if (!qrWorkerTagOk(tag) || after < 0) return null;
  var s = poolAddress.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  final base = parseMinerPoolUrl(s);
  if (base == null) return null;
  return Uri.parse('$base/api/miner/$tag/receipts?after=$after');
}

Uint8List? _b64(Object? v, int length) {
  if (v is! String) return null;
  try {
    final bytes = base64.decode(v);
    return bytes.length == length ? bytes : null;
  } on FormatException {
    return null;
  }
}

Never _bad() => throw QrError('qr_pickup_answer');

/// Read the box from `cursor` to its end. `fetch` is one GET to the pool; `import` takes shares
/// in the shares file's short form, one a line, and returns when they are saved. After each page
/// `saved` is told the new cursor, so a read cut short goes on from the last page that was
/// imported. With `page` given, a page that holds shares goes to it instead, with the cursor after
/// it: it saves the two together, and `saved` is told only of a page with none.
/// Throws QrError('qr_pickup_unsupported') when the pool has no such address (404),
/// QrError('qr_pickup_no_answer') when the pool does not answer with the box,
/// and QrError('qr_pickup_answer') when its answer is not in the contract's form; nothing of
/// that page is imported and the cursor stays.
Future<QrPickupRead> qrPickupReadBox({
  required Future<QrMinerStatsAnswer> Function(Uri uri) fetch,
  required String poolAddress,
  required String workerTag,
  required QrDeliveryKeys keys,
  required Uint8List claimTag,
  required QrPickupCursor? cursor,
  required Future<void> Function(String text) import,
  Future<void> Function(QrPickupCursor cursor)? saved,
  Future<void> Function(String text, QrPickupCursor cursor)? page,
  Uint8List? Function(QrDeliveryKeys keys, Uint8List header) openSession = qrPickupSessionKey,
}) async {
  final sessionKeys = <String, Uint8List?>{};
  try {
    return await _readBox(fetch, poolAddress, workerTag, keys, claimTag, cursor, import, saved, page, openSession, sessionKeys);
  } finally {
    // The session keys open every receipt of their sessions: none is left when the read ends,
    // however it ends.
    for (final key in sessionKeys.values) {
      key?.fillRange(0, key.length, 0);
    }
  }
}

Future<QrPickupRead> _readBox(
  Future<QrMinerStatsAnswer> Function(Uri uri) fetch,
  String poolAddress,
  String workerTag,
  QrDeliveryKeys keys,
  Uint8List claimTag,
  QrPickupCursor? cursor,
  Future<void> Function(String text) import,
  Future<void> Function(QrPickupCursor cursor)? saved,
  Future<void> Function(String text, QrPickupCursor cursor)? takePage,
  Uint8List? Function(QrDeliveryKeys keys, Uint8List header) openSession,
  Map<String, Uint8List?> sessionKeys,
) async {
  var box = cursor?.box;
  var after = cursor?.next ?? 0;
  var shares = 0, passed = 0;
  var dropped = false, restarted = false;
  // The shares this read has handed to the import, so that one share is counted once.
  final seen = <String>{};
  QrPickupCursor? told;
  for (var page = 0; page < kQrPickupMaxPages; page++) {
    final uri = qrPickupUri(poolAddress, workerTag, after);
    if (uri == null) throw QrError('qr_pickup_address');
    final QrMinerStatsAnswer got;
    try {
      got = await fetch(uri);
    } catch (_) {
      throw QrError('qr_pickup_no_answer');
    }
    // No such address at this pool: it does not keep shares for pickup.
    if (got.status == 404) throw QrError('qr_pickup_unsupported');
    final body = got.body;
    if (got.status != 200 || body == null) throw QrError('qr_pickup_no_answer');
    final name = body['box'], oldest = body['oldest'], next = body['next'], list = body['receipts'], sessions = body['sessions'] ?? const <String, dynamic>{};
    if (body['ok'] != true || name is! String || !_boxName.hasMatch(name) || next is! int || list is! List || sessions is! Map) _bad();
    if (list.length > kQrPickupPage) _bad();
    if (box != null && name != box) {
      // Another box: the pool started again. Read it from its start, once.
      if (restarted) _bad();
      restarted = true;
      box = name;
      after = 0;
      continue;
    }
    box = name;
    if (list.isEmpty) {
      // Nothing after where the wallet stands (a box that holds nothing yet answers 0 to 0).
      if (next != after) _bad();
      break;
    }
    if (oldest is! int || oldest < 1) _bad();
    if (oldest > after + 1) dropped = true;

    // The whole page is read into its parts before anything is opened.
    final items = <(int, Uint8List)>[];
    var last = after;
    for (final item in list) {
      if (item is! Map) _bad();
      final seq = item['seq'];
      final receipt = _b64(item['receipt'], qrPickupReceiptBytes);
      if (seq is! int || seq <= last || receipt == null) _bad();
      last = seq;
      items.add((seq, receipt));
    }
    if (next != last) _bad();

    // Every session of the page has its header, and it is the header with that id; else the
    // answer is out of form and nothing of the page is taken.
    for (final (_, receipt) in items) {
      final sid = Uint8List.sublistView(receipt, 0, qrPickupSidBytes);
      final sidHex = qrHexOf(sid);
      if (sessionKeys.containsKey(sidHex)) continue;
      final header = _b64(sessions[sidHex], qrPickupSessionBytes);
      if (header == null || !qrSameBytes(qrPickupSid(header), sid)) _bad();
      // Null when the session is not sealed to this wallet: its receipts are passed over.
      sessionKeys[sidHex] = openSession(keys, header);
    }

    final lines = StringBuffer();
    final fresh = <String>[];
    for (final (_, receipt) in items) {
      final sid = Uint8List.sublistView(receipt, 0, qrPickupSidBytes);
      final key = sessionKeys[qrHexOf(sid)];
      final share = key == null ? null : await qrPickupOpenReceipt(key, sid, receipt);
      if (share == null) {
        passed += 1;
        continue;
      }
      try {
        if (!qrSameBytes(qrShareCommit(claimTag, share.secret), share.commitment)) {
          passed += 1;
          continue;
        }
        final commitment = qrHexOf(share.commitment);
        // The same share in a second receipt is the same share: neither counted nor passed.
        if (seen.contains(commitment) || fresh.contains(commitment)) continue;
        fresh.add(commitment);
        lines.writeln(jsonEncode({'s': qrHexOf(share.secret), 'commitment': commitment}));
      } finally {
        share.wipe();
      }
    }
    told = QrPickupCursor(box, next);
    final together = lines.isNotEmpty ? takePage : null;
    if (together != null) {
      await together(lines.toString(), told);
    } else if (lines.isNotEmpty) {
      await import(lines.toString());
    }
    // Counted once the import has them.
    seen.addAll(fresh);
    shares += fresh.length;
    after = next;
    if (together == null) await saved?.call(told);
    if (list.length < kQrPickupPage) break;
  }
  final at = QrPickupCursor(box!, after);
  final moved = cursor == null || cursor.box != at.box || cursor.next != at.next;
  if (moved && (told == null || told.box != at.box || told.next != at.next)) await saved?.call(at);
  return QrPickupRead(cursor: at, shares: shares, passed: passed, dropped: dropped, restarted: restarted);
}
