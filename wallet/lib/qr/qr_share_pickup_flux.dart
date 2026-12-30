// The share pickup in Flux (Owner ruling C-1174): the wallet's pickup key for the miner, and the
// wallet picking its shares up from the pool by itself while it is open.
//
// The pickup key is public: the miner seals with it and can open nothing. It is given as text to
// copy or as a file, since it is long (3,649 characters). The pool is asked only once the user
// has said yes to hosts off this device seeing this device's address, the same yes My miner
// stats asks for, and only for the wallet's own worker tag.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../she_figure.dart';
import 'qr_keys.dart';
import 'qr_miner_stats.dart';
import 'qr_note_seal.dart';
import 'qr_share_pickup.dart';
import 'qr_share_pickup_box.dart';
import 'qr_suite.dart';

/// The wallet looks in its box on this cadence while it is open.
const Duration kQrPickupEvery = Duration(seconds: 60);

/// How often while the user is looking at Flux (Owner order C-1208c). One request at a time:
/// a look is never begun while another is in flight.
const Duration kQrPickupEveryOnFlux = Duration(seconds: 5);

/// The name the pickup key is saved under; the miner takes it with --pickup-key-file.
const String kQrPickupKeyFileName = 'pickup-key.txt';

const String kQrPickupAbout = 'Give this pickup key to your miner with the claim tag and the worker tag. The miner then leaves each share it finds at the pool, '
    'locked so that only this wallet can open it, and this wallet picks it up by itself. The pool cannot read it.';
const String kQrPickupNoTag = 'The wallet looks for your shares under its worker tag, shown below once the wallet is open.';
const String kQrPickupConsent = 'Shares are picked up once you say above that this wallet mined, and let the wallet ask the pool.';

/// What the user says yes to before a pool is asked: a pool is not a node, and sees other things.
const String kPoolConsentTitle = 'A pool will see your IP';
const String kPoolConsentWarning =
    'A pool that is not on this device sees this device\'s IP address and your worker tag each time the wallet asks it for your miner and your shares. '
    'It is sent no key, pay code or address of this wallet. Your yes holds on this device for whichever pool the wallet uses, now or later.';
const String kQrPickupLooking = 'Looking for shares at the pool.';
const String kQrPickupNone = 'No new shares at the pool.';
const String kQrPickupUnsupported = 'This pool does not keep shares for pickup. Bring in your miner\'s shares file with Import mined shares.';
const String kQrPickupBadAnswer = 'The pool\'s answer could not be read. Nothing was changed.';
const String kQrPickupNotKept = 'The shares could not be saved. The wallet will look again.';
const String kQrPickupDropped = 'The pool no longer holds some older shares. Bring in your miner\'s shares file with Import mined shares.';

/// What the wallet has picked up since it was opened.
String qrPickupGotNote(int shares) => shares == 1 ? 'Picked up 1 share from the pool.' : 'Picked up $shares shares from the pool.';

/// The name a cursor is kept under: the pool and the worker tag it is for.
String qrPickupCursorName(String poolAddress, String workerTag) => '${poolAddress.trim()}|$workerTag';

/// The wallet's claim tag; the claim key secret it is made from is cleared before this returns.
Uint8List _claimTagOf(QrWalletKeys keys) {
  final secret = qrClaimKeySecret(keys.sk);
  try {
    return qrClaimKeyTag(secret);
  } finally {
    secret.fillRange(0, secret.length, 0);
  }
}

/// Picks the wallet's shares up from the pool while the wallet is open.
class QrSharePickup extends ChangeNotifier {
  QrSharePickup({
    required QrWalletKeys keys,
    required this.import,
    required this.loadCursor,
    required this.saveCursor,
    this.importPage,
    this.fetch = qrPickupFetch,
    Duration every = kQrPickupEvery,
  })  : _every = every,
        _pickup = qrPickupKeys(keys.seed),
        _claimTag = _claimTagOf(keys) {
    // Made now: the secret halves are wiped when the wallet closes, the text is still shown.
    keyText = qrPickupKeyText(_pickup);
  }

  /// The wallet's own import of mined shares (it saves the wallet file).
  final Future<void> Function(String text) import;

  /// The saved cursor of a pool and worker tag (by [qrPickupCursorName]), or null.
  final QrPickupCursor? Function(String name) loadCursor;
  final Future<void> Function(String name, QrPickupCursor cursor) saveCursor;

  /// [import] and [saveCursor] in one save of the wallet file: the app gives it.
  final Future<void> Function(String text, String name, QrPickupCursor cursor)? importPage;
  final Future<QrMinerStatsAnswer> Function(Uri uri) fetch;
  Duration _every;

  final QrDeliveryKeys _pickup;
  final Uint8List _claimTag;

  /// The keys this pickup opens with, for a test of what is left of them once it is closed.
  @visibleForTesting
  QrDeliveryKeys get pickupKeys => _pickup;

  /// The pickup key as the miner takes it: public halves only.
  late final String keyText;

  String _tag = '', _pool = '';
  bool _consent = false, _aimed = false, _busy = false, _closed = false;
  int _aim = 0;
  Timer? _timer;

  /// Where the pickup stands, in words.
  String note = kQrPickupNoTag;

  /// Shares picked up since the wallet was opened.
  int picked = 0;

  /// The pool had dropped receipts before the wallet read them.
  bool dropped = false;

  /// Tell the pickup what to ask: the worker tag, the pool, and whether the user has said yes.
  /// Safe to call on every build: nothing happens unless one of the three changed.
  void aim({required String workerTag, required String poolAddress, required bool consent}) {
    if (_closed) return;
    if (_aimed && workerTag == _tag && poolAddress == _pool && consent == _consent) return;
    _aimed = true;
    _tag = workerTag;
    _pool = poolAddress;
    _consent = consent;
    _aim += 1;
    _timer?.cancel();
    _timer = null;
    dropped = false;
    if (workerTag.isEmpty) {
      note = kQrPickupNoTag;
    } else if (poolAddress.trim().isEmpty) {
      note = kQrMinerStatsNoPool;
    } else if (qrPickupUri(poolAddress, workerTag, 0) == null) {
      note = kQrMinerStatsBadPool;
    } else if (!consent) {
      note = kQrPickupConsent;
    } else {
      note = kQrPickupLooking;
      _timer = Timer.periodic(_every, (_) => unawaited(read()));
      scheduleMicrotask(() => unawaited(read()));
    }
    // Never during a build.
    scheduleMicrotask(_tell);
  }

  /// Ask at another pace from now on. Safe to call on every build: nothing happens unless the
  /// pace changed. No look is begun here; the next one comes when the new time is up.
  void pace(Duration every) {
    if (_closed || every == _every) return;
    _every = every;
    if (_timer == null) return;
    _timer!.cancel();
    _timer = Timer.periodic(_every, (_) => unawaited(read()));
  }

  void _tell() {
    if (!_closed) notifyListeners();
  }

  /// Look in the box once. Does nothing while a look is in flight or nothing may be asked.
  Future<void> read() async {
    if (_busy || _closed || _timer == null) return;
    final aim = _aim, tag = _tag, pool = _pool;
    final name = qrPickupCursorName(pool, tag);
    _busy = true;
    String? said;
    final together = importPage;
    Future<void> take(Future<void> Function() keep) async {
      // Nothing goes into a wallet that was closed while the pool was being asked.
      if (_closed) throw QrError('qr_pickup_not_kept');
      try {
        await keep();
      } catch (_) {
        throw QrError('qr_pickup_not_kept');
      }
    }

    try {
      final got = await qrPickupReadBox(
        fetch: fetch,
        poolAddress: pool,
        workerTag: tag,
        keys: _pickup,
        claimTag: _claimTag,
        cursor: loadCursor(name),
        import: (text) => take(() => import(text)),
        page: together == null ? null : (text, c) => take(() => aim == _aim ? together(text, name, c) : import(text)),
        // A look that began under another worker tag or pool keeps no cursor: the app holds one
        // cursor, and it is the one of what is asked now. Nor does a closed wallet's.
        saved: (c) async {
          if (aim == _aim && !_closed) await saveCursor(name, c);
        },
      );
      if (aim == _aim) {
        picked += got.shares;
        if (got.dropped) dropped = true;
        said = picked > 0 ? qrPickupGotNote(picked) : kQrPickupNone;
      }
    } on QrError catch (e) {
      said = switch (e.reason) {
        'qr_pickup_no_answer' => kQrMinerStatsNoPoolAnswer,
        'qr_pickup_unsupported' => kQrPickupUnsupported,
        'qr_pickup_not_kept' => kQrPickupNotKept,
        _ => kQrPickupBadAnswer,
      };
    } catch (_) {
      said = kQrPickupNotKept;
    } finally {
      _busy = false;
      // Closed while this look was in flight: the keys were left for it, and go now.
      if (_closed) _wipe();
    }
    if (_closed || aim != _aim || said == null) return;
    note = said;
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    // The secret halves of the pickup key do not outlive the open wallet. A look in flight still
    // holds them: it wipes them when it ends.
    if (!_busy) _wipe();
    super.dispose();
  }

  void _wipe() {
    _pickup.wipe();
    _claimTag.fillRange(0, _claimTag.length, 0);
  }
}

/// Save the pickup key as a file the miner can read. True when it was saved.
Future<bool> qrPickupSaveKeyFile(String keyText) async {
  final bytes = Uint8List.fromList(utf8.encode('$keyText\n'));
  final mobile = Platform.isAndroid || Platform.isIOS;
  final path = await FilePicker.platform.saveFile(dialogTitle: 'Save pickup key', fileName: kQrPickupKeyFileName, bytes: mobile ? bytes : null);
  if (path == null) return false;
  if (!mobile) await File(path).writeAsBytes(bytes, flush: true);
  return true;
}

/// The pickup section of Flux: the key to copy or save, and where the pickup stands.
class QrPickupSection extends StatefulWidget {
  const QrPickupSection({super.key, required this.pickup, this.saveKeyFile = qrPickupSaveKeyFile});

  /// The open wallet's pickup, or null while no wallet is open.
  final QrSharePickup? pickup;
  final Future<bool> Function(String keyText) saveKeyFile;

  @override
  State<QrPickupSection> createState() => _QrPickupSectionState();
}

class _QrPickupSectionState extends State<QrPickupSection> {
  String? _done;

  Future<void> _save(String keyText) async {
    String said;
    try {
      said = await widget.saveKeyFile(keyText) ? 'Saved as $kQrPickupKeyFileName' : 'Not saved';
    } catch (_) {
      said = 'The file could not be saved';
    }
    if (mounted) setState(() => _done = said);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.pickup;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SheText('Pickup key', style: TextStyle(fontWeight: FontWeight.w600)),
        const SheText(kQrPickupAbout),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              key: const Key('qr-pickup-key-copy'),
              onPressed: p == null
                  ? null
                  : () {
                      Clipboard.setData(ClipboardData(text: p.keyText));
                      setState(() => _done = 'Copied');
                    },
              child: const SheText('Copy pickup key'),
            ),
            OutlinedButton(
              key: const Key('qr-pickup-key-save'),
              onPressed: p == null ? null : () => unawaited(_save(p.keyText)),
              child: const SheText('Save as a file'),
            ),
          ],
        ),
        if (_done != null) SheText(_done!, key: const Key('qr-pickup-key-done')),
        if (p != null)
          ListenableBuilder(
            listenable: p,
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SheText(p.note, key: const Key('qr-pickup-note')),
                if (p.dropped) const SheText(kQrPickupDropped, key: Key('qr-pickup-dropped')),
              ],
            ),
          ),
      ],
    );
  }
}
