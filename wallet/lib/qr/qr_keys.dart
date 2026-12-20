// The wallet core on the new chain: keys, notes, nullifiers and claim keys
// (docs/qr/QR-DESIGN.md, sections 4 and 25), as crypto/qr/note.js, crypto/qr/dins.js and the
// asset tag of crypto/qr/params.js.
import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'qr_suite.dart';

/// The number of share slots of one claim (crypto/qr/dins.js CLAIM_SLOTS).
const int qrClaimSlots = 26;

/// One address of a wallet: its 48-byte diversifier and the owner tag notes to it carry.
class QrAddress {
  const QrAddress(this.index, this.d, this.addr);
  final int index;
  final Uint8List d;
  final Uint8List addr;
}

/// seed -> spend secret sk -> nullifier key nk. A view-only wallet holds nk and cannot spend.
class QrWalletKeys {
  QrWalletKeys._(this.seed, this.sk, this.nk);

  factory QrWalletKeys.fromSeed(Uint8List seed) {
    final s = Uint8List.fromList(qrNeed32(seed, 'seed'));
    final sk = qrSpendSecret(s);
    return QrWalletKeys._(s, sk, qrNullifierKey(sk));
  }

  final Uint8List seed;
  final Uint8List sk;
  final Uint8List nk;

  QrAddress address([int index = 0]) {
    final d = qrDiversifier(seed, index);
    return QrAddress(index, d, qrOwnerTag(nk, d));
  }

  /// Overwrite the secrets in place once the keys are no longer needed.
  void wipe() {
    seed.fillRange(0, seed.length, 0);
    sk.fillRange(0, sk.length, 0);
    nk.fillRange(0, nk.length, 0);
  }
}

Uint8List qrSpendSecret(Uint8List seed) => qrH('sk', [qrNeed32(seed, 'seed')]);

Uint8List qrNullifierKey(Uint8List sk) => qrH('nk', [qrNeed48(sk, 'sk')]);

Uint8List qrDiversifier(Uint8List seed, int index) => qrH('div', [qrNeed32(seed, 'seed'), qrU32le(index, 'diversifier')]);

/// The owner tag inside a note. Two addresses of one wallet share nk and are unlinkable.
Uint8List qrOwnerTag(Uint8List nk, Uint8List d) => qrH('addr', [qrNeed48(nk, 'nk'), qrNeed48(d, 'd')]);

/// The hidden asset tag every note carries inside its commitment. SHE is the first asset.
Uint8List qrAssetTag(String name) {
  final text = Uint8List.fromList(utf8.encode(name));
  if (text.isEmpty || text.length > 64) throw QrError('qr_asset_name');
  return qrH('asset', [Uint8List.fromList([text.length]), text]);
}

final Uint8List qrSheAsset = qrAssetTag('SHE');

/// The commitment of a note (value, asset, owner tag, rho, blind r).
Uint8List qrNoteCommit({required BigInt value, required Uint8List asset, required Uint8List addr, required Uint8List rho, required Uint8List r}) {
  return qrH('cm', [qrU64le(value, 'value'), qrNeed48(asset, 'asset'), qrNeed48(addr, 'addr'), qrNeed48(rho, 'rho'), qrNeed32(r, 'r')]);
}

Uint8List qrNullifier(Uint8List nk, Uint8List rho) => qrH('nf', [qrNeed48(nk, 'nk'), qrNeed48(rho, 'rho')]);

/// rho of output i of a transaction: public, and unique because nullifiers are unique.
Uint8List qrOutputRho(Uint8List nf0, Uint8List nf1, int i) {
  if (i != 0 && i != 1) throw QrError('qr_output_index');
  return qrH('rho', [qrNeed48(nf0, 'nf0'), qrNeed48(nf1, 'nf1'), Uint8List.fromList([i])]);
}

/// rho of lock slot j (0 to 15) or of a lock transaction's change note (16) (lock.js lockOutputRho).
Uint8List qrLockOutputRho(Uint8List nf0, Uint8List nf1, int j) {
  if (j < 0 || j > 16) throw QrError('qr_output_index');
  return qrH('lockRho', [qrNeed48(nf0, 'nf0'), qrNeed48(nf1, 'nf1'), Uint8List.fromList([j])]);
}

/// rho of what a Reserve action makes: 0 the lock's new commitment, 1 the note
/// (reserve_tx.js reserveRho).
Uint8List qrReserveRho(Uint8List lockNf, Uint8List noteNf, int i) {
  if (i != 0 && i != 1) throw QrError('qr_output_index');
  return qrH('rsvRho', [qrNeed48(lockNf, 'lockNf'), qrNeed48(noteNf, 'noteNf'), Uint8List.fromList([i])]);
}

/// The claim key secret of claim key `index`, from the spend secret.
Uint8List qrClaimKeySecret(Uint8List sk, [int index = 0]) => qrH('claimKey', [qrNeed48(sk, 'sk'), qrU32le(index, 'claim_key_index')]);

/// The claim key tag: all a miner or a node is given (C-1040).
Uint8List qrClaimKeyTag(Uint8List cks) => qrH('claimTag', [qrNeed48(cks, 'cks')]);

/// The hiding commitment a share carries, made afresh for every share with a new secret s.
Uint8List qrShareCommit(Uint8List ck, Uint8List s) => qrH('shareCm', [qrNeed48(ck, 'ck'), qrNeed32(s, 's')]);

/// A leaf of the claim tree: a share commitment and the credit the chain gave it.
Uint8List qrClaimLeaf(Uint8List commitment, BigInt amount) => qrH('claimLeaf', [qrNeed48(commitment, 'commitment'), qrU64le(amount, 'amount')]);

/// One per share, fixed by the claim key and the share's own secret, not linkable to the share.
Uint8List qrClaimNullifier(Uint8List cks, Uint8List s) => qrH('claimNf', [qrNeed48(cks, 'cks'), qrNeed32(s, 's')]);

/// rho of the note a claim mints, from its claim nullifiers, one a slot.
Uint8List qrClaimOutputRho(List<Uint8List> nfs) {
  if (nfs.length != qrClaimSlots) throw QrError('qr_tx_shape:nfs');
  return qrH('claimRho', [for (final n in nfs) qrNeed48(n, 'nf')]);
}
