import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;
import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart' show visibleForTesting;

import 'package:path/path.dart' as p;

import 'qr/qr_closest.dart';
import 'qr/qr_outbox.dart';
import 'qr/qr_state_cut.dart' show qrPlainOfBytes;
import 'qr/qr_state_lean.dart';
import 'qr/qr_state_text.dart';
import 'qr/qr_worker_tag_rule.dart';
import 'shear_closure.dart';
import 'shear_public_confirm.dart';
import 'shear_identity.dart';
import 'shear_ledger.dart';
import 'shear_lock.dart';
import 'shear_reserve.dart';
import 'shear_vortex.dart';
import 'shear_shewall.dart';
import 'shear_password_key.dart';
import 'shear_shewall_acl.dart';
import 'shear_view_key.dart' show moveToEmptyPlace;
import 'shear_sodium.dart' show ShearSealedBytes;
export 'shear_shewall.dart' show shewallName;

const kMinWalletPasswordLen = 8;

/// Sessions saved before a live v11 genesis carry the laptop stub book
/// (height 20). One scrub drops that cache. The fee-wallet key stays.
const kLiveBookCacheGen = 1;

/// Drop a cached tip, genesis, notes, and opened proofs from a session that
/// has not been scrubbed. Identity, dests, and the password envelope stay.
Map<String, dynamic> scrubStaleBookCache(Map<String, dynamic> plain) {
  final gen = (plain['bookCacheGen'] as num?)?.toInt() ?? 0;
  if (gen >= kLiveBookCacheGen) return plain;
  final next = Map<String, dynamic>.from(plain);
  next['sealedHeight'] = 0;
  next.remove('chainGenesis');
  next['txs'] = <dynamic>[];
  next['openedProofs'] = <dynamic>[];
  next['notes'] = <dynamic>[];
  next['pendingMerges'] = <dynamic>[];
  next['notesCovered'] = 0;
  next['bodyScanTo'] = 0;
  next.remove('bodyLeaves');
  next['bookCacheGen'] = kLiveBookCacheGen;
  return next;
}

/// Stamp of the isolate that last sealed and wrote shewall. Differs from the
/// UI isolate when [ShearSession.persist] ran off-UI.
String debugSessionPersistStamp = '';

/// Stamp of the isolate that last opened the session envelope.
String debugSessionUnlockStamp = '';

/// Stamp of the isolate that last read session.json. Differs from the UI
/// isolate when [ShearSession.loadOrCreate] parsed the file in [Isolate.run].
String debugSessionLoadStamp = '';

/// Times a save of this isolate's sessions decrypted the disk copy of the
/// session file (to join its stealth dests). Tests read the change.
int debugSessionDiskCopyOpens = 0;

/// Stamp of the isolate that last read and decoded the disk copy of the
/// session file for a save. Differs from the UI isolate when the save's
/// read runs off the follow path.
String debugSessionDiskReadStamp = '';

/// True while archive rows are being parsed off the UI isolate.
bool debugArchiveHydrateScheduled = false;

/// Stamp of the isolate that last parsed an archive. Differs from the UI isolate.
String debugArchiveHydrateStamp = '';

/// Rows the last off-UI parse produced, and the first row after normalisation.
int debugArchiveHydrateRows = 0;
String debugArchiveHydrateFirst = '';
String debugArchiveHydrateFirstFrom = '';
BigInt? debugArchiveHydrateFirstUnits;

/// Parse untrusted archive rows off the UI isolate. Nanos and coinbase defaults
/// are resolved here. The caller only copies the normalized rows onto the ledger.
Map<String, dynamic> hydrateArchiveEnvelope(List<dynamic> rows) {
  final txs = <Map<String, dynamic>>[];
  for (final row in rows) {
    if (row is! Map) continue;
    txs.add(ShearTx.fromJson(Map<String, dynamic>.from(row)).toJson());
  }
  final first = txs.isEmpty ? null : txs.first;
  return <String, dynamic>{
    'txs': txs,
    'stamp': identityHashCode(Isolate.current).toString(),
    'rows': txs.length,
    'first': first == null ? '' : first['id']?.toString() ?? '',
    'firstFrom': first == null ? '' : first['from']?.toString() ?? '',
    'firstUnits': first == null ? null : first['units'],
  };
}

List<ShearTx> _txsFromHydrated(List<dynamic> rows) {
  // VS20-1 / S20-2: the rows are ShearTx.toJson output, read back as written
  // (units, merge and every other field).
  return <ShearTx>[
    for (final row in rows)
      if (row is Map) ShearTx.fromJson(Map<String, dynamic>.from(row)),
  ];
}

Future<void> applyUserArchiveOffUi(ShearLedger ledger, Map<String, dynamic> archive) async {
  final rows = archive['txs'];
  debugArchiveHydrateScheduled = true;
  try {
    final opened = await Isolate.run(
      () => hydrateArchiveEnvelope(rows is List ? rows : const <dynamic>[]),
    );
    debugArchiveHydrateStamp = opened['stamp'] as String;
    debugArchiveHydrateRows = (opened['rows'] as num?)?.toInt() ?? 0;
    debugArchiveHydrateFirst = opened['first']?.toString() ?? '';
    debugArchiveHydrateFirstFrom = opened['firstFrom']?.toString() ?? '';
    debugArchiveHydrateFirstUnits = jsonUnits(opened['firstUnits']);
    final hydrated = opened['txs'];
    final dests = ((archive['dests'] as List?) ?? const []).map((e) => e.toString()).toList();
    ledger.replaceFromBackup(
      address: dests.isNotEmpty ? dests.first : '',
      pendingNanos: BigInt.zero,
      txs: _txsFromHydrated(hydrated is List ? hydrated : const <dynamic>[]),
      destCount: (archive['destCount'] as num?)?.toInt(),
      destIndex: (archive['destIndex'] as num?)?.toInt(),
    );
    ledger.restoreDests(dests);
    ledger.restoreStealthDests(archive['stealth']);
    final g = archive['chainGenesis']?.toString() ?? '';
    ledger.restoreSealedTip((archive['sealedHeight'] as num?)?.toInt() ?? 0, genesis: g);
  } finally {
    debugArchiveHydrateScheduled = false;
  }
}

/// Read session.json. Production calls this from [Isolate.run].
Map<String, dynamic> _readSessionFile(String path) {
  final stamp = identityHashCode(Isolate.current).toString();
  final f = File(path);
  if (!f.existsSync()) return {'stamp': stamp, 'missing': true};
  // The file's own fields are all the lock screen needs: its content is read as it is opened ([_openForUnlock]).
  // No part of a stopped save is cleared here: that a file looks like a wallet says nothing of its content, and a part
  // may be the last whole copy there is. Only a file that was opened shows it ([ShearSession.unlock]).
  if (_sealedFileFields(f) case final fields?) return {'stamp': stamp, 'json': fields};
  final raw = f.readAsStringSync();
  if (raw.trim().isEmpty) return {'stamp': stamp, 'empty': true};
  final decoded = jsonDecode(raw);
  if (decoded is Map) {
    return {'stamp': stamp, 'json': Map<String, dynamic>.from(decoded), 'mark': _markOfText(raw, decoded)};
  }
  return {'stamp': stamp};
}

// Where the content of a sealed file starts in its first bytes, as every wallet has written it; -1 for another file.
int _contentStart(Uint8List first) {
  const name = ',"ct":"';
  final at = latin1.decode(first).indexOf(name);
  return at < 0 ? -1 : at + name.length;
}

// The end of the base64 text from `from` on: where another byte stands.
int _contentEnd(Uint8List b, int from) {
  for (var i = from; i < b.length; i++) {
    final c = b[i];
    if (!(c >= 0x41 && c <= 0x5a || c >= 0x61 && c <= 0x7a || c >= 0x30 && c <= 0x39 || c == 0x2b || c == 0x2f || c == 0x3d)) return i;
  }
  return -1;
}

// The fields of a sealed file but its content, from what stands before and after that; null when it is not one.
Map<String, dynamic>? _fieldsAround(Uint8List before, Uint8List after) {
  try {
    final j = jsonDecode('${utf8.decode(before)}${utf8.decode(after)}');
    return j is Map<String, dynamic> && j['kind'] == ShearLock.kind && j.remove('ct') == '' ? j : null;
  } on FormatException {
    return null;
  }
}

const int _fieldsRoom = 4096; // more than the fields before or after the content take

// The fields of the sealed file `f` without its content, which is not read. Null for a file of another form.
Map<String, dynamic>? _sealedFileFields(File f) {
  final raf = f.openSync();
  try {
    final length = raf.lengthSync();
    final first = raf.readSync(length < _fieldsRoom ? length : _fieldsRoom);
    final from = _contentStart(first);
    if (from < 0) return null;
    final start = length > 2 * _fieldsRoom ? length - _fieldsRoom : from;
    raf.setPositionSync(start);
    final last = raf.readSync(length - start);
    final end = _contentEnd(last, 0);
    return end < 0 ? null : _fieldsAround(Uint8List.sublistView(first, 0, from), Uint8List.sublistView(last, end));
  } finally {
    raf.closeSync();
  }
}

/// Whether `f` is a sealed wallet file by its own fields; its content is neither read nor proved here.
bool isSealedWalletFile(File f) => _sealedFileFields(f) != null;

// The sealed file `f` with its content outside the Dart heap ([ShearSealedBytes], which the caller frees) and its
// mark. Null for a file of another form: it is read as text, as every file was.
({Map<String, dynamic> env, SessionFileMark mark, ShearSealedBytes content})? _readSealed(File f, {void Function()? whenRead}) {
  final raf = f.openSync();
  final ShearSealedBytes room;
  try {
    room = ShearSealedBytes.room(raf.lengthSync());
  } catch (_) {
    raf.closeSync();
    rethrow;
  }
  var kept = false;
  try {
    final all = room.bytes;
    try {
      for (var at = 0; at < all.length;) {
        final n = raf.readIntoSync(all, at, at + (1 << 20) < all.length ? at + (1 << 20) : all.length);
        if (n <= 0) return null;
        at += n;
      }
    } finally {
      raf.closeSync();
    }
    whenRead?.call();
    final head = Uint8List.fromList(Uint8List.sublistView(all, 0, all.length < _fieldsRoom ? all.length : _fieldsRoom));
    final from = _contentStart(head);
    final end = from < 0 ? -1 : _contentEnd(all, from);
    if (end < 0 || all.length - end > _fieldsRoom) return null;
    final env = _fieldsAround(Uint8List.sublistView(head, 0, from), Uint8List.fromList(Uint8List.sublistView(all, end)));
    if (env == null) return null;
    final mark = (length: all.length, head: latin1.decode(head.length > kSessionMarkBytes ? Uint8List.sublistView(head, 0, kSessionMarkBytes) : head));
    final content = room.unbase64(from, end);
    if (content == null) return null;
    kept = true;
    return (env: {...env, 'ct': content}, mark: mark, content: content);
  } finally {
    if (!kept) room.free();
  }
}

// The mark of a file by its text, or null when its start does not hold this seal's nonce and tag: those alone say
// that a file is this one.
SessionFileMark? _markOfText(String raw, Map<dynamic, dynamic> env) {
  for (var i = 0; i < raw.length; i++) {
    if (raw.codeUnitAt(i) >= 0x80) return null; // its length in bytes is not that of its text
  }
  final mark = (length: raw.length, head: raw.length > kSessionMarkBytes ? raw.substring(0, kSessionMarkBytes) : raw);
  return _marksSeal(mark, env) ? mark : null;
}

bool _marksSeal(SessionFileMark mark, Map<dynamic, dynamic> env) {
  final nonce = env['nonce'], mac = env['mac'];
  return nonce is String &&
      mac is String &&
      nonce.isNotEmpty &&
      mac.isNotEmpty &&
      mark.head.contains('"nonce":"$nonce"') &&
      mark.head.contains('"mac":"$mac"');
}

/// W53: the unlock failure for a session file that opens with the password
/// but whose content this wallet cannot read.
const String kErrSessionUnreadable = 'session_unreadable';

/// W53: what the lock screen says for [kErrSessionUnreadable]. No path.
const String kSessionUnreadableText =
    'This wallet file opened, but its content could not be read. Nothing was changed.';

/// The unlock failure when the wallet file is not there, or cannot be read, as the password is entered: a drive or
/// a cloud folder that is away, a file another program holds. The wallet stays locked, nothing is written, and the
/// next try reads the file again.
const String kErrSessionFileAway = 'session_file_away';

/// The unlock failure when the wallet file is there and is none any more: damaged, or cut short.
const String kErrSessionDamaged = 'session_file_damaged';

/// The unlock failure when the device had too little memory for the wallet file.
const String kErrSessionNoMemory = 'session_no_memory';

/// What the lock screen says for [kErrSessionDamaged]. No path.
const String kSessionDamagedText =
    'The wallet file is damaged and cannot be opened. Nothing was changed or deleted. Keep the file. Your backup, shewall.bin and its password, can restore the wallet.';

/// What the lock screen says for [kErrSessionNoMemory]. No path.
const String kSessionNoMemoryText =
    'There was not enough memory to open the wallet file. Nothing was changed or deleted. Close other programs and try again.';

/// What the lock screen says in place of a wrong password when a part of a stopped save lies beside the file
/// ([sessionPartsBeside]): a file whose content was changed fails just as a wrong password does.
const String kSessionPasswordOrDamagedText =
    'This password does not open the wallet file. Try it again. If you are sure of it, the file may be damaged: leave the wallet\'s folder as it is, nothing was deleted, and use your backup.';

/// What is said when a wallet file could not be read for the unlock (the message of its FormatException), or null
/// for any other failure.
String? sessionFileFaultText(String message) => switch (message) {
      kErrSessionFileAway => kSessionFileAwayText,
      kErrSessionDamaged => kSessionDamagedText,
      kErrSessionNoMemory => kSessionNoMemoryText,
      _ => null,
    };

// Which of the three `e` is, thrown while the wallet file was read.
FormatException _fileFault(Object e) => FormatException(switch (e) {
      OutOfMemoryError() => kErrSessionNoMemory,
      FormatException() || TypeError() => kErrSessionDamaged,
      _ => kErrSessionFileAway,
    });

/// What the lock screen says for [kErrSessionFileAway]. No path.
const String kSessionFileAwayText =
    'The wallet file cannot be found or read just now. Nothing was changed, and no new wallet was made. Check the drive or folder the file is kept in, then try again.';

/// Argon open of a session envelope. Production calls this from [Isolate.run].
///
/// [key] is a kept key ([ShearLockKey.toWire]); it opens [env] without a
/// derivation when [env] was sealed with it, else the key is derived from
/// [password]. The result's 'key' is the key that opened it (memory only).
Future<Map<String, dynamic>> openSessionEnvelope(
  Map<String, dynamic> env,
  String password, {
  Map<String, String>? key,
  Map<String, dynamic>? Function(Uint8List clear)? read,
}) async {
  final d0 = ShearLock.debugDerivations;
  final ({Map<String, dynamic> plain, ShearLockKey key}) opened;
  try {
    opened = await ShearLock.openKeeping(env, password, key: ShearLockKey.fromWire(key), read: read);
  } on SecretBoxAuthenticationError {
    // W53: only the MAC check failing is a wrong password.
    throw const FormatException('wrong_password');
  }
  return <String, dynamic>{
    'plain': opened.plain,
    'stamp': identityHashCode(Isolate.current).toString(),
    'derivations': ShearLock.debugDerivations - d0,
    'key': opened.key.toWire(),
  };
}

// The wallet's state in what `holder` was read into, as text and in the lean form (qr_state_lean.dart), `as` said:
// so the UI isolate never holds it as maps.
void _stateAsText(Map<dynamic, dynamic> holder, Map<String, dynamic> Function(Map<String, dynamic> state) as) {
  final state = holder['qrState'];
  if (state is Map) holder['qrState'] = QrStateText.of(as(qrLeanState(Map<String, dynamic>.from(state))));
}

// `env` without its content ('ct') is what the lock screen has of the file at `path`: the file is read now.
Future<Map<String, dynamic>> _openForUnlock(Map<String, dynamic> env, String password, String path) async {
  var use = env;
  SessionFileMark? mark;
  ShearSealedBytes? content;
  try {
    if (!env.containsKey('ct')) {
      try {
        final file = File(path);
        if (_readSealed(file) case final read?) {
          content = read.content;
          use = read.env;
          mark = _marksSeal(read.mark, read.env) ? read.mark : null;
        } else {
          // The bytes first: a file with none, as one of a folder that is away may show, is no damaged one, and
          // bytes that are no text are.
          final all = file.readAsBytesSync();
          if (all.isEmpty) throw const FileSystemException('empty');
          final raw = utf8.decode(all);
          use = Map<String, dynamic>.from(jsonDecode(raw) as Map);
          if (use['kind'] != ShearLock.kind || use['ct'] is! String) throw const FormatException('not a sealed file');
          mark = _markOfText(raw, use);
        }
      } catch (e) {
        throw _fileFault(e);
      }
    }
    final Map<String, dynamic> opened;
    try {
      opened = await openSessionEnvelope(use, password, read: qrPlainOfBytes);
    } on FormatException catch (e) {
      // Told with the refusal, as it is known here, off the screen's thread ([sessionRefusedBesidePart]).
      if (e.message != 'wrong_password' || !sessionPartsBeside(path)) rethrow;
      throw const _RefusedBesidePart();
    }
    if (opened['plain'] case final Map<dynamic, dynamic> plain) _stateAsText(plain, (state) => state);
    return {...opened, 'mark': mark, 'parts': sessionPartsBeside(path)};
  } finally {
    content?.free();
  }
}

/// Argon seal of a session envelope. Does not touch the file. Production calls
/// this from [Isolate.run]; [ShearSession.persist] writes only if this call is
/// still the latest, so a slow seal cannot put an older biometrics flag back.
///
/// [key] is the key kept since unlock for [password] (owner card 25 Nov:
/// derive once per unlock): the seal reuses its salt with a fresh nonce. With
/// no Argon2id key kept (first save, password change, a legacy file) a new
/// salt and key are derived. The result's 'key' is the key it sealed with.
/// `outside`: as [ShearLock.sealWith] has it.
Future<Map<String, dynamic>> sealSessionEnvelope(
  Map<String, dynamic> plain,
  String password,
  bool bio, {
  Map<String, String>? key,
  bool outside = false,
}) async {
  final d0 = ShearLock.debugDerivations;
  var use = ShearLockKey.fromWire(key);
  if (use == null || use.kdf != ShearLock.kdfArgon2id) {
    use = await ShearLock.deriveKey(password);
  }
  final env = Map<String, dynamic>.from(await ShearLock.sealWith(plain, use, outside: outside));
  env['biometricsBound'] = bio;
  return <String, dynamic>{
    'env': env,
    'stamp': identityHashCode(Isolate.current).toString(),
    'derivations': ShearLock.debugDerivations - d0,
    'key': use.toWire(),
  };
}

/// One save's read of the disk copy, its stealth union and its seal.
/// Production calls this from [Isolate.run], so the isolate that follows the
/// chain never reads or decodes the session file for a save.
///
/// A file another writer sealed is opened and its stealth dests are joined
/// with this wallet's (a dest that exists only on disk is never dropped); a
/// file of another identity refuses the save. [passwordKey] and [diskKey]
/// are the keys kept for [password] and [diskPassword] (null: derive).
///
/// [last] is the write this session last made for this identity and
/// [lastStealth] the stealth map that write held. While the file on disk
/// still is that write it is not read or opened again, and [lastStealth]
/// stands for its map (it holds every dest an earlier open joined).
Future<Map<String, dynamic>> sealSessionSave({
  required String path,
  required Map<String, dynamic> plain,
  required String password,
  required bool bio,
  String? diskPassword,
  Map<String, String>? passwordKey,
  Map<String, String>? diskKey,
  Map<String, String>? sealKey,
  SessionFileMark? last,
  Map<String, String> lastStealth = const {},
  bool keepDiskVpnPlan = false,
  Object? lastVpnPlan,
  bool outside = false,
}) async {
  final stamp = identityHashCode(Isolate.current).toString();
  // The Privacy VPN plan on disk, when the disk copy is known: a save that does not own the
  // plan (ShearSession.claimPrivacyVpn) writes that one back, never its own.
  // No file yet: no plan on disk either.
  var diskVpnPlanKnown = !(File(path).existsSync() && File(path).lengthSync() > 0);
  Object? diskVpnPlan;
  var derivations = 0;
  var opens = 0;
  var read = false;
  final union = <String, String>{};
  final file = File(path);
  // What stands there now: the write goes over that and over nothing else ([_writeWhole]).
  final saw = _standsAt(file);
  ShearSealedBytes? content;
  try {
    if (file.existsSync() && file.lengthSync() > 0) {
      if (last != null && sessionFileIs(file, last)) {
        union.addAll(lastStealth);
        diskVpnPlanKnown = true;
        diskVpnPlan = lastVpnPlan;
      } else {
        read = true;
        final sealed = _readSealed(file);
        content = sealed?.content;
        final decoded = sealed?.env ?? jsonDecode(file.readAsStringSync());
        if (decoded is Map && decoded['kind'] == ShearLock.kind) {
          final env = Map<String, dynamic>.from(decoded);
          // The disk copy opens with the key kept since unlock when this
          // wallet wrote it (no derivation); a copy another writer sealed
          // derives.
          var first = password;
          var firstKey = passwordKey;
          String? second = (diskPassword == null || diskPassword == password) ? null : diskPassword;
          var secondKey = diskKey;
          // During a password change the disk is still sealed with the old
          // one: when the kept key is that file's key, it is tried first.
          if (second != null && ShearLockKey.fromWire(diskKey)?.opens(env) == true) {
            first = second;
            firstKey = diskKey;
            second = password;
            secondKey = passwordKey;
          }
          Map<String, dynamic> opened;
          try {
            opened = await openSessionEnvelope(env, first, key: firstKey);
          } catch (_) {
            final other = second;
            if (other == null) rethrow;
            opened = await openSessionEnvelope(env, other, key: secondKey);
          }
          opens++;
          final n = opened['derivations'];
          if (n is int) derivations += n;
          final raw = opened['plain'];
          if (raw is! Map) throw StateError('session_merge_refused');
          final diskId = raw['address']?.toString() ?? '';
          final mine = plain['address']?.toString() ?? '';
          if (diskId.isNotEmpty && mine.isNotEmpty && diskId != mine) {
            throw StateError('session_merge_refused');
          }
          diskVpnPlanKnown = true;
          diskVpnPlan = raw['privacyVpnPlan'];
          final diskStealth = raw['stealth'];
          if (diskStealth is Map) {
            for (final e in diskStealth.entries) {
              union[e.key.toString()] = e.value.toString();
            }
          }
        }
      }
    }
  } finally {
    content?.free();
  }
  final mineStealth = plain['stealth'];
  if (mineStealth is Map) {
    for (final e in mineStealth.entries) {
      union[e.key.toString()] = e.value.toString();
    }
  }
  final merged = Map<String, dynamic>.from(plain);
  if (union.isNotEmpty) merged['stealth'] = union;
  if (keepDiskVpnPlan && diskVpnPlanKnown) {
    if (diskVpnPlan is Map) {
      merged['privacyVpnPlan'] = diskVpnPlan;
    } else {
      merged.remove('privacyVpnPlan');
    }
  }
  final sealed = await sealSessionEnvelope(merged, password, bio, key: sealKey, outside: outside);
  final m = sealed['derivations'];
  if (m is int) derivations += m;
  return <String, dynamic>{
    ...sealed,
    'derivations': derivations,
    'stealth': union,
    'vpnPlan': merged['privacyVpnPlan'],
    'saw': saw,
    'diskOpens': opens,
    'diskRead': read ? stamp : '',
  };
}

// What [ShearSession.privacyVpnPlanOnDisk] reads, away from the screen's thread. `kept`: what was last seen stays
// (the file is being written, cannot be read, or still is the one of `seen`). `mark`: the file `plan` is of.
Future<({bool kept, bool tried, SessionFileMark? mark, Map<String, dynamic>? plan})> _planOnDisk(
    String target, String password, Map<String, String> key, SessionFileMark? seen) async {
  const stays = (kept: true, tried: false, mark: null, plan: null);
  var fd = -1;
  RandomAccessFile? winLock;
  // Let go as soon as the bytes are read: a save waits for it.
  void letGo() {
    if (fd >= 0) ShearSession._unlockSessionLock(fd);
    fd = -1;
    winLock?.closeSync(); // the lock goes with it
    winLock = null;
  }

  ShearSealedBytes? content;
  var tried = false;
  try {
    final f = File(target);
    final SessionFileMark mark;
    final Map<String, dynamic> env;
    try {
      if (!Platform.isWindows) {
        fd = ShearSession._tryOpenSessionLock('$target.lock');
        if (fd < 0) return stays;
      } else {
        winLock = File('$target.lock').openSync(mode: FileMode.append);
        winLock!.lockSync(FileLock.exclusive);
      }
      mark = sessionFileMarkOf(f);
      if (seen != null && mark == seen) return stays;
      final sealed = _readSealed(f, whenRead: letGo);
      content = sealed?.content;
      if (sealed != null) {
        env = sealed.env;
      } else {
        final decoded = jsonDecode(f.readAsStringSync());
        if (decoded is! Map || decoded['kind'] != ShearLock.kind) return (kept: false, tried: false, mark: null, plan: null);
        env = Map<String, dynamic>.from(decoded);
      }
    } on FormatException {
      return (kept: false, tried: false, mark: null, plan: null);
    } catch (_) {
      return stays;
    } finally {
      letGo();
    }
    // Not tried again until the file changes, and never a derivation here.
    if (ShearLockKey.fromWire(key)?.opens(env) != true) return (kept: false, tried: false, mark: mark, plan: null);
    tried = true;
    final opened = await openSessionEnvelope(env, password, key: key);
    final raw = opened['plain'];
    final pp = raw is Map ? raw['privacyVpnPlan'] : null;
    return (kept: false, tried: true, mark: mark, plan: pp is Map ? Map<String, dynamic>.from(pp) : null);
  } catch (_) {
    return (kept: false, tried: tried, mark: null, plan: null);
  } finally {
    content?.free();
  }
}

// The isolate hops of a save, as top-level functions: each closure carries
// its arguments only, never the session.
Future<Map<String, dynamic>> _sealSaveOff({
  required String path,
  required Map<String, dynamic> plain,
  required String password,
  required bool bio,
  String? diskPassword,
  Map<String, String>? passwordKey,
  Map<String, String>? diskKey,
  Map<String, String>? sealKey,
  SessionFileMark? last,
  Map<String, String> lastStealth = const {},
  bool keepDiskVpnPlan = false,
  Object? lastVpnPlan,
}) =>
    shearKeyOff(() => sealSessionSave(
          path: path,
          plain: plain,
          password: password,
          bio: bio,
          diskPassword: diskPassword,
          passwordKey: passwordKey,
          diskKey: diskKey,
          sealKey: sealKey,
          last: last,
          lastStealth: lastStealth,
          keepDiskVpnPlan: keepDiskVpnPlan,
          lastVpnPlan: lastVpnPlan,
          outside: true, // [ShearSession._persistQueued] frees it
        ));

Future<SessionFileMark> _writeOff(String target, Map<String, dynamic> env, SessionFileMark over) =>
    Isolate.run(() => writeSessionFile(target, env, over: over));

/// LAG-6: wallet-file key derivations (Argon2id, or PBKDF2 for a legacy file)
/// made for sessions of this isolate, wherever the derivation ran. Tests read
/// the change across an unlock or a save.
int _keyDerivations = 0;

void _countDerivations(Map<String, dynamic> result) {
  final n = result['derivations'];
  if (n is int) _keyDerivations += n;
}

/// Tests: runs after the session file is opened for a write, before the
/// bytes go in (a kill or a full disk in that window).
void Function()? debugSessionWriteHook;

/// Tests: runs after writeSessionFile renames the session into place and fsyncs
/// that directory (non-Windows). Production leaves this null.
void Function()? debugSessionDirFsyncHook;


/// fsync the directory so the rename itself is durable (WH-R12-3).
void fsyncSessionDirectory(String dirPath) {
  debugSessionDirFsyncHook?.call();
  if (Platform.isWindows) return;
  final libc = openPosixLibc();
  final flags = posixOpenFlagsHere();
  final openDir = libc.lookupFunction<Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>), int Function(Pointer<Utf8>, int, int)>('open');
  final fsyncFd = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('fsync');
  final closeFd = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
  final native = dirPath.toNativeUtf8();
  try {
    // O_RDONLY (0) | O_DIRECTORY for this platform.
    final fd = openDir(native, flags.directory, 0);
    if (fd < 0) throw StateError('dir_fsync');
    try {
      if (fsyncFd(fd) != 0) throw StateError('dir_fsync');
    } finally {
      closeFd(fd);
    }
  } finally {
    calloc.free(native);
  }
}

/// Mode 0600 on [path] through libc chmod(2): the same mode the two chmod
/// subprocesses per save set, without starting a process. A failure is
/// ignored, as theirs was.
void _chmodOwnerOnly(String path) {
  if (Platform.isWindows) return;
  try {
    final chmod = openPosixLibc().lookupFunction<Int32 Function(Pointer<Utf8>, Uint32), int Function(Pointer<Utf8>, int)>('chmod');
    final native = path.toNativeUtf8();
    try {
      chmod(native, 384);
    } finally {
      calloc.free(native);
    }
  } catch (_) {}
}

// Makes `file`, empty and the owner's alone to read, before a byte goes in: made by the write itself it would be
// readable by others on the computer for as long as the write takes, and for good when the program ends in the
// middle of it. On Windows it has the rights of its folder, which is in the user's own profile, as the wallet
// file has.
void _makeOwnerOnly(File file) {
  if (Platform.isWindows) return;
  if (file.existsSync()) file.deleteSync();
  final libc = openPosixLibc();
  final flags = posixOpenFlagsHere();
  final openFd = libc.lookupFunction<Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>), int Function(Pointer<Utf8>, int, int)>('open');
  final closeFd = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
  final native = file.path.toNativeUtf8();
  try {
    final fd = openFd(native, flags.rdwr | flags.creat, 384);
    if (fd < 0) throw FileSystemException('session_part', file.path);
    closeFd(fd);
  } finally {
    calloc.free(native);
  }
}

// The parts of stopped saves beside the wallet file `target`.
List<File> _sessionParts(String target) {
  final name = RegExp('^${RegExp.escape(p.basename(target))}\\.\\d+\\.\\d+\\.tmp\$');
  return [
    for (final f in Directory(p.dirname(target)).listSync(followLinks: false))
      if (f is File && name.hasMatch(p.basename(f.path))) f,
  ];
}

class _RefusedBesidePart extends FormatException {
  const _RefusedBesidePart() : super('wrong_password');
}

/// Whether an unlock was refused for its password while a part of a stopped save lay beside the wallet file.
bool sessionRefusedBesidePart(Object e) => e is _RefusedBesidePart;

/// Whether a part of a stopped save lies beside the wallet file `path`.
bool sessionPartsBeside(String path) {
  try {
    return _sessionParts(ShearSession._resolvedSessionPath(path)).isNotEmpty;
  } catch (_) {
    return false;
  }
}

// Whether the part `f` is of no use to anybody: one of the wallet that `key` just opened, by its salt, which every save
// takes over; or one cut short in its content (or before anything was written), which no password opens. Any other
// stays: it may be the last whole copy of a wallet that stood here before, or it can not be told what it is.
bool _partIsOver(File f, ShearLockKey key) {
  final raf = f.openSync();
  final Uint8List first;
  final int length;
  try {
    length = raf.lengthSync();
    if (length == 0) return true;
    first = raf.readSync(length < _fieldsRoom ? length : _fieldsRoom);
    final from = _contentStart(first);
    if (from < 0 || !latin1.decode(first).startsWith('{"kind":"${ShearLock.kind}"')) return false;
    // Cut in its content: nothing but the content's own letters up to the end.
    var rest = _contentEnd(first, from) < 0;
    raf.setPositionSync(first.length);
    for (var at = first.length; rest && at < length;) {
      final more = raf.readSync(1 << 20);
      if (more.isEmpty) return false;
      rest = _contentEnd(more, 0) < 0;
      at += more.length;
    }
    if (rest) return true;
  } finally {
    raf.closeSync();
  }
  try {
    final fields = _sealedFileFields(f);
    return fields != null && key.opens(fields);
  } catch (_) {
    return false; // no salt that reads, or a way of the key this wallet does not know
  }
}

// Whether the sealed file at `path` has the content `ct`: that one was opened, and not another that stands there now.
bool _fileHolds(String path, Object? ct) {
  try {
    final j = jsonDecode(File(path).readAsStringSync());
    return ct is String && j is Map && j['ct'] == ct;
  } catch (_) {
    return false;
  }
}

/// Clears what writes of the wallet file `path` left beside it when their program ended in the middle: each a
/// whole copy of the wallet, sealed. Only once that file was opened with its password: until then nothing says that
/// it is whole, and a part may be the last copy there is. Every wallet writes under the lock beside the file, so with that lock held
/// here no such file is one that is being written, by this wallet or by another window on the same file. The
/// lock is only tried: while another wallet writes nothing is cleared, and the next opening looks again.
/// `key` ([ShearLockKey.toWire]) opened the file: only what [_partIsOver] knows to be of no use goes.
void clearSessionParts(String path, Map<String, String> key) {
  final opened = ShearLockKey.fromWire(key);
  if (opened == null) return;
  try {
    final target = ShearSession._resolvedSessionPath(path);
    if (_sessionParts(target).isEmpty) return;
    var fd = -1;
    RandomAccessFile? lock;
    if (Platform.isWindows) {
      lock = File('$target.lock').openSync(mode: FileMode.append);
    } else {
      fd = ShearSession._tryOpenSessionLock('$target.lock');
      if (fd < 0) return;
    }
    try {
      lock?.lockSync(FileLock.exclusive);
      for (final f in _sessionParts(target)) {
        try {
          if (_partIsOver(f, opened)) f.deleteSync();
        } on FileSystemException {
          // This one stays; the others go.
        }
      }
    } finally {
      lock?.closeSync(); // the lock goes with it
      if (fd >= 0) ShearSession._unlockSessionLock(fd);
    }
  } catch (_) {
    // Held by another wallet, or not to be had: a wallet opens all the same.
  }
}

/// What one write put on disk: the file's length and its first bytes. The
/// first bytes hold that write's salt, random 96-bit nonce and tag, so no
/// other write of this file has them.
typedef SessionFileMark = ({int length, String head});

/// How much of the file's start a [SessionFileMark] keeps.
const int kSessionMarkBytes = 512;

/// Whether [file] still is the write [mark] names. A read that fails is no.
bool sessionFileIs(File file, SessionFileMark mark) {
  RandomAccessFile? raf;
  try {
    if (mark.head.isEmpty || file.lengthSync() != mark.length) return false;
    raf = file.openSync();
    return latin1.decode(raf.readSync(mark.head.length)) == mark.head;
  } catch (_) {
    return false;
  } finally {
    raf?.closeSync();
  }
}

/// The mark of [file] as it stands (what [sessionFileIs] compares). A file
/// that is absent or cannot be read has an empty mark, which no file is.
SessionFileMark sessionFileMarkOf(File file) {
  RandomAccessFile? raf;
  try {
    final length = file.lengthSync();
    raf = file.openSync();
    final take = length < kSessionMarkBytes ? length : kSessionMarkBytes;
    return (length: length, head: latin1.decode(raf.readSync(take)));
  } catch (_) {
    return (length: 0, head: '');
  } finally {
    raf?.closeSync();
  }
}

/// A save refused because another process wrote the session file since this
/// session loaded it (CA-R12-1).
const String kErrSessionChanged = 'session_changed';

/// A save refused because another file came to stand where this wallet's is, or where nothing was, while it was made.
const String kErrSessionOther = 'session_other_file';

/// Whether a save failed for another wallet's file, or one with another password, in the place of this one's.
bool sessionSaveMetOther(Object? e) =>
    e is StateError && (e.message == kErrSessionOther || e.message == 'session_merge_refused') || e is FormatException && e.message == 'wrong_password';

/// What the user is told then. No path.
const String kSessionOtherText =
    'Another wallet file, or one with another password, now stands where this wallet is kept. It was not touched, and this wallet is NOT saved.';

/// The mark of no file at all.
const SessionFileMark kNoSessionFile = (length: -1, head: '');

/// `over`: what is known to stand at `path` ([kNoSessionFile]: nothing). Anything else there is left as it is, and
/// the write is refused with [kErrSessionOther]. Null: whatever stands there is replaced.
SessionFileMark writeSessionFile(String path, Map<String, dynamic> env, {SessionFileMark? over}) =>
    // The same bytes writeStringSync wrote (UTF-8 of the JSON envelope).
    _writeWhole(path, over: over, env.values.any((v) => v is ShearSealedBytes) ? _envelopePieces(env) : [utf8.encode(jsonEncode(env))]);

// The bytes of jsonEncode(env), a content that stands outside the Dart heap in small pieces.
Iterable<Uint8List> _envelopePieces(Map<String, dynamic> env) sync* {
  var head = '{';
  for (final e in env.entries) {
    final name = '$head${jsonEncode(e.key)}:';
    head = ',';
    if (e.value case final ShearSealedBytes sealed) {
      yield utf8.encode('$name"');
      yield* sealed.base64Pieces();
      yield utf8.encode('"');
    } else {
      yield utf8.encode('$name${jsonEncode(e.value)}');
    }
  }
  yield utf8.encode('}');
}

// Moves the finished `tmp` to `path`. The last look at what stands there is as near to the move as it can be. Where
// nothing stood, the move itself is refused by the system when something does; over an earlier file, another one that
// comes in the moment between the look and the move is not seen.
void _putOver(File tmp, String path, SessionFileMark? over) {
  if (over == null) {
    tmp.renameSync(path);
    return;
  }
  final now = _standsAt(File(path));
  // One that went away meanwhile is no other file: the place is empty.
  if (now != kNoSessionFile) {
    if (now != over) throw StateError(kErrSessionOther);
    tmp.renameSync(path);
    return;
  }
  switch (moveToEmptyPlace(tmp.path, path)) {
    case true:
      return;
    case false:
      throw StateError(kErrSessionOther);
    case null:
      // A disk that knows no such move (FAT, some shares, Android): the name is taken first, only if it is free.
      // Stopped in between, an empty file is left, and an empty file is written over as any other of this wallet.
      try {
        File(path).createSync(exclusive: true);
      } on PathExistsException {
        throw StateError(kErrSessionOther);
      }
      tmp.renameSync(path);
  }
}

/// Tests only: called at each look at what stands at a place, to stand for a file that another program holds.
@visibleForTesting
void Function()? debugSessionLookHook;

// What stands at `file` now. One that is there and can not be read (a virus scanner holds it) throws what the system
// says: that is no other wallet's file, and the save is tried again. Its time is no part of it: a program that only
// touches the file changes nothing.
SessionFileMark _standsAt(File file) {
  if (!file.existsSync()) return kNoSessionFile;
  debugSessionLookHook?.call();
  final raf = file.openSync();
  try {
    final length = raf.lengthSync();
    return (length: length, head: latin1.decode(raf.readSync(length < kSessionMarkBytes ? length : kSessionMarkBytes)));
  } finally {
    raf.closeSync();
  }
}

// Writes the bytes of `pieces` to `path`, whole or not at all.
SessionFileMark _writeWhole(String path, Iterable<Uint8List> pieces, {SessionFileMark? over}) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  // The whole new session goes to a temp file of this writer's own, is
  // flushed, then replaces the old one: a kill or a full disk mid-write
  // leaves the last sealed session whole (CA-R11-1).
  final tmp = File('$path.$pid.${identityHashCode(Isolate.current)}.tmp');
  var length = 0;
  final head = BytesBuilder();
  try {
    _makeOwnerOnly(tmp);
    final raf = tmp.openSync(mode: FileMode.write);
    try {
      debugSessionWriteHook?.call();
      for (final piece in pieces) {
        raf.writeFromSync(piece);
        length += piece.length;
        final room = kSessionMarkBytes - head.length;
        if (room > 0) head.add(piece.length > room ? piece.sublist(0, room) : piece);
      }
      raf.flushSync();
    } finally {
      raf.closeSync();
    }
    _putOver(tmp, path, over);
  } finally {
    if (tmp.existsSync()) tmp.deleteSync();
  }
  _chmodOwnerOnly(path);
  fsyncSessionDirectory(file.parent.path);
  return (length: length, head: latin1.decode(head.takeBytes()));
}

// ---- The outbox's files (qr/qr_outbox.dart), each sealed as the wallet file is, with its key ----

/// How old a file no transaction names must be before it is cleared: a younger one may be of a transaction
/// about to be named, by this wallet or by another window on the same file.
const Duration kOutboxOrphanAge = Duration(minutes: 10);

/// Each file is padded to a multiple of this before it is sealed: how long a transaction is tells its kind
/// (a claim of mined credit says that this wallet mines), and the size of a file is there for anybody who has
/// the disk. All of today's kinds fit in one.
const int kOutboxPad = 1 << 20;

// What a file holds: the sealing's head, a line of JSON, then the sealed bytes as they are (not as text). Sealed
// is the length of the transaction (4 bytes, the lowest first), the transaction, and zeros up to the next
// multiple of [kOutboxPad]. A file of v11.3.0's test builds is JSON altogether, with no line end in it.
const int _newline = 0x0a;

Future<Uint8List> _outboxSealed(Uint8List bytes, ShearLockKey key) async {
  final whole = (4 + bytes.length + kOutboxPad - 1) ~/ kOutboxPad * kOutboxPad;
  final clear = Uint8List(whole);
  ByteData.sublistView(clear).setUint32(0, bytes.length, Endian.little);
  clear.setAll(4, bytes);
  final (:head, :ct) = await ShearLock.sealBytes(clear, key);
  return (BytesBuilder(copy: false)
        ..add(utf8.encode(jsonEncode(head)))
        ..addByte(_newline)
        ..add(ct))
      .takeBytes();
}

// The transaction in the file `raw`; null when `key` is not the one it is sealed with. It throws for a file that
// is damaged.
Future<Uint8List?> _outboxOpened(Uint8List raw, ShearLockKey key) async {
  final cut = raw.indexOf(_newline);
  final head = jsonDecode(utf8.decode(cut < 0 ? raw : Uint8List.sublistView(raw, 0, cut))) as Map<String, dynamic>;
  if (!key.opens(head)) return null;
  if (cut < 0) return base64Decode((await ShearLock.openKeeping(head, '', key: key)).plain['bytes'] as String);
  final clear = await ShearLock.openBytes(head, Uint8List.sublistView(raw, cut + 1), key);
  final length = ByteData.sublistView(clear).getUint32(0, Endian.little);
  return Uint8List.sublistView(clear, 4, 4 + length);
}

/// Seals `bytes` with `key`, padded, and writes them to `path` as the wallet file is written; the answer is
/// their hash. Production calls this from [Isolate.run], as the three below.
Future<String> writeOutboxFile(String path, Uint8List bytes, Map<String, String> key) async {
  final use = ShearLockKey.fromWire(key);
  if (use == null) throw StateError('session_key');
  _writeWhole(path, [await _outboxSealed(bytes, use)]);
  return qrOutboxHash(bytes);
}

/// The bytes at `path` whose hash is `hash`; null when there is no such file, it is damaged, another key
/// sealed it or it holds other bytes. No key is derived for it.
Future<Uint8List?> readOutboxFile(String path, String hash, Map<String, String> key) async {
  final file = File(path);
  if (!file.existsSync()) return null;
  final raw = file.readAsBytesSync();
  final use = ShearLockKey.fromWire(key);
  try {
    final bytes = use == null ? null : await _outboxOpened(raw, use);
    return bytes != null && qrOutboxHash(bytes) == hash ? bytes : null;
  } catch (_) {
    return null;
  }
}

/// Clears the files of `folder` not named in `keep` that are older than [kOutboxOrphanAge], what a stopped
/// write left included.
void clearOutboxFolder(String folder, Set<String> keep) {
  final dir = Directory(folder);
  if (!dir.existsSync()) return;
  final before = DateTime.now().subtract(kOutboxOrphanAge);
  for (final f in dir.listSync().whereType<File>()) {
    if (keep.contains(p.basename(f.path))) continue;
    try {
      if (f.lastModifiedSync().isBefore(before)) f.deleteSync();
    } on FileSystemException {
      // Another window may have it open or gone: the next start looks again.
    }
  }
}

/// After a change of password: the files of `folder` that `old` opens, sealed again with `key`. One that
/// can not be is left as it is, and gives no bytes from then on.
Future<void> resealOutboxFolder(String folder, Map<String, String> old, Map<String, String> key) async {
  final dir = Directory(folder), was = ShearLockKey.fromWire(old), now = ShearLockKey.fromWire(key);
  if (was == null || now == null || !dir.existsSync()) return;
  for (final f in dir.listSync().whereType<File>()) {
    if (f.path.endsWith('.tmp')) continue;
    try {
      final bytes = await _outboxOpened(f.readAsBytesSync(), was);
      if (bytes != null) _writeWhole(f.path, [await _outboxSealed(bytes, now)]);
    } catch (_) {
      // Left as it is.
    }
  }
}

// Off the UI isolate. Each is a function of its own, so what the isolate is sent is its arguments and never
// the session.
Future<String> _outboxWriteOff(String path, Uint8List bytes, Map<String, String> key) => Isolate.run(() => writeOutboxFile(path, bytes, key));
Future<Uint8List?> _outboxReadOff(String path, String hash, Map<String, String> key) => Isolate.run(() => readOutboxFile(path, hash, key));
Future<void> _outboxClearOff(String folder, Set<String> keep) => Isolate.run(() => clearOutboxFolder(folder, keep));
Future<void> _outboxResealOff(String folder, Map<String, String> old, Map<String, String> key) => Isolate.run(() => resealOutboxFolder(folder, old, key));

// The outbox of a session: a folder beside the wallet file, one file for each transaction, named by a hash
// only this wallet's seed gives. Not in the wallet file, which is written anew at every block, and in no
// backup ([ShearSession.fluxBackup]).
class _SessionOutbox implements QrOutbox {
  _SessionOutbox(this._session);
  final ShearSession _session;

  String _nameOf(String id) {
    final ident = _session.identity;
    if (ident == null) throw StateError('session_locked');
    return Hmac(sha256, ident.seedBytes).convert(utf8.encode('shear-outbox-v1:$id')).toString();
  }

  String _pathOf(String id) => p.join(_session._outboxFolder, _nameOf(id));

  @override
  Future<String> write(String id, Uint8List bytes) => _session._outboxTurn(() async {
        if (_session.dryRun) throw StateError('session_dry_run');
        final key = await _session._outboxKey();
        return _outboxWriteOff(_pathOf(id), bytes, key);
      });

  @override
  Future<Uint8List?> read(String id, String hash) => _session._outboxTurn(() async => _outboxReadOff(_pathOf(id), hash, await _session._outboxKey()));

  @override
  Future<void> delete(String id) => _session._outboxTurn(() async {
        if (_session.dryRun) return;
        final file = File(_pathOf(id));
        if (await file.exists()) await file.delete();
      });

  @override
  Future<void> keepOnly(Set<String> ids) => _session._outboxTurn(() async {
        if (_session.dryRun) return;
        final folder = _session._outboxFolder;
        if (Directory(folder).existsSync()) await _outboxClearOff(folder, {for (final id in ids) _nameOf(id)});
      });
}

String? walletPasswordError(String password, {String? confirm}) {
  final pw = password;
  if (pw.isEmpty) return 'empty';
  if (pw.length < kMinWalletPasswordLen) return 'too_short';
  if (confirm != null && pw != confirm) return 'mismatch';
  return null;
}

/// Design Q3 at login: the tip at the first run with merge records is fixed
/// from then on, and only that first run marks the legacy stuck notes.
void noteLegacyMergeOnLogin(ShearSession session, ShearLedger ledger) {
  final first = session.rememberedLegacyMergeTip == null;
  session.rememberedLegacyMergeTip ??= ledger.bookTip;
  ledger.noteLegacyMergeUpgrade(session.rememberedLegacyMergeTip!, first: first);
}

/// Tests only: runs before each session file write; a throw is a failed save.
@visibleForTesting
Future<void> Function()? debugSessionPersistWriteHook;

class ShearSession {
  ShearSession({File? store}) : store = store ?? defaultStore() {
    _peek();
  }

  /// Kind only. The full envelope is parsed in [loadOrCreate] off the UI isolate.
  /// Decoding remembered txs here is the short jank on load.
  void _peek() {
    if (!store.existsSync()) return;
    RandomAccessFile? raf;
    try {
      raf = store.openSync();
      final n = raf.lengthSync();
      final take = n > 512 ? 512 : n;
      if (take < 1) return;
      final head = utf8.decode(raf.readSync(take), allowMalformed: true);
      if (head.contains('"kind"') && head.contains(ShearLock.kind)) {
        sealed = true;
        biometricsEnabled = head.contains('"biometricsBound":true') ||
            head.contains('"biometricsBound": true');
        legacyBiometrics = head.contains('"biometricsEnabled":true') ||
            head.contains('"biometricsEnabled": true');
      }
    } catch (_) {
    } finally {
      raf?.closeSync();
    }
  }

  final File store;
  ShearIdentity? identity;
  /// Biometric unlock is on: a password was sealed behind an OS-bound
  /// biometric check (W56). Persisted as `biometricsBound`.
  bool biometricsEnabled = false;

  /// The file was written before W56 with biometrics on (`biometricsEnabled`):
  /// that build kept a token and a wrap of the password in the plain secure
  /// store. They are deleted at start, not migrated; the flag is not carried.
  bool legacyBiometrics = false;
  /// Committed Closure send path. Not written as continuumSendPath.
  /// A new session opens on Connect bare. A stored Shear VPN tunnel string opens Connect bare.
  String closureSendMode = kClosureModeBare;
  /// Connect bare own node. Empty uses the public node when [publicNodeConsent].
  String ownNodeUrl = '';
  /// Pool address typed in My pool. Its check sends no dest of this wallet.
  String poolAddress = '';

  /// The worker tag the user set in Flux for a miner on a pool (pasted, or a random one); empty
  /// while the wallet is on its own tag, which is made from the seed and is not kept here
  /// (lib/qr/qr_worker_tag.dart).
  String fluxWorkerTag = '';

  /// Where the wallet stands in its box of sealed share receipts at the pool (C-1174): the
  /// pool and worker tag it is for, the box's name and the last number read. Nothing secret.
  Map<String, dynamic>? fluxPickup;

  /// The user's answer to "Has this wallet mined?" (C-1205). While it is yes the open wallet
  /// picks its shares up from the pool and claims them by itself. No by default: a wallet that
  /// never mined asks no pool for shares.
  bool fluxMined = false;

  /// Remembered public-node choice. Survives restart until Settings changes it.
  bool publicNodeConsent = false;

  /// True after the first-run screen or a Settings change. A revoke stays false
  /// for [publicNodeConsent] and does not ask again on the next launch.
  bool publicNodeChoiceMade = false;

  /// Design 5.7. The old public-node consent is not this answer.
  bool remoteWarningAck = false;

  /// The user's yes, on this device, to ask a pool for this wallet's miner and its shares: the
  /// pool then sees this device's address and the worker tag. Its own question, apart from the
  /// yes to a remote node; kept in this file, never in a backup (C-1243).
  bool fluxPoolAck = false;
  bool darkMode = false;

  /// When true, a waiting send from this wallet may be resent at a higher
  /// levy without asking. Destinations and amounts stay the same. When false,
  /// each send asks. This is a choice on this wallet, not a network flag.
  bool rbfEverySend = false;
  List<String> rememberedDests = const [];
  /// Own stealth dests keyed by the dest, value the public ephemeral key
  /// (dest -> ephPub hex). The shared secret is rebuilt from the view key
  /// on load, never stored.
  Map<String, String> rememberedStealth = const {};
  List<Map<String, dynamic>> rememberedTxs = const [];
  int rememberedDestCount = 1;
  int rememberedDestIndex = 0;
  int rememberedSealedHeight = 0;
  /// True after unlock scrubbed a pre-genesis book that is not on disk yet.
  bool bookCacheNeedsPersist = false;
  /// Opened proofs for this wallet. `{k: commit|R|z, n: nanos}`.
  List<Map<String, dynamic>> rememberedOpenedProofs = const [];
  /// Verified notes already accepted on this device. Encoded the same way the
  /// credit follow encodes byte fields. A restart paints from this list.
  List<Map<String, dynamic>> rememberedNotes = const [];
  List<Map<String, dynamic>> rememberedLockDebitRows = const [];
  int rememberedNotesCovered = 0;

  /// Send-merge records (merges posted and not yet settled), beside the notes
  /// they reserve. Cleared wherever the notes are.
  List<Map<String, dynamic>> rememberedMerges = const [];

  /// The verified tip when the send-merge records arrived (design Q3); fixed once set.
  int? rememberedLegacyMergeTip;

  /// Ruling 6 body scan: on once the node had no notes route, and the
  /// highest height whose proven body this book has scanned. Saved with the
  /// notes it found.
  bool rememberedBodyProof = false;
  int rememberedBodyScanTo = 0;

  /// Restore questions, sealed in this file. Absent until a restore asks them.
  bool rememberedRestore = false;

  /// The new chain's wallet state (lib/qr/qr_wallet_sync.dart toJson), sealed in this file.
  /// Kept as text, as the open wallet hands it over and as it is read from the file: a save, and opening the
  /// wallet, only pass it on ([qrStateText]). Whoever asks for the state itself gets it decoded, from then on
  /// the state.
  Map<String, dynamic>? get qrState {
    final text = _qrText;
    if (text != null) {
      _qrMap = text.decode();
      _qrText = null;
    }
    return _qrMap;
  }

  set qrState(Map<String, dynamic>? state) {
    _qrMap = state;
    _qrText = null;
  }

  /// [qrState] as text.
  QrStateText? get qrStateText => _qrText ?? (_qrMap == null ? null : QrStateText.of(_qrMap!));

  set qrStateText(QrStateText? state) {
    _qrText = state;
    _qrMap = null;
  }

  Map<String, dynamic>? _qrMap;
  QrStateText? _qrText;

  /// Nodes of the new chain the user named, as host:port.
  List<String> qrNodes = const [];

  /// The token launchpad's creator secret (R167, R09 section 2.4), 96 hex digits, sealed in this
  /// file; empty until a creator phrase is made or entered. The phrase itself is never kept.
  String launchpadCreator = '';

  /// The pairing code of the Shear Privacy VPN app on this device (24 characters of its
  /// alphabet), sealed in this file; empty until paired. It only lets this wallet ask that app,
  /// on the loopback address, to show or switch its tunnel.
  String privacyVpnCode = '';

  /// The Privacy VPN vortice's billing plan: the anonymous credit secret, the rate agreed to,
  /// the monthly cap and spend, and a receipt not yet counted. Sealed in this file; null until
  /// the vortice first opens. Read by qr_privacy_vpn_billing.dart; written only while this
  /// session owns it ([claimPrivacyVpn]).
  Map<String, dynamic>? privacyVpnPlan;
  int? rememberedBirthHeight;
  bool rememberedHasMined = false;
  int? rememberedRestoreScanStart;

  /// Chain rows saved in this file. Keys and addresses are not a book, and
  /// neither is a restore's start: a cursor that still sits just below the
  /// saved start has read no block.
  bool get heldChainBook =>
      rememberedNotes.isNotEmpty ||
      rememberedTxs.isNotEmpty ||
      rememberedMerges.isNotEmpty ||
      rememberedBodyScanTo > _restoreFloor;

  int get _restoreFloor {
    final start = rememberedRestoreScanStart;
    return rememberedRestore && start != null && start > 1 ? start - 1 : 0;
  }
  /// The proven lock leaf rows the cursor covers (null: not saved).
  Map<String, dynamic>? rememberedBodyLeaves;
  String? rememberedChainGenesis;
  Map<String, dynamic>? rememberedReserve;
  List<Vortice> deployedVortices = const [];
  bool sealed = false;
  Map<String, dynamic>? _envelope;

  // The mark of the file [_envelope] was read from.
  SessionFileMark? _envelopeMark;
  /// The password the file on disk is sealed with (and that opens it). A
  /// change moves it only inside the write queue, once the reseal landed
  /// (X3, WH4-P2-1).
  String? _password;
  /// Owner card (25 Nov, "Derive once per unlock"): the wallet-file key,
  /// derived when the wallet was opened (or at its first save, or a password
  /// change), kept beside [_password] and only for [_keyFor]. Memory only.
  Map<String, String>? _keyWire;
  String? _keyFor;
  int _persistGen = 0;

  /// The key kept for [password], or null (a key is never used under
  /// another password).
  Map<String, String>? _keptKey(String? password) =>
      (password != null && _keyFor == password) ? _keyWire : null;

  void _keepKey(Object? wire, String password) {
    if (wire is! Map) return;
    _keyWire = Map<String, String>.from(wire);
    _keyFor = password;
  }

  void _dropKey() {
    _keyWire = null;
    _keyFor = null;
  }

  /// The key the follow worker opens the session file with, so its open
  /// derives nothing (memory only: the worker removes it from its spec with
  /// the password).
  Map<String, String>? get fileKeyForWorker => _keptKey(_password);

  /// LAG-6: key derivations made for sessions of this isolate (tests).
  static int get debugKeyDerivations => _keyDerivations;

  bool get needsPasswordSet => !sealed;
  bool get needsUnlock => sealed && identity == null;
  String? get password => _password;

  static String macPath(String home) =>
      '$home/Library/Application Support/Shear/session.json';

  /// The app id of the release install.
  static const kAndroidAppId = 'com.shear.shear_wallet';

  static List<int> _ownCmdline() {
    try {
      return File('/proc/self/cmdline').readAsBytesSync();
    } catch (_) {
      return const [];
    }
  }

  /// The package name in an Android process's cmdline, or null when it does
  /// not hold one.
  static String? androidPackageOf(List<int> cmdline) {
    // Android names an app process after its package, with ":name" added
    // for a named process; the rest of the buffer is NUL bytes.
    final end = cmdline.indexOf(0);
    final raw = String.fromCharCodes(end < 0 ? cmdline : cmdline.sublist(0, end));
    final colon = raw.indexOf(':');
    final name = colon < 0 ? raw : raw.substring(0, colon);
    return _androidPackage.hasMatch(name) ? name : null;
  }

  static final _androidPackage = RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$');

  /// The session file of the Android app with id [package]: its own sandbox,
  /// so a build with an id suffix never names the release install's folder.
  /// The release id gives the path it always had.
  static String androidStorePath(String? package) =>
      '/data/user/0/${package ?? kAndroidAppId}/files/Shear/session.json';

  static File defaultStore() {
    if (Platform.isWindows) {
      final root = Platform.environment['APPDATA'] ?? '.';
      return File(p.join(root, 'Shear', 'session.json'));
    }
    if (Platform.isAndroid) {
      return File(androidStorePath(androidPackageOf(_ownCmdline())));
    }
    final home = Platform.environment['HOME'] ?? '.';
    if (Platform.isMacOS || Platform.isIOS) {
      return File(macPath(home));
    }
    return File(p.join(home, '.shear', 'session.json'));
  }

  Future<ShearIdentity?> loadOrCreate() async {
    if (identity != null && sealed && _password != null) return identity;
    if (!store.existsSync()) {
      identity = createIdentity();
      sealed = false;
      _envelope = null;
      _password = null;
      _dropKey();
      return identity;
    }
    await Future<void>.delayed(Duration.zero);
    final wire = await Isolate.run(() => _readSessionFile(store.path));
    debugSessionLoadStamp = wire['stamp']?.toString() ?? '';
    if (wire['missing'] == true || wire['empty'] == true) {
      identity = createIdentity();
      sealed = false;
      _envelope = null;
      _password = null;
      _dropKey();
      return identity;
    }
    final decoded = wire['json'];
    if (decoded is! Map) {
      throw const FormatException('plaintext_session');
    }
    final j = Map<String, dynamic>.from(decoded);
    if (j['kind'] == ShearLock.kind) {
      sealed = true;
      _envelope = j;
      _envelopeMark = wire['mark'] as SessionFileMark?;
      identity = null;
      _password = null;
      _dropKey();
      biometricsEnabled = j['biometricsBound'] == true;
      legacyBiometrics = j['biometricsEnabled'] == true;
      return null;
    }
    throw const FormatException('plaintext_session');
  }

  /// A session file with content is already on disk at [store].
  /// A locked wallet whose file is away just now is stored all the same: nothing is made or imported in its place.
  bool get hasStoredWallet {
    if (needsUnlock) return true;
    try {
      final f = File(store.path);
      return f.existsSync() && f.lengthSync() > 0;
    } catch (_) {
      return false;
    }
  }

  Future<void> setPassword(String password, {String? confirm}) async {
    final err = walletPasswordError(password, confirm: confirm);
    if (err != null) throw FormatException(err);
    // A stored wallet is opened (unlocked), never replaced by a new identity
    // (WH-R11-1, CA-R11-2).
    if (identity == null && hasStoredWallet) throw StateError('wallet_exists');
    // An opened wallet changing its password: the file on disk is still
    // sealed with the old one until this save lands.
    final previous = _password;
    final reseal = sealed && previous != null && identity != null && previous != password;
    if (reseal) {
      // X3 (WH4-P2-1): the reseal is one write in the queue. A save queued
      // before it seals with the password on disk (the old one); the reseal
      // opens the disk with that password and seals with the new one; the
      // new password becomes current only once that write landed, inside
      // the queue, so a save queued after it seals with whichever password
      // the disk then has (W21). A failed reseal changes nothing.
      // The outbox's files follow in the same turn of theirs, so none is written with the old key after.
      await _outboxTurn(() async {
        final old = _keptKey(previous);
        await _persist(reseal: password);
        final key = _keptKey(password);
        if (old == null || key == null || dryRun) return;
        // The new password is on disk: nothing here makes the change a failed one.
        try {
          final folder = _outboxFolder;
          if (Directory(folder).existsSync()) await _outboxResealOff(folder, old, key);
        } catch (_) {
          // Those files give no bytes from now on.
        }
      });
      return;
    }
    // The password is set only once the file is saved. A save that fails
    // leaves the wallet as it was, so a wallet with no file never asks for
    // an unlock.
    final wasSealed = sealed;
    final hadIdentity = identity != null;
    final envelope = _envelope;
    identity ??= createIdentity();
    _password = password;
    sealed = true;
    try {
      await _persist();
    } catch (_) {
      sealed = wasSealed;
      _password = previous;
      _envelope = envelope;
      if (!hadIdentity) identity = null;
      if (previous != password) _dropKey();
      rethrow;
    }
  }

  Future<ShearIdentity> unlock(String password) async {
    if (password.isEmpty) {
      throw const FormatException('empty');
    }
    if (_envelope == null) {
      await Future<void>.delayed(Duration.zero);
      final Map<String, dynamic> wire;
      try {
        wire = await Isolate.run(() => _readSessionFile(store.path));
      } catch (e) {
        throw _fileFault(e);
      }
      debugSessionLoadStamp = wire['stamp']?.toString() ?? '';
      final decoded = wire['json'];
      if (decoded is Map && decoded['kind'] == ShearLock.kind) {
        _envelope = Map<String, dynamic>.from(decoded);
        _envelopeMark = wire['mark'] as SessionFileMark?;
        sealed = true;
        biometricsEnabled = decoded['biometricsBound'] == true;
        legacyBiometrics = decoded['biometricsEnabled'] == true;
      }
    }
    final env = _envelope;
    if (env == null) {
      // Sealed: there is a wallet, whose file is not to be had just now.
      throw FormatException(sealed ? kErrSessionFileAway : 'password_not_set');
    }
    // W53 (platform walk): only the envelope's MAC check failing is a wrong
    // password. Any other failure to open or to read the content is
    // kErrSessionUnreadable; nothing is written either way.
    final Map<String, dynamic> opened;
    try {
      final path = store.path;
      opened = await shearKeyOff(() => _openForUnlock(env, password, path));
      _countDerivations(opened);
    } on FormatException catch (e) {
      if (e.message == 'wrong_password' || sessionFileFaultText(e.message) != null) rethrow;
      throw const FormatException(kErrSessionUnreadable);
    } on OutOfMemoryError {
      throw const FormatException(kErrSessionNoMemory);
    } catch (_) {
      throw const FormatException(kErrSessionUnreadable);
    }
    debugSessionUnlockStamp = opened['stamp'] as String;
    final plainRaw = opened['plain'];
    if (plainRaw is! Map) throw const FormatException(kErrSessionUnreadable);
    try {
      _applyPlain(Map<String, dynamic>.from(plainRaw));
    } catch (e) {
      identity = null;
      if (e is FormatException && e.message.startsWith('shewall_reset_required')) rethrow;
      throw const FormatException(kErrSessionUnreadable);
    }
    _password = password;
    // The key that opened the file: every save until lock or a password
    // change seals with it (owner card 25 Nov, derive once per unlock).
    _keepKey(opened['key'], password);
    sealed = true;
    // The first save need not open the file again to learn what was just read from it, as long as it still is
    // that file ([sealSessionSave]): with a file of an older wallet that is the most of a save.
    final stealth = plainRaw['stealth'];
    _lastWrite = env.containsKey('ct') ? _envelopeMark : opened['mark'] as SessionFileMark?;
    _lastWriteAt = _resolvedSessionPath(store.path);
    _lastWriteFor = plainRaw['address']?.toString();
    _lastWriteStealth = stealth is Map ? {for (final e in stealth.entries) e.key.toString(): e.value.toString()} : const {};
    _lastWriteVpnPlan = plainRaw['privacyVpnPlan'];
    // The sealed text is not kept while the wallet is open: a later unlock reads the file.
    _envelope = null;
    _envelopeMark = null;
    // The file is whole: it was opened, and its content read.
    if (opened['parts'] == true) await _clearPartsOf(store.path, env['ct'], Map<String, String>.from(opened['key'] as Map));
    return identity!;
  }

  // Off the UI isolate. `ct`: the content that was opened, when it was read before the password came.
  static Future<void> _clearPartsOf(String path, Object? ct, Map<String, String> key) => Isolate.run(() {
        if (ct == null || _fileHolds(path, ct)) clearSessionParts(path, key);
      });

  /// The write a caller depends on (a merge record before its body leaves):
  /// returns once a write that holds this state is on disk, even when a newer
  /// persist superseded this one; throws when none lands in time.
  Future<void> persistDurable() async {
    if (dryRun) return;
    final target = _persistGen + 1;
    await persist();
    final until = DateTime.now().add(const Duration(seconds: 30));
    while (_writtenGen < target) {
      // A session locked while waiting has not made this state durable.
      if (!sealed || _password == null || identity == null) throw StateError('session_locked');
      if (DateTime.now().isAfter(until)) throw StateError('session_persist');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Where the open wallet keeps the bytes of what it hands in (qr/qr_outbox.dart).
  QrOutbox get qrOutbox => _SessionOutbox(this);

  String get _outboxFolder => '${_resolvedSessionPath(store.path)}.sends';

  // The key of the outbox's files: the wallet file's own, kept since the unlock. A wallet file still under
  // the older derivation is sealed with the current one first, so the file and these have the same key.
  Future<Map<String, String>> _outboxKey() async {
    Map<String, String>? kept() {
      final key = _keptKey(_password);
      return ShearLockKey.fromWire(key)?.kdf == ShearLock.kdfArgon2id ? key : null;
    }

    if (!sealed || _password == null || identity == null) throw StateError('session_locked');
    final key = kept();
    if (key != null) return key;
    await persistDurable();
    return kept() ?? (throw StateError('session_key'));
  }

  // One use of the outbox's files at a time. Kept beside the session, not in it, as [_saveStates] is.
  static final Expando<Future<void>> _outboxTails = Expando<Future<void>>();
  Future<T> _outboxTurn<T>(Future<T> Function() work) async {
    final before = _outboxTails[this], turn = Completer<void>(), mine = turn.future;
    _outboxTails[this] = mine;
    if (before != null) await before;
    try {
      return await work();
    } finally {
      if (identical(_outboxTails[this], mine)) _outboxTails[this] = null;
      turn.complete();
    }
  }

  int _writtenGen = 0;


  /// The write queue of each session file, keyed by [_queueKey]. Writers to
  /// one file wait in turn (WH-R12-4); a write to another file never waits on
  /// this one, so a write that never finishes holds only its own file (C-013).
  static final Map<String, Future<void>> _persistTails = {};

  /// Whether no write to [store] is queued or running in this isolate. A
  /// widget test reads it to let a UI-started write finish before it writes or
  /// reads that file itself (no behaviour change).
  static bool debugPersistIdle(File store) => !_persistTails.containsKey(_queueKey(store.path));

  /// The queue and lock key of [store] (tests; no behaviour change).
  static String debugQueueKeyOf(File store) => _queueKey(store.path);

  /// One key per file however it is spelled: the file itself resolved (a
  /// symlinked session file is its target), else its folder resolved plus the
  /// name, case-folded where the file system is case-blind. Two keys for one
  /// file would put two flocks of one isolate on it, and the second would
  /// block the isolate.
  static String _queueKey(String path) =>
      queueKeyFor(_resolvedSessionPath(path), caseBlind: debugQueueKeyCaseBlind);

  /// Windows and macOS file systems ignore case by default (iOS and Linux do
  /// not): one file, one key there.
  static bool get debugQueueKeyCaseBlind => Platform.isWindows || Platform.isMacOS;

  /// The queue key of a resolved session path.
  static String queueKeyFor(String resolved, {required bool caseBlind}) =>
      caseBlind ? resolved.toLowerCase() : resolved;

  /// The session file's real path, its case kept (the lock file sits beside it).
  static String _resolvedSessionPath(String path) {
    final file = File(path).absolute;
    // The file itself once it exists (a symlinked session file is its
    // target); before that, the file open(2) and the writer's folder making
    // would reach (round 17 WH-R17-3, round 19 WH-R19-1 / CA P2-1). There is
    // no fallback to the spelled text: a path that cannot be resolved is an
    // error, never a save to another file (round 19 CA P3-1).
    return file.existsSync() ? file.resolveSymbolicLinksSync() : _resolveNotMadeYet(file.path);
  }

  /// A session file not made yet, as open(2) would reach it: its folder
  /// resolved by the OS first (so a `..` after a linked folder is the real
  /// parent, round 19 WH-R19-1), then a link at the name followed to its
  /// target, read from that real folder, hop by hop. A path is never
  /// normalized as text before its links are resolved. A loop, or more hops
  /// than the OS follows (40), is refused like open(2)'s ELOOP.
  static String _resolveNotMadeYet(String path) {
    var cur = path;
    for (var hop = 0; hop <= 40; hop++) {
      if (!Directory(p.dirname(cur)).existsSync()) {
        // A folder not made yet. Behind a followed link it is refused (an
        // unmounted volume, a moved folder): it is never made in its place.
        if (hop > 0) throw StateError('session_link_target_missing');
        return _underFoldersNotMadeYet(cur);
      }
      final folder = Directory(p.dirname(cur)).resolveSymbolicLinksSync();
      final here = p.join(folder, p.basename(cur));
      if (!FileSystemEntity.isLinkSync(here)) return here;
      final target = Link(here).targetSync();
      cur = p.isAbsolute(target) ? target : p.join(folder, target);
    }
    throw StateError('session_link_loop');
  }

  /// [path] whose folder is not made yet: the nearest folder that exists,
  /// resolved by the OS, then the spelled rest, which the writer makes
  /// (createSync recursive) as plain folders with no links, so from there the
  /// text is the file. A dangling link on the way is refused.
  static String _underFoldersNotMadeYet(String path) {
    var prefix = p.dirname(path);
    final tail = <String>[p.basename(path)];
    while (!Directory(prefix).existsSync()) {
      if (FileSystemEntity.isLinkSync(prefix)) throw StateError('session_link_target_missing');
      final up = p.dirname(prefix);
      if (up == prefix) break;
      tail.insert(0, p.basename(prefix));
      prefix = up;
    }
    // A `..` among folders not made yet names a file open(2) cannot reach
    // (the missing folder fails the lookup), while the text would collapse
    // onto another, maybe stored, wallet: refused (round 21 WH-R21-1), and
    // a `.` with it (CA P2-1): the made folders are spelled plainly.
    if (tail.contains('..') || tail.contains('.')) throw StateError('session_path_dot_segment');
    return p.normalize(p.joinAll([Directory(prefix).resolveSymbolicLinksSync(), ...tail]));
  }

  /// LOCK_EX on [lockPath]. Dart file locks are fcntl, which do not exclude
  /// another writer in this process (WH-R12-4).
  static int _openSessionLock(String lockPath) {
    final libc = openPosixLibc();
    final flags = posixOpenFlagsHere();
    final openFd = libc.lookupFunction<Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>), int Function(Pointer<Utf8>, int, int)>('open');
    final flockFd = libc.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('flock');
    final closeFd = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    final native = lockPath.toNativeUtf8();
    try {
      // O_RDWR | O_CREAT for this platform. Mode 0600 (variadic).
      final fd = openFd(native, flags.rdwr | flags.creat, 384);
      if (fd < 0) throw StateError('session_lock');
      if (flockFd(fd, 2) != 0) {
        closeFd(fd);
        throw StateError('session_lock');
      }
      return fd;
    } finally {
      calloc.free(native);
    }
  }

  /// LOCK_EX | LOCK_NB on [lockPath]: the fd, or -1 when another holds the lock (or it
  /// cannot be opened). Never waits.
  static int _tryOpenSessionLock(String lockPath) {
    final libc = openPosixLibc();
    final flags = posixOpenFlagsHere();
    final openFd = libc.lookupFunction<Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>), int Function(Pointer<Utf8>, int, int)>('open');
    final flockFd = libc.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('flock');
    final closeFd = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    final native = lockPath.toNativeUtf8();
    try {
      final fd = openFd(native, flags.rdwr | flags.creat, 384);
      if (fd < 0) return -1;
      if (flockFd(fd, 2 | 4) != 0) {
        closeFd(fd);
        return -1;
      }
      return fd;
    } finally {
      calloc.free(native);
    }
  }

  static void _unlockSessionLock(int fd) {
    final libc = openPosixLibc();
    final flockFd = libc.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('flock');
    final closeFd = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    flockFd(fd, 8);
    closeFd(fd);
  }

  Future<void> persist() => _persist();

  /// Once no write of this session's file is waiting or out: what a wallet that is closed waits for.
  Future<void> writesLanded() async {
    final key = _queueKey(store.path);
    for (var tail = _persistTails[key]; tail != null; tail = _persistTails[key]) {
      await tail;
    }
  }

  /// CA-R12-1: a process that loads the file once and saves at its end (the
  /// CLI) calls this once it has loaded. From then on a save of this session
  /// refuses, with [kErrSessionChanged], to replace a file another process
  /// wrote since this session loaded or last wrote it. That copy may hold a
  /// spent mark or a hold this session never saw, and a save joins only the
  /// stealth keys of a disk copy, so writing over it would bring the spent
  /// note back. The check runs under the file lock, with the write.
  void refuseOtherWritersFromNow() {
    _guardMark = sessionFileMarkOf(File(_resolvedSessionPath(store.path)));
  }

  SessionFileMark? _guardMark;

  /// Z5 (VS P3-1, FUX P3-A): a CLI --dry-run reads, plans and signs like the
  /// real command and saves nothing: while set, no write reaches the store.
  bool dryRun = false;

  /// [reseal] is a password change (X3): this write opens the disk with the
  /// current password, seals with [reseal], and makes [reseal] current only
  /// once the write landed, before the next queued write starts.
  Future<void> _persist({String? reseal}) async {
    if (dryRun) return;
    if (!sealed || _password == null || identity == null) return;
    final gen = ++_persistGen;
    // Snapshot before the first await so a caller that mutates after persist()
    // starts still has this write carry the state it asked to save.
    final plain = _plainBody();
    final bio = biometricsEnabled;
    // Whether the snapshot's Privacy VPN plan is the owner's: decided now, with the snapshot.
    // A snapshot taken before a claim landed holds a plan that is not (the claim reads the
    // disk's), and is never written as the owner's, even when the write runs after the claim.
    final ownedAtAsk = _ownsVpnPlan;
    final done = _persistQueued(gen, plain, bio, reseal, ownedAtAsk);
    final saves = _saves;
    if (reseal == null) {
      saves.latestGen = gen;
      saves.latest = done;
      saves.zone = Zone.current;
    } else {
      saves.lastResealGen = gen;
    }
    return done;
  }

  /// The newest plain save (not a password change) asked of this session,
  /// and the last password change: a save still waiting in the queue when a
  /// newer one was asked is not written, the newer snapshot holds its state.
  ///
  /// Kept beside the session, not in it: the closures that read the session
  /// file in [Isolate.run] (loadOrCreate, unlock) reach the session object,
  /// so it is copied to that isolate, and a Future or a Zone cannot be sent.
  /// A session holding one could not unlock again.
  static final Expando<_SaveQueueState> _saveStates = Expando<_SaveQueueState>();
  _SaveQueueState get _saves => _saveStates[this] ??= _SaveQueueState();

  /// Saves that waited in the queue and were carried by a newer one (tests).
  static int debugCoalescedSaves = 0;

  /// This session's last write: its mark, the resolved file it went to, the
  /// identity it was for and the stealth map it held (its own dests and any
  /// that an open of another writer's file joined).
  SessionFileMark? _lastWrite;
  String? _lastWriteAt;
  String? _lastWriteFor;
  Map<String, String> _lastWriteStealth = const {};
  Object? _lastWriteVpnPlan;

  /// Whether this session owns the Privacy VPN plan: it holds the lock beside the wallet file
  /// ([claimPrivacyVpn]). Only the owner's saves write its plan; every other save of the file
  /// writes back the plan already on disk.
  bool get ownsPrivacyVpnPlan => _ownsVpnPlan;
  bool _ownsVpnPlan = false;
  int _vpnLockFd = -1;
  RandomAccessFile? _vpnLockFile;

  /// Takes the Privacy VPN billing for this session if no other session or process holds it,
  /// and starts from the plan on disk (a save made under the lock, before owning, reads it).
  /// False when another holds it; throws (and holds nothing) when the save fails.
  Future<bool> claimPrivacyVpn() async {
    if (_ownsVpnPlan) return true;
    final lockPath = '${_resolvedSessionPath(store.path)}.privacy-vpn.lock';
    if (Platform.isWindows) {
      RandomAccessFile? f;
      try {
        f = File(lockPath).openSync(mode: FileMode.append);
        f.lockSync(FileLock.exclusive); // per handle: excludes this process's other handles too
        _vpnLockFile = f;
      } on FileSystemException {
        f?.closeSync();
        return false;
      }
    } else {
      final fd = _tryLock(lockPath);
      if (fd < 0) return false;
      _vpnLockFd = fd;
    }
    try {
      await persistDurable();
    } catch (_) {
      // Not another window: this one could not save. Said apart from "another window pays".
      releasePrivacyVpn();
      rethrow;
    }
    _ownsVpnPlan = true;
    _forgetDiskPlanSeen(); // only once it pays: a claim that fails keeps what was read
    return true;
  }

  /// Saves the Privacy VPN plan: only the owner may, and the field changes only once a write
  /// that holds it is on disk (persistDurable throws when the session is locked). On any
  /// failure the field is as it was, so no later unrelated save writes a plan that never was.
  Future<void> savePrivacyVpnPlan(Map<String, dynamic> plan) async {
    if (!_ownsVpnPlan) throw StateError('privacy_vpn_not_owner');
    final before = privacyVpnPlan;
    privacyVpnPlan = plan;
    try {
      await persistDurable();
      // Said from what the write carried, not from who owns the plan now: when the plan was
      // let go before its turn, the write kept the disk's plan and this one is not on disk,
      // so the caller must not hand in a payment whose opening is not kept. When it was let
      // go after the write took its plan, the plan landed, and saying otherwise would strand
      // a kept opening that is never handed in.
      if (jsonEncode(_lastWriteVpnPlan) != jsonEncode(plan)) throw StateError('privacy_vpn_plan_not_saved');
    } catch (_) {
      if (identical(privacyVpnPlan, plan)) privacyVpnPlan = before;
      rethrow;
    }
  }

  /// The Privacy VPN plan as the wallet file holds it now, read and opened off this isolate
  /// with the key kept since unlock: what a window that does not pay shows, so its figures
  /// are the payer's, not the ones this window read at unlock. Null when the file holds none
  /// or cannot be read with this session's key.
  ///
  /// Read under the session file lock, never beside a write (another window's replace of the
  /// file must not meet this read's open handle). The lock is only tried: when a save holds
  /// it (this session's own, across an await, or another window's), this round keeps the
  /// figures last seen as a non-payer (none once this window has paid: the caller keeps its
  /// own). A file whose mark has not changed is not read again, and the plan is
  /// opened only with the kept key: a file sealed under another key (a password changed in
  /// another window) is not opened, and nothing is derived.
  Future<Map<String, dynamic>?> privacyVpnPlanOnDisk() async {
    final password = _password;
    final key = _keptKey(password);
    if (password == null || key == null) return null;
    final target = _resolvedSessionPath(store.path);
    if (!File(target).existsSync()) return null;
    final seen = _diskPlanMark, forgotten = _diskPlanForgotten;
    final read = await Isolate.run(() => _planOnDisk(target, password, key, seen));
    // This window paid meanwhile: what was read is older than its own.
    if (forgotten != _diskPlanForgotten) return null;
    if (read.tried) debugPlanOnDiskOpens++;
    final mark = read.mark;
    if (mark != null) {
      _diskPlanMark = mark;
      _diskPlanSeen = read.plan;
    }
    return read.kept ? _diskPlanSeen : read.plan;
  }

  /// Tests only: how many times [privacyVpnPlanOnDisk] opened the file's seal (off this
  /// isolate, where a derivation could not be counted).
  @visibleForTesting
  static int debugPlanOnDiskOpens = 0;

  int _diskPlanForgotten = 0;
  void _forgetDiskPlanSeen() {
    _diskPlanForgotten++;
    _diskPlanMark = null;
    _diskPlanSeen = null;
  }

  SessionFileMark? _diskPlanMark;
  Map<String, dynamic>? _diskPlanSeen;

  /// Lets the Privacy VPN billing go (the app's state is disposed; process exit lets it go too).
  void releasePrivacyVpn() {
    _ownsVpnPlan = false;
    _forgetDiskPlanSeen(); // never shown again over the plan this window paid with
    final f = _vpnLockFile;
    _vpnLockFile = null;
    if (f != null) {
      try {
        f.unlockSync();
      } catch (_) {}
      f.closeSync();
    }
    if (_vpnLockFd >= 0) {
      _unlockSessionLock(_vpnLockFd);
      _vpnLockFd = -1;
    }
  }

  /// LOCK_EX | LOCK_NB on [lockPath]: the fd, or -1 when another holds it.
  static int _tryLock(String lockPath) {
    final libc = openPosixLibc();
    final flags = posixOpenFlagsHere();
    final openFd = libc.lookupFunction<Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>), int Function(Pointer<Utf8>, int, int)>('open');
    final flockFd = libc.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('flock');
    final closeFd = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    final native = lockPath.toNativeUtf8();
    try {
      final fd = openFd(native, flags.rdwr | flags.creat, 384);
      if (fd < 0) return -1;
      if (flockFd(fd, 2 | 4) != 0) {
        closeFd(fd);
        return -1;
      }
      return fd;
    } finally {
      calloc.free(native);
    }
  }

  Future<void> _persistQueued(int gen, Map<String, dynamic> plain, bool bio, String? reseal, bool ownedAtAsk) async {
    final path = store.path;
    // fcntl locks are per process, so two sessions in one isolate do not
    // exclude each other. flock is per open-file description and does.
    // The queue is FIFO per file inside this isolate; flock covers a second isolate.
    final key = _queueKey(path);
    final previous = _persistTails[key] ?? Future<void>.value();
    final gate = Completer<void>();
    _persistTails[key] = gate.future;
    await previous;
    // Coalescing: while this save waited, a newer save of this session was
    // asked (and no password change after this one). Only the newest state
    // is written; this call returns when that write lands, or throws what
    // it throws, so a caller never goes on before its state is on disk.
    // Only a newer save asked in this same zone carries this one: a save
    // never waits on a zone that may not be running (a widget test asks
    // saves from its real zone and from a fake-async zone it pumps by hand).
    final saves = _saves;
    if (reseal == null &&
        saves.latestGen > gen &&
        saves.lastResealGen < gen &&
        identical(saves.zone, Zone.current)) {
      final newer = saves.latest!;
      debugCoalescedSaves++;
      gate.complete();
      if (identical(_persistTails[key], gate.future)) _persistTails.remove(key);
      await newer;
      return;
    }
    // W21 (WH P2-2): the password is read once the writes queued before this
    // one settled: a reseal ahead of it has landed (new) or failed (old).
    final current = _password;
    final password = reseal ?? current;
    final diskPassword = reseal == null ? null : current;
    if (password == null) {
      gate.complete();
      if (identical(_persistTails[key], gate.future)) _persistTails.remove(key);
      return;
    }
    var fd = -1;
    RandomAccessFile? winLock;
    ShearSealedBytes? outside;
    try {
      // Resolved once: the lock sits beside the file the write lands in, so
      // every spelling locks and writes one file (round 17 CA P3-1).
      final target = _resolvedSessionPath(path);
      // A first save into folders not made yet: the lock sits beside the
      // file, so its folder is made before the lock is opened (round 19).
      Directory(p.dirname(target)).createSync(recursive: true);
      if (!Platform.isWindows) {
        fd = _openSessionLock('$target.lock');
      } else {
        // The same lock file through LockFileEx (per handle), so another process's
        // read, merge and write of this file never interleaves with this one's: a
        // window that does not hold the Privacy VPN plan writes back the plan it read,
        // and must not write it over one the owner wrote meanwhile.
        winLock = File('$target.lock').openSync(mode: FileMode.append);
        await winLock.lock(FileLock.blockingExclusive);
      }
      // CA-R12-1: under the lock, a session that guards its file never
      // replaces a copy another process wrote since it loaded. Checked here
      // so a changed file is refused before the seal opens it, and again
      // just before the write (CA-R13-1).
      final guard = _guardMark;
      if (guard != null && !sessionFileIs(File(target), guard)) throw StateError(kErrSessionChanged);
      // A save seals with the key kept for this password (fresh nonce); a
      // reseal (password change) derives a new salt and key.
      final sealKey = reseal == null ? _keptKey(password) : null;
      final keepDisk = !(ownedAtAsk && _ownsVpnPlan);
      // One hop off this isolate reads the disk copy, joins its stealth
      // dests and seals: nothing of the file is read or decoded here.
      final sealedEnv = await _sealSaveOff(
        path: target,
        plain: plain,
        password: password,
        bio: bio,
        diskPassword: diskPassword,
        passwordKey: _keptKey(password),
        diskKey: diskPassword == null ? null : _keptKey(diskPassword),
        sealKey: sealKey,
        // This session's own last write of this file, for this identity,
        // is not opened again. Another identity always takes the open,
        // which refuses it.
        last: (_lastWriteAt == target && _lastWriteFor == plain['address']?.toString()) ? _lastWrite : null,
        lastStealth: _lastWriteStealth,
        // The snapshot's plan is written only when it was the owner's when asked and still is
        // (a release meanwhile hands the plan back to the disk copy).
        keepDiskVpnPlan: keepDisk,
        lastVpnPlan: _lastWriteVpnPlan,
      );
      _countDerivations(sealedEnv);
      final opens = sealedEnv['diskOpens'];
      if (opens is int) debugSessionDiskCopyOpens += opens;
      final readBy = sealedEnv['diskRead'];
      if (readBy is String && readBy.isNotEmpty) debugSessionDiskReadStamp = readBy;
      // A newer persist waits on the queue and unions whatever this write
      // put on disk. Dropping the write would lose keys that exist only here.
      final env = Map<String, dynamic>.from(sealedEnv['env'] as Map);
      if (env['ct'] case final ShearSealedBytes sealed) outside = sealed;
      // Written at the resolved file, so a symlinked session file keeps its
      // link and the save lands where the lock is (round 15 CA P2-1).
      final hook = debugSessionPersistWriteHook;
      if (hook != null) await hook();
      // CA-R13-1: another process may have saved the file while this one
      // sealed off the isolate (a writer that takes no lock, as older builds
      // on Windows did). The guard is checked again right before the write.
      if (guard != null && !sessionFileIs(File(target), guard)) throw StateError(kErrSessionChanged);
      final mark = await _writeOff(target, env, sealedEnv['saw'] as SessionFileMark);
      // Remembered only when the mark holds this write's nonce and tag.
      _lastWrite = _marksSeal(mark, env) ? mark : null;
      if (_guardMark != null) _guardMark = mark;
      _lastWriteAt = target;
      _lastWriteFor = plain['address']?.toString();
      final held = sealedEnv['stealth'];
      _lastWriteStealth = held is Map
          ? {for (final e in held.entries) e.key.toString(): e.value.toString()}
          : const {};
      final plan = sealedEnv['vpnPlan'];
      _lastWriteVpnPlan = plan;
      // A save that does not own the plan wrote the disk's back: this session now holds that
      // one. An owner never takes it from a stale snapshot's write: its own newer plan stays.
      if (keepDisk && !_ownsVpnPlan) privacyVpnPlan = plan is Map ? Map<String, dynamic>.from(plan) : null;
      if (reseal != null) _password = reseal;
      // The key this write sealed with is the one kept for its password: a
      // password change replaces the old key, which never seals again.
      if (_password == password) _keepKey(sealedEnv['key'], password);
      if (gen > _writtenGen) _writtenGen = gen;
      if (gen == _persistGen) {
        // Not kept when it is outside the heap: it is freed here, and a later unlock reads the file.
        _envelope = outside == null ? env : null;
        _envelopeMark = null;
        debugSessionPersistStamp = sealedEnv['stamp'] as String;
      }
    } finally {
      outside?.free();
      if (fd >= 0) _unlockSessionLock(fd);
      if (winLock != null) {
        try {
          await winLock.unlock();
        } catch (_) {}
        await winLock.close();
      }
      gate.complete();
      // The last writer in the queue drops the key, so the map holds only files with a write queued.
      if (identical(_persistTails[key], gate.future)) _persistTails.remove(key);
    }
  }

  /// What shewall.bin carries of Flux and of the new chain's wallet (Owner order C-1240), so an
  /// import on a new install is like for like: the worker tag as set (empty when the wallet is
  /// on its own, made from the seed), the answer to "Has this wallet mined?", the pool, the
  /// place in the pickup box, the nodes the
  /// user named, the launchpad creator secret (no seed gives it back), and the new chain's
  /// wallet state (its notes, and the shares brought in by hand, which no chain read gives back).
  /// Not carried (Owner ruling C-1243): the yes to hosts off this device (a pool, a public node).
  /// That yes is the device's own, so a restored device asks once before it contacts either,
  /// and a restore does not show the old and the new device to them as one. (A node the user
  /// named is carried and is asked as before: naming it was the user's choice of that node.)
  Map<String, dynamic> fluxBackup() => {
        'v': 1,
        'workerTag': fluxWorkerTag,
        'mined': fluxMined,
        'poolAddress': poolAddress,
        if (launchpadCreator.isNotEmpty) 'launchpadCreator': launchpadCreator,
        if (fluxPickup != null) 'pickup': fluxPickup,
        // Not the coin goal (a send or lock the wallet goes on with by itself): a backup put
        // back later would make that payment again, after its own went. Nor the mark of that
        // send or lock being made: it is of this run of the wallet, not of the backup. Nor
        // anything of the outbox ([qrStateForBackup]): a restored device hands nothing in again.
        // Held as text it is read, and that is left out, where the backup is written.
        if (_qrText case final text?)
          'qrState': text.read(qrStateForBackup)
        else if (_qrMap case final state?)
          'qrState': qrStateForBackup(state),
        if (qrNodes.isNotEmpty) 'qrNodes': qrNodes,
      };

  /// Take [fluxBackup] from an imported shewall.bin. A form this wallet does not know changes
  /// nothing. A text no pool takes as a worker name is not taken: the wallet is then on its
  /// own tag. No tag is ever made here.
  void applyFluxBackup(Map<String, dynamic> j) {
    if (j['v'] != 1) return;
    final tag = (j['workerTag']?.toString() ?? '').trim();
    fluxWorkerTag = qrWorkerTagOk(tag) ? tag : '';
    fluxMined = j['mined'] == true;
    poolAddress = (j['poolAddress']?.toString() ?? '').trim();
    final lc = j['launchpadCreator']?.toString() ?? '';
    launchpadCreator = RegExp(r'^[0-9a-f]{96}$').hasMatch(lc) ? lc : '';
    final pickup = j['pickup'];
    fluxPickup = pickup is Map ? Map<String, dynamic>.from(pickup) : null;
    final qs = j['qrState'];
    if (qs is QrStateText) {
      qrStateText = qs; // read off the UI isolate ([importEncryptedShewall]), and what is left out is
    } else {
      qrState = qs is Map ? qrStateForBackup(qs) : null;
    }
    final nodes = j['qrNodes'];
    qrNodes = nodes is List ? qrNodesKept(nodes.map((e) => e.toString())) : const [];
  }

  Map<String, dynamic> _plainBody() => {
        ...identity!.toJson(),
        'biometricsBound': biometricsEnabled,
        'darkMode': darkMode,
        'rbfEverySend': rbfEverySend,
        'closureSendMode': closureSendMode,
        if (ownNodeUrl.isNotEmpty) 'ownNodeUrl': ownNodeUrl,
        if (poolAddress.isNotEmpty) 'poolAddress': poolAddress,
        if (fluxWorkerTag.isNotEmpty) 'fluxWorkerTag': fluxWorkerTag,
        if (fluxPickup != null) 'fluxPickup': fluxPickup,
        if (fluxMined) 'fluxMined': true,
        'publicNodeConsent': publicNodeConsent,
        'publicNodeChoiceMade': publicNodeChoiceMade,
        if (remoteWarningAck) 'remoteWarningAck': true,
        if (fluxPoolAck) 'fluxPoolAck': true,
        'dests': rememberedDests.where((d) => d.startsWith('ssa1')).toList(),
        if (rememberedStealth.isNotEmpty) 'stealth': rememberedStealth,
        'destCount': rememberedDestCount,
        'destIndex': rememberedDestIndex,
        'sealedHeight': rememberedSealedHeight,
        'bookCacheGen': kLiveBookCacheGen,
        if (rememberedOpenedProofs.isNotEmpty) 'openedProofs': rememberedOpenedProofs,
        if (rememberedNotes.isNotEmpty) 'notes': rememberedNotes,
        if (rememberedLockDebitRows.isNotEmpty)
          'lockDebitRows': rememberedLockDebitRows,
        if (rememberedMerges.isNotEmpty) 'pendingMerges': rememberedMerges,
        if (rememberedLegacyMergeTip != null) 'legacyMergeTip': rememberedLegacyMergeTip,
        if (rememberedNotesCovered > 0) 'notesCovered': rememberedNotesCovered,
        if (rememberedBodyProof) 'bodyProof': true,
        if (rememberedBodyScanTo > 0) 'bodyScanTo': rememberedBodyScanTo,
        if (rememberedRestore) 'restoreAsked': true,
        if (rememberedRestore) 'hasMined': rememberedHasMined,
        if (rememberedRestore && rememberedBirthHeight != null)
          'birthHeight': rememberedBirthHeight,
        if (rememberedRestore && rememberedRestoreScanStart != null)
          'restoreScanStart': rememberedRestoreScanStart,
        if (rememberedBodyScanTo > 0 && rememberedBodyLeaves != null) 'bodyLeaves': rememberedBodyLeaves,
        if (rememberedChainGenesis != null && rememberedChainGenesis!.isNotEmpty)
          'chainGenesis': rememberedChainGenesis,
        'txs': rememberedTxs,
        if (rememberedReserve != null) 'reserve': rememberedReserve,
        'vortices': deployedVortices.map((v) => v.toJson()).toList(),
        if (_qrText ?? _qrMap case final state?) 'qrState': state,
        if (qrNodes.isNotEmpty) 'qrNodes': qrNodes,
        if (launchpadCreator.isNotEmpty) 'launchpadCreator': launchpadCreator,
        if (privacyVpnCode.isNotEmpty) 'privacyVpnCode': privacyVpnCode,
        if (privacyVpnPlan != null) 'privacyVpnPlan': privacyVpnPlan,
      };

  /// Explicit reset: drop a v3 shewall and mint a new identity on this book.
  Future<ShearIdentity> resetForNewBook({String? password}) async {
    identity = createIdentity();
    rememberedDests = const [];
    rememberedStealth = const {};
    rememberedTxs = const [];
    rememberedDestCount = 1;
    rememberedDestIndex = 0;
    rememberedSealedHeight = 0;
    rememberedOpenedProofs = const [];
    qrState = null;
    launchpadCreator = '';
    privacyVpnCode = '';
    privacyVpnPlan = null;
    rememberedNotes = const [];
    rememberedLockDebitRows = const [];
    rememberedMerges = const [];
    rememberedLegacyMergeTip = null;
    rememberedNotesCovered = 0;
    rememberedBodyProof = false;
    rememberedBodyScanTo = 0;
    rememberedRestore = false;
    rememberedBirthHeight = null;
    rememberedHasMined = false;
    rememberedRestoreScanStart = null;
    rememberedBodyLeaves = null;
    rememberedChainGenesis = null;
    publicNodeConsent = false;
    publicNodeChoiceMade = false;
    remoteWarningAck = false;
    fluxPoolAck = false;
    fluxPickup = null;
    // A tag set for the old wallet's miner is not the new wallet's.
    fluxWorkerTag = '';
    fluxMined = false;
    ownNodeUrl = '';
    rememberedReserve = null;
    deployedVortices = const [];
    final pw = password ?? _password;
    if (pw != null && pw.isNotEmpty) {
      _password = pw;
      sealed = true;
      await persist();
    }
    return identity!;
  }

  void _applyPlain(Map<String, dynamic> j) {
    final gen = (j['bookCacheGen'] as num?)?.toInt() ?? 0;
    bookCacheNeedsPersist = gen < kLiveBookCacheGen;
    final use = scrubStaleBookCache(j);
    identity = ShearIdentity.fromJson(use);
    biometricsEnabled = j['biometricsBound'] == true;
    if (j['biometricsEnabled'] == true) legacyBiometrics = true;
    darkMode = j['darkMode'] == true;
    rbfEverySend = j['rbfEverySend'] == true;
    closureSendMode = _closureFromPlain(j);
    ownNodeUrl = parseOwnNodeUrl(j['ownNodeUrl']?.toString() ?? '') ?? '';
    poolAddress = (j['poolAddress']?.toString() ?? '').trim();
    final workerTag = (j['fluxWorkerTag']?.toString() ?? '').trim();
    fluxWorkerTag = qrWorkerTagOk(workerTag) ? workerTag : '';
    final fp = j['fluxPickup'];
    fluxPickup = fp is Map ? Map<String, dynamic>.from(fp) : null;
    fluxMined = j['fluxMined'] == true;
    final qs = j['qrState'];
    if (qs is QrStateText) {
      qrStateText = qs;
    } else {
      qrState = qs is Map ? Map<String, dynamic>.from(qs) : null;
    }
    qrNodes = qrNodesKept(((j['qrNodes'] as List?) ?? const []).map((e) => e.toString()));
    final lc = j['launchpadCreator']?.toString() ?? '';
    launchpadCreator = RegExp(r'^[0-9a-f]{96}$').hasMatch(lc) ? lc : '';
    final pv = j['privacyVpnCode']?.toString() ?? '';
    privacyVpnCode = RegExp(r'^[A-HJ-NP-Z2-9]{24}$').hasMatch(pv) ? pv : '';
    final pp = j['privacyVpnPlan'];
    privacyVpnPlan = pp is Map ? Map<String, dynamic>.from(pp) : null;
    publicNodeConsent = j['publicNodeConsent'] == true;
    publicNodeChoiceMade = j['publicNodeChoiceMade'] == true;
    remoteWarningAck = j['remoteWarningAck'] == true;
    fluxPoolAck = j['fluxPoolAck'] == true;
    rememberedDests = ((use['dests'] as List?) ?? const [])
        .map((e) => e.toString())
        .where((d) => d.startsWith('ssa1'))
        .toList();
    final stealthRaw = use['stealth'];
    rememberedStealth = stealthRaw is Map
        ? {for (final e in stealthRaw.entries) e.key.toString(): e.value.toString()}
        : const {};
    rememberedDestCount = (use['destCount'] as num?)?.toInt() ?? 1;
    rememberedDestIndex = (use['destIndex'] as num?)?.toInt() ?? 0;
    rememberedSealedHeight = (use['sealedHeight'] as num?)?.toInt() ?? 0;
    rememberedOpenedProofs = sessionOpenedProofRows(use['openedProofs']);
    rememberedNotes = ((use['notes'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    rememberedLockDebitRows = ((use['lockDebitRows'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    rememberedLegacyMergeTip = (use['legacyMergeTip'] as num?)?.toInt();
    rememberedMerges = ((use['pendingMerges'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    rememberedNotesCovered = (use['notesCovered'] as num?)?.toInt() ?? 0;
    rememberedBodyProof = use['bodyProof'] == true;
    rememberedBodyScanTo = (use['bodyScanTo'] as num?)?.toInt() ?? 0;
    rememberedRestore = use['restoreAsked'] == true;
    rememberedHasMined = use['hasMined'] == true;
    final birthRaw = use['birthHeight'];
    rememberedBirthHeight = birthRaw is num ? birthRaw.toInt() : null;
    final startRaw = use['restoreScanStart'];
    rememberedRestoreScanStart = startRaw is num ? startRaw.toInt() : null;
    final leavesRaw = use['bodyLeaves'];
    rememberedBodyLeaves = leavesRaw is Map ? Map<String, dynamic>.from(leavesRaw) : null;
    rememberedChainGenesis = use['chainGenesis']?.toString();
    rememberedTxs = ((use['txs'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    rememberedReserve = use['reserve'] is Map ? Map<String, dynamic>.from(use['reserve'] as Map) : null;
    deployedVortices = ((use['vortices'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Vortice.fromJson(Map<String, dynamic>.from(e)))
        .where((v) => v.id.isNotEmpty && !isPinnedProgram(v.id) && !isReservedProgram(v.id))
        .toList();
  }
}

/// The coalescing state of one session's saves (see [ShearSession._saves]).
class _SaveQueueState {
  int latestGen = 0;
  Future<void>? latest;
  Zone? zone;
  int lastResealGen = 0;
}

String _closureFromPlain(Map<String, dynamic> j) {
  final stored = j['closureSendMode']?.toString();
  final legacy = (stored == null || stored.isEmpty)
      ? j['continuumSendPath']?.toString()
      : stored;
  final raw = (legacy == null || legacy.isEmpty) && j['fullNode'] == true
      ? 'fullNode'
      : legacy;
  return closureModeStored(
    closureModeFromStored(raw, android: Platform.isAndroid),
  );
}

Uint8List _hexBytes(String hex) {
  final s = hex.trim();
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

Map<String, dynamic> ledgerUserArchive(ShearLedger ledger) {
  ledger.prune();
  return {
    'dests': ledger.exportedDests(),
    'stealth': ledger.exportStealthDests(),
    'destCount': ledger.destCount,
    'destIndex': ledger.destIndex,
    'sealedHeight': ledger.savedRestoreTip,
    if (ledger.chainGenesis != null && ledger.chainGenesis!.isNotEmpty)
      'chainGenesis': ledger.chainGenesis,
    'txs': [
      for (final t in ledger.transactions)
        if (t.kind != 'sample') t.toJson(),
    ],
  };
}

void applyUserArchive(ShearLedger ledger, Map<String, dynamic> archive) {
  final dests = ((archive['dests'] as List?) ?? const []).map((e) => e.toString()).toList();
  final txs = <ShearTx>[
    for (final row in (archive['txs'] as List?) ?? const [])
      if (row is Map) ShearTx.fromJson(Map<String, dynamic>.from(row)),
  ];
  ledger.replaceFromBackup(
    address: dests.isNotEmpty ? dests.first : '',
    pendingNanos: BigInt.zero,
    txs: txs,
    destCount: (archive['destCount'] as num?)?.toInt(),
    destIndex: (archive['destIndex'] as num?)?.toInt(),
  );
  ledger.restoreDests(dests);
  ledger.restoreStealthDests(archive['stealth']);
  final g = archive['chainGenesis']?.toString() ?? '';
  ledger.restoreSealedTip((archive['sealedHeight'] as num?)?.toInt() ?? 0, genesis: g);
  // Landing history is not spendable. syncCredits or the shewall header is.
}

/// A shewall header figure: the units, or 0 past what an int can name.
int _shewallInt(BigInt units) => units > BigInt.zero && units.bitLength <= 63 ? units.toInt() : 0;

Uint8List exportShewall({
  required ShearIdentity identity,
  required ShearLedger ledger,
  Map<String, dynamic>? reserveSnapshot,
  List<Vortice>? vortices,
  Map<String, dynamic>? flux,
}) =>
    _shewallOf(identity, ledger, reserveSnapshot, vortices, flux)();

/// [exportShewall], its content written off the UI isolate: with many notes that is long work.
Future<Uint8List> exportShewallOffUi({
  required ShearIdentity identity,
  required ShearLedger ledger,
  Map<String, dynamic>? reserveSnapshot,
  List<Vortice>? vortices,
  Map<String, dynamic>? flux,
}) =>
    Isolate.run(_shewallOf(identity, ledger, reserveSnapshot, vortices, flux));

// The writing of a backup, which holds only what goes in it.
Uint8List Function() _shewallOf(
  ShearIdentity identity,
  ShearLedger ledger,
  Map<String, dynamic>? reserveSnapshot,
  List<Vortice>? vortices,
  Map<String, dynamic>? flux,
) {
  ledger.prune();
  final dest20 = hash20FromAddress(identity.address) ?? Uint8List(20);
  final archive = ledgerUserArchive(ledger);
  if (reserveSnapshot != null) archive['reserve'] = reserveSnapshot;
  if (vortices != null && vortices.isNotEmpty) {
    archive['vortices'] = vortices.map((v) => v.toJson()).toList();
  }
  // C-1240: the Flux state and the new chain's wallet state ([ShearSession.fluxBackup]).
  if (flux != null) archive['flux'] = flux;
  return _packing(
    _hexBytes(identity.seedHex),
    dest20,
    _shewallInt(ledger.spendableOwnedNanos(identity.address, paymentCode: identity.paymentCode)),
    _shewallInt(ledger.pendingNanos(identity.address)),
    archive,
  );
}

Uint8List Function() _packing(Uint8List seed32, Uint8List dest20, int spendable, int pending, Map<String, dynamic> archive) =>
    () => packShewall(seed32: seed32, dest20: dest20, spendableNanos: spendable, pendingNanos: pending, archive: archive);

ShearIdentity importShewall(
  Uint8List packed,
  ShearLedger ledger, {
  ShearReserve? reserve,
  void Function(List<Vortice>)? onVortices,
  void Function(Map<String, dynamic> flux)? onFlux,
}) {
  final u = unpackShewall(packed);
  final id = createIdentity(u['seed32']!);
  // The full identity binding (a payment code may not carry the spend key):
  // the archive's own stealth dests are rebuilt from these keys.
  ledger.bindIdentity(id);
  final spend = BigInt.from(shewallU64(u['spendableNanos']!));
  final archive = unpackShewallArchive(packed);
  if (archive != null) {
    applyUserArchive(ledger, archive);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    if (spend > ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode)) {
      ledger.rememberSpendable(home, spend);
    }
    final vortRaw = archive['vortices'];
    if (onVortices != null && vortRaw is List) {
      onVortices([
        for (final row in vortRaw)
          if (row is Map) Vortice.fromJson(Map<String, dynamic>.from(row)),
      ]);
    }
    final snap = archive['reserve'];
    if (reserve != null && snap is Map) {
      reserve.installRemembered(ledger, Map<String, dynamic>.from(snap));
    }
    _fluxFromArchive(archive, onFlux);
    return id;
  }
  ledger.replaceFromBackup(
    address: id.address,
    pendingNanos: BigInt.zero,
    txs: const [],
  );
  if (spend > BigInt.zero) ledger.rememberSpendable(id.address, spend);
  return id;
}

Future<File> writeShewallFile(
  File dest,
  Uint8List sealed, {
  String? applicationSupport,
}) async {
  await writeShewallOffUi(
    dest.path,
    sealed,
    applicationSupport: applicationSupport,
  );
  return dest;
}

/// Hand the Flux state of an imported backup to the session (C-1240); a backup written before
/// that order has none, and nothing is called.
void _fluxFromArchive(Map<String, dynamic> archive, void Function(Map<String, dynamic> flux)? onFlux) {
  final flux = archive['flux'];
  if (onFlux != null && flux is Map) onFlux(Map<String, dynamic>.from(flux));
}

Uint8List readShewallFile(File src) {
  final raw = src.readAsBytesSync();
  if (raw.isNotEmpty && raw[0] == 0x7b) {
    throw const FormatException('json_refused');
  }
  return raw;
}

Future<File> exportEncryptedShewall({
  required ShearIdentity identity,
  required ShearLedger ledger,
  required String password,
  required File dest,
  Map<String, dynamic>? reserveSnapshot,
  List<Vortice>? vortices,
  Map<String, dynamic>? flux,
}) async {
  if (password.isEmpty) throw const FormatException('empty');
  final packed = await exportShewallOffUi(
    identity: identity,
    ledger: ledger,
    reserveSnapshot: reserveSnapshot,
    vortices: vortices,
    flux: flux,
  );
  final sealed = await sealShewallBin(packed, password);
  return writeShewallFile(dest, sealed);
}

// A backup read, opened and taken apart, all in one worker: its bytes, hundreds of MB for a big wallet of 11.3.2, never
// come to the screen's thread. The new chain's wallet state in it comes as text, without what a backup does not
// bring back ([qrStateForBackup]). `packed` is the head alone where there is an archive.
Future<({Uint8List packed, Map<String, dynamic>? archive, String stamp})> _backupIn(String path, String password) async {
  final opened = await openShewallBinHere(readShewallFile(File(path)), password);
  final archive = unpackShewallArchive(opened);
  if (archive?['flux'] case final Map<dynamic, dynamic> flux) _stateAsText(flux, qrStateForBackup);
  return (
    packed: archive == null ? opened : Uint8List.fromList(Uint8List.sublistView(opened, 0, shewallHeadLen)),
    archive: archive,
    stamp: identityHashCode(Isolate.current).toString(),
  );
}

// Its own function, so that the worker is given these two and nothing else.
Future<({Uint8List packed, Map<String, dynamic>? archive, String stamp})> _backupOff(String path, String password) =>
    shearKeyOff(() => _backupIn(path, password));

Future<ShearIdentity> importEncryptedShewall({
  required File src,
  required String password,
  required ShearLedger ledger,
  ShearReserve? reserve,
  void Function(List<Vortice>)? onVortices,
  void Function(Map<String, dynamic> flux)? onFlux,
}) async {
  final (packed: opened, :archive, :stamp) = await _backupOff(src.path, password);
  debugShewallOpenStamp = stamp;
  final u = unpackShewall(opened);
  final id = createIdentity(u['seed32']!);
  // The old chain's key work, off this thread as at an unlock; the bind below takes it.
  await prepareIdentityBind(id);
  if (archive == null) {
    return importShewall(opened, ledger, reserve: reserve, onVortices: onVortices, onFlux: onFlux);
  }
  // The full identity binding (a payment code may not carry the spend key):
  // the archive's own stealth dests are rebuilt from these keys.
  ledger.bindIdentity(id);
  final spend = BigInt.from(shewallU64(u['spendableNanos']!));
  await applyUserArchiveOffUi(ledger, archive);
  final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  if (spend > ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode)) {
    ledger.rememberSpendable(home, spend);
  }
  final vortRaw = archive['vortices'];
  if (onVortices != null && vortRaw is List) {
    onVortices([
      for (final row in vortRaw)
        if (row is Map) Vortice.fromJson(Map<String, dynamic>.from(row)),
    ]);
  }
  final snap = archive['reserve'];
  if (reserve != null && snap is Map) {
    reserve.installRemembered(ledger, Map<String, dynamic>.from(snap));
  }
  _fluxFromArchive(archive, onFlux);
  return id;
}
