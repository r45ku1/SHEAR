// A pool and a miner made from the share pickup contract (Owner ruling C-1174), for the wallet's
// tests: a box per worker tag with the pool's own numbers from 1, at most 256 receipts an
// answer, the header of every session in the page; a miner that seals to a pickup key.
import 'dart:convert';
import 'dart:typed_data';

import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_miner_stats.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

Uint8List pickupFill(int n, int v) => Uint8List(n)..fillRange(0, n, v);

/// A miner run: one session to a pickup key, sealing shares of a claim tag.
class PickupMiner {
  PickupMiner(this.claimTag, QrDeliveryKeys to, int id, {this.given})
      : key = pickupFill(32, 0x40 + id),
        _id = id {
    header = qrPickupSealSession(xPublic: to.xPublic, hqcPublic: to.hqcPublic, sessionKey: key);
    sid = qrPickupSid(header);
  }
  final Uint8List claimTag;

  /// The share secrets this miner found, in order; made up when none are given.
  final List<Uint8List>? given;
  final Uint8List key;
  final int _id;
  late final Uint8List header;
  late final Uint8List sid;
  int _seq = 0;
  final secrets = <Uint8List>[];

  Future<Uint8List> share() async {
    final secret = given != null
        ? given![_seq]
        : (Uint8List(32)
          ..[0] = _id
          ..[1] = _seq >> 8
          ..[2] = _seq & 255
          ..[31] = 7);
    secrets.add(secret);
    return qrPickupSealReceipt(sessionKey: key, sid: sid, seq: _seq++, secret: secret, commitment: qrShareCommit(claimTag, secret));
  }
}

/// The pool's box of one worker tag, as the contract's GET answers it.
class PickupBox {
  PickupBox(this.name, {this.ring = 16384});
  String name;
  final int ring;
  final receipts = <(int, Uint8List)>[];
  final sessions = <String, Uint8List>{};
  int _next = 1;
  final asked = <Uri>[];
  int status = 200;
  Map<String, dynamic> Function(Map<String, dynamic> answer)? change;

  void put(Uint8List receipt, {Uint8List? session}) {
    if (session != null) sessions[qrHexOf(qrPickupSid(session))] = session;
    receipts.add((_next++, receipt));
    while (receipts.length > ring) {
      receipts.removeAt(0);
    }
  }

  Future<void> take(PickupMiner m, int n) async {
    for (var i = 0; i < n; i++) {
      put(await m.share(), session: m.header);
    }
  }

  Future<QrMinerStatsAnswer> fetch(Uri uri) async {
    asked.add(uri);
    if (status != 200) return QrMinerStatsAnswer(status, {'ok': false});
    final after = int.parse(uri.queryParameters['after'] ?? '0');
    final page = receipts.where((r) => r.$1 > after).take(256).toList();
    final answer = <String, dynamic>{
      'ok': true,
      'box': name,
      'oldest': receipts.isEmpty ? 0 : receipts.first.$1,
      'next': page.isEmpty ? (receipts.isEmpty ? 0 : after) : page.last.$1,
      'receipts': [
        for (final r in page) {'seq': r.$1, 'receipt': base64.encode(r.$2)},
      ],
      'sessions': {
        for (final sid in {for (final r in page) qrHexOf(Uint8List.sublistView(r.$2, 0, 16))})
          if (sessions.containsKey(sid)) sid: base64.encode(sessions[sid]!),
      },
    };
    // Through JSON, as off the wire.
    return QrMinerStatsAnswer(200, jsonDecode(jsonEncode(change == null ? answer : change!(answer))) as Map<String, dynamic>);
  }
}
