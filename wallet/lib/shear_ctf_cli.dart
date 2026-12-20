import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'shear_ctf.dart';
import 'shear_fs1.dart';
import 'shear_identity.dart';
import 'shear_ledger.dart';

/// Resistance CLI palettes: mainframe green-on-black / dark-blue-on-grey.
const kCliDarkBg = Color(0xFF000000);
const kCliDarkFg = Color(0xFF00FF41);
const kCliLightBg = Color(0xFFD6D6D6);
const kCliLightFg = Color(0xFF003399);

String _hex(Uint8List b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

/// CTF conclusion + receive-path for one ledger tx. Uses [destForLogin] /
/// [closureCommit] / spendable credit — not a second story.
/// Structured Resistance header: id, kind, status, confs, height. Not the CTF transcript.
/// X5: a null [confs] is a count not known yet (the verified tip is below the
/// saved tip): the header says syncing, never a number.
String resistanceTxHeader(ShearTx tx, {required int? confs}) {
  final h = tx.height ?? 0;
  // Spendable once the next block can name an anchor that holds the note
  // (crypto/admit_v3.js readyHeight; round 13): confirmations alone are not.
  final ready = h >= 1 &&
      confs != null &&
      confs >= ShearLedger.spendableConfirmations &&
      fs1AnchorReady(h, h + confs - 1);
  final status = !tx.confirmed
      ? 'pending'
      : confs == null
          ? 'syncing'
          : (ready ? 'spendable' : 'confirming');
  final buf = StringBuffer();
  buf.writeln('======== SHEAR TX  ${tx.id}  ========');
  buf.writeln('kind        ${tx.kind}');
  buf.writeln('status      $status');
  buf.writeln('confs       ${confs ?? 'syncing'}');
  buf.writeln('height      $h');
  buf.writeln('from        ${tx.from.isEmpty ? '(none)' : tx.from}');
  buf.writeln('to          ${tx.to.isEmpty ? '(none)' : tx.to}');
  buf.writeln('amount      ${sheTextOrUnknown(tx.units)} SHE');
  buf.writeln('confirmed   ${tx.confirmed}');
  if (tx.hashUnits != null) buf.writeln('hashbonus   ${sheText(tx.hashUnits!)} SHE');
  if (tx.potUnits != null) buf.writeln('pot         ${sheText(tx.potUnits!)} SHE');
  if (tx.atMs != null) {
    buf.writeln(
      'date        ${DateTime.fromMillisecondsSinceEpoch(tx.atMs!, isUtc: true).toIso8601String()}',
    );
  }
  buf.writeln('========');
  return buf.toString();
}

/// Shearview Advanced / raw header of [tx], as the GUI shows it. X5 (W54):
/// the count is the one Shearview shows ([ShearLedger.shownConfirmations]):
/// none while the verified tip is below the saved tip.
String shearviewRawHeader(ShearLedger ledger, ShearTx tx) =>
    resistanceTxHeader(tx, confs: ledger.shownConfirmations(tx.height ?? 0));

/// The transcript line that carries a row's memo. The memo is the sender's
/// text: the GUI draws this line with no figure styling (FUX25-1).
String ctfMemoLine(String memo) => 'snippet     $memo';

/// Shearview Advanced / raw transcript of [tx], as the GUI shows it, built
/// from the ledger as it is now. X4 (WH4-P2-3): the Spendable line passes the
/// figure's gate ([ShearLedger.spendableFigureReady]), so before a read it
/// says syncing. X5: the count is the one Shearview shows.
String shearviewTranscript(ShearLedger ledger, ShearIdentity identity, ShearTx tx) {
  final ready = ledger.spendableFigureReady(identity.address, paymentCode: identity.paymentCode);
  // WH17-1: the Spendable figure's units; null (syncing) before a read.
  final after = ready ? ledger.spendableOwnedNanos(identity.address, paymentCode: identity.paymentCode) : null;
  return ctfTranscript(
    identity: identity,
    tx: tx,
    spendableAfterNanos: after,
    continuityRoot: ledger.lag1Root,
    confs: ledger.shownConfirmations(tx.height ?? 0),
    countKnown: ledger.shownConfirmations(tx.height ?? 0) != null || (tx.height ?? 0) < 1,
  );
}

String ctfTranscript({
  required ShearIdentity identity,
  required ShearTx tx,
  // The Spendable figure's units (WH17-1). Null before a read: syncing.
  required BigInt? spendableAfterNanos,
  Uint8List? continuityRoot,
  int? confs,
  bool countKnown = true,
}) {
  final view = identity.viewKey;
  final height = tx.height ?? 1;
  final root = continuityRoot ?? ctfEmptyRoot();
  final G = closureCommit(view);
  final destAtHeight = destForLogin(
    identity.address,
    continuityRoot: root,
    height: height,
    viewKey: view,
  );
  final destAtOne = destForLogin(
    identity.address,
    continuityRoot: root,
    height: 1,
    viewKey: view,
  );
  final chainDest = isDestAddress(tx.to) ? tx.to : destAtHeight;
  final matched = chainDest != null &&
      (chainDest == destAtHeight || chainDest == destAtOne || chainDest == tx.to);
  final receive = tx.kind != 'send' || isDestAddress(tx.to);
  final buf = StringBuffer();
  buf.writeln('======== SHEAR CTF  tx=${tx.id}  ========');
  buf.writeln('kind        ${tx.kind}');
  buf.writeln('amount      ${sheTextOrUnknown(tx.units)} SHE');
  buf.writeln('height      $height');
  buf.writeln('from        ${tx.from.isEmpty ? '(none)' : tx.from}');
  buf.writeln('to          ${tx.to.isEmpty ? '(none)' : tx.to}');
  buf.writeln('status      ${tx.confirmed ? 'spendable' : 'confirming'}');
  if (confs != null) {
    buf.writeln('confs       $confs');
  } else if (!countKnown) {
    buf.writeln('confs       syncing');
  }
  if (tx.hashUnits != null) buf.writeln('hashbonus   ${sheText(tx.hashUnits!)} SHE');
  if (tx.potUnits != null) buf.writeln('pot         ${sheText(tx.potUnits!)} SHE');
  if (tx.memoPlain != null && tx.memoPlain!.isNotEmpty) buf.writeln(ctfMemoLine(tx.memoPlain!));
  if (tx.atMs != null) {
    buf.writeln('date        ${DateTime.fromMillisecondsSinceEpoch(tx.atMs!, isUtc: true).toIso8601String()}');
  }
  buf.writeln('-- identity --');
  buf.writeln('shear1      ${identity.address}');
  buf.writeln('            rest-frame; never a dest; never share; never on chain');
  buf.writeln('she1        ${identity.paymentCode}');
  buf.writeln('            public receive ID (mining / exchanges / alice2bob)');
  buf.writeln('-- closure G_{μν} --');
  buf.writeln('personal    $ctfClosurePersonal');
  buf.writeln('G           ${_hex(G)}');
  buf.writeln('-- flow J^μ receive-path --');
  buf.writeln('personal    $ctfFlowPersonal');
  buf.writeln('continuity  ${_hex(root)}');
  buf.writeln('destForLogin(h=$height)  ${destAtHeight ?? '(none)'}');
  if (destAtOne != null && destAtOne != destAtHeight) {
    buf.writeln('destForLogin(h=1)       $destAtOne');
  }
  buf.writeln('ssa1 dest   ${chainDest ?? tx.to}');
  buf.writeln('match       ${matched ? 'YES' : 'NO'}  destForLogin opens tx.to');
  if (tx.kind == 'blockfound' || tx.kind == 'mine') {
    buf.writeln('-- 1HASH=1TX threads --');
    buf.writeln('threads     ${tx.threads ?? 0}');
    // A block whose own units are not known has an unknown hash credit: no
    // figure, never 0. A known block with no hash part has none: 0.
    final hashCredit = tx.hashUnits ?? (tx.units == null ? null : BigInt.zero);
    buf.writeln('hash credit ${sheTextOrUnknown(hashCredit)} SHE');
    buf.writeln('rolled      hash txs folded into this blockfound');
    buf.writeln('            (not Shearview rows; not public explorer)');
  }
  buf.writeln('-- spendable credit --');
  if (receive && tx.kind != 'send') {
    buf.writeln('credited    ${sheTextOrUnknown(tx.units)} SHE onto ssa1 dest');
  } else {
    buf.writeln('debited     ${sheTextOrUnknown(tx.units)} SHE from ssa1 ${tx.from}');
  }
  // X4: no figure before a read (null): syncing, never a saved or painted one.
  buf.writeln(spendableAfterNanos == null
      ? 'spendable   syncing  (Continuum)'
      : 'spendable   ${formatSheNanos(spendableAfterNanos)} SHE  (Continuum)');
  buf.writeln(
    'conclusion  CTF opened ssa1 with view-key closure C; '
    'coins land spendable after confirm. shear1 stays off-chain.',
  );
  buf.writeln('========');
  return buf.toString();
}
