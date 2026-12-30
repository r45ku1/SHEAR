// A node with a link of its own for each connect: what is asked on each, an answer to a hand-in that waits, a read
// that breaks off, and one link that goes silent. A link that is closed ends what is asked on it, as the wallet's own
// does (QrWalletSession.close).
import 'dart:async';
import 'dart:typed_data';

import 'package:shear_wallet/qr/qr_incoming_poll.dart' show QrWaitingAnswer, QrWaitingSource;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_wallet_client.dart';

import 'qr_test_chain.dart';

class TwoLinkLink implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  TwoLinkLink(this.net);
  final TwoLinkNet net;
  final List<String> asks = [];
  bool open = true, silent = false;
  final Completer<Never> _over = Completer<Never>()..future.ignore();

  Future<T> _ask<T>(String what, Future<T> Function() answer) async {
    if (!open) throw QrError('qr_wallet_closed');
    asks.add(what);
    if (silent) await _over.future;
    if (net.slow case final wait?) await Future.any([Future<void>.delayed(wait), _over.future]);
    return answer();
  }

  @override
  Future<QrWalletStatus> hello() => _ask('hello', net.node.hello);
  @override
  Future<List<Uint8List>> headers(int from) => _ask('headers $from', () async {
        final all = await net.node.headers(from);
        return net.forgeHeaders?.call(from, all) ?? all;
      });
  @override
  Future<List<QrWalletBlock>> scan(int from) => _ask('scan $from', () async {
        if (net.failScan) throw QrError('qr_wallet_closed');
        final all = await net.node.scan(from);
        return net.forgeBlocks?.call(from, all) ?? all;
      });
  @override
  Future<QrWaitingAnswer> waiting() => _ask('waiting', () async {
        await net.waitingGate?.future;
        return QrWaitingAnswer(net.node.tip, const []);
      });
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) => _ask('submit', () async {
        final said = await net.node.submit(item);
        await net.answers?.future;
        return said;
      });
  @override
  void close([String reason = 'done']) {
    open = false;
    if (!_over.isCompleted) _over.completeError(QrError('qr_wallet_closed'));
  }
}

class TwoLinkNet {
  TwoLinkNet(this.node);
  final TestNode node;
  final List<TwoLinkLink> links = [];
  Completer<void>? answers;
  bool failScan = false;

  /// The answer to what waits is held back until it is through.
  Completer<void>? waitingGate;

  /// Another answer in the place of the honest one, from the height it was asked from.
  List<Uint8List> Function(int from, List<Uint8List> honest)? forgeHeaders;
  List<QrWalletBlock> Function(int from, List<QrWalletBlock> honest)? forgeBlocks;

  /// Every address that was dialled, in order.
  final List<Object> dialled = [];

  /// How long each answer takes, when it takes any time.
  Duration? slow;
  List<TwoLinkLink> get live => links.where((l) => l.open).toList();
  /// Whether no node is to be had.
  bool away = false;
  Future<QrWalletSource> connect(Object to) async {
    dialled.add(to);
    return away ? throw QrError('qr_wallet_closed') : (links..add(TwoLinkLink(this))).last;
  }
}
