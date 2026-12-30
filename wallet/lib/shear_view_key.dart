import 'dart:async' show FutureOr;
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'shear_ctf.dart';
import 'shear_ed25519.dart';
import 'shear_eip712.dart';
import 'shear_identity.dart';
import 'shear_mine_base.dart' show miningDest20ForWatch;
import 'shear_note.dart';
import 'shear_session.dart' show isSealedWalletFile;
import 'shear_x25519.dart';

/// Shown before a view key is revealed. It is read-only and it is not a log line
/// that carries the key.
const kViewKeyWarning =
    'This view key is read-only. Anyone who has it can see payments this wallet receives. '
    'It cannot spend. It cannot see spends: spend tags are derived from the spend key, which this export does not contain. '
    'Do not send this key anywhere. It is not written to logs.';

/// Honest limit of a watch-only wallet. Spend tags are x·Hp(P) with
/// x = x_base + delta(note), and x_base is the spend scalar. Seeing a spend
/// would mean holding a key that can build an FS-1 spend. This export does not.
const kViewOnlySpendsNotice =
    'Watch-only. This wallet cannot send. A view key cannot detect spends in this design. '
    'The received total does not subtract spends. Nothing is marked spent.';

const kErrViewOnly = 'view_only: this wallet cannot send';

const kViewOnlyStoreKind = 'shear-view-only-v1';

/// The GUI does not open a CLI watch store as a spend wallet.
const kViewOnlyGuiRefusal =
    'This file is a watch-only view key, not a spend wallet. '
    'The GUI does not open it. Use shear audit. It cannot spend.';

/// umask for the creating open. 0x3F is octal 077, so a 0666 create is born 0600.
const kViewKeyUmask = 0x3F;

/// mkdir mode. 0x1c0 is octal 0700.
const kViewKeyDirMode = 0x1c0;

/// One block of a wallet test chain. [spendTags] are recorded and not applied:
/// a view key cannot tell which note a tag spends.
class ViewBlock {
  ViewBlock({
    required this.height,
    required this.vouts,
    this.spendTags = const [],
  });

  final int height;
  final List<Map<String, dynamic>> vouts;
  final List<String> spendTags;
}

class ViewChain {
  ViewChain(this.blocks);
  final List<ViewBlock> blocks;
}

class ViewReceipt {
  ViewReceipt({
    required this.height,
    required this.nanos,
    required this.hidden,
    required this.commitHex,
    this.change = false,
  });

  final int height;
  final BigInt? nanos;
  final bool hidden;
  final String commitHex;

  /// Own change returned on a send. Not part of Received visible.
  final bool change;
}

class ViewAudit {
  ViewAudit({
    required this.receivedNanos,
    required this.received,
    required this.spendTagsSeen,
  });

  /// Public amounts on mailboxes this view key can name. Hidden amounts are
  /// listed and not added. Spends are not subtracted.
  final BigInt receivedNanos;
  final List<ViewReceipt> received;
  final int spendTagsSeen;

  bool get spendsVisible => false;
  bool get canSend => false;
  String get spendsNotice => kViewOnlySpendsNotice;
}

/// Log sink that strips view keys, spend seeds, and export tokens.
class ViewKeyLog {
  final StringBuffer _buf = StringBuffer();
  final List<String> _secrets = [];

  void watch(String secret) {
    if (secret.length < 8) return;
    if (_secrets.contains(secret)) return;
    _secrets.add(secret);
  }

  void line(String message) {
    var m = message;
    final secrets = [..._secrets]..sort((a, b) => b.length.compareTo(a.length));
    for (final s in secrets) {
      m = m.replaceAll(s, '[redacted]');
    }
    _buf.writeln(m);
  }

  String get text => _buf.toString();
}

class ViewOnlyWallet {
  ViewOnlyWallet._({
    required this.viewKey,
    required this.address,
    required this.spendPub,
    required this.token,
  });

  final String viewKey;
  final String address;
  final Uint8List spendPub;
  final String token;

  /// Public she1 fingerprint. Not a spend key.
  String get paymentCode {
    final scan = x25519PublicFromSeed(scanSeedFromView(viewKey, 0));
    return encodePaymentFingerprint(scanPub: scan, spendPub: spendPub);
  }

  ViewAudit audit(ViewChain chain, {ViewKeyLog? log}) {
    final dest20 = _watchDest20(this);
    final seen = <String>{};
    final received = <ViewReceipt>[];
    var sum = BigInt.zero;
    var tags = 0;
    for (final block in chain.blocks) {
      for (final tag in block.spendTags) {
        if (tag.trim().isNotEmpty) tags += 1;
      }
      for (final raw in block.vouts) {
        if (!_owns(raw, dest20, this)) continue;
        final commit = _asBytes(raw['commit']);
        final commitHex = commit == null ? '' : _hex(commit);
        if (commitHex.isNotEmpty && !seen.add(commitHex)) continue;
        final nanos = _publicNanos(raw);
        final hidden = nanos == null;
        if (!hidden) sum += nanos;
        final h = (raw['height'] as num?)?.toInt() ?? block.height;
        received.add(ViewReceipt(
          height: h,
          nanos: nanos,
          hidden: hidden,
          commitHex: commitHex,
        ));
      }
    }
    log?.line('view audit received ${received.length}');
    return ViewAudit(
      receivedNanos: sum,
      received: received,
      spendTagsSeen: tags,
    );
  }

  @override
  String toString() => 'ViewOnlyWallet';
}

/// Null until [acknowledgeWarning] is set. The token is bech32, not the hex
/// view key and not the spend seed. Nothing is sent off the device.
String? exportViewKey(
  ShearIdentity id, {
  required bool acknowledgeWarning,
  ViewKeyLog? log,
}) {
  log?.line(kViewKeyWarning);
  if (!acknowledgeWarning) return null;
  final seed = hexToBytes(id.seedHex);
  if (seed.length != 32 || id.viewKey.length != 64) return null;
  final view = hexToBytes(id.viewKey);
  if (view.length != 32) return null;
  final pub = ed25519PublicFromSeed(seed);
  final hash20 = spendHashFromAddress(id.address);
  if (hash20 == null || hash20.length != 20) return null;
  final payload = Uint8List.fromList([1, ...view, ...pub, ...hash20]);
  final token = encodeHrp('svk', payload);
  log?.watch(id.viewKey);
  log?.watch(id.seedHex);
  log?.watch(token);
  log?.line('view key exported');
  return token;
}

ViewOnlyWallet importViewKey(String token, {ViewKeyLog? log}) {
  final raw = token.trim();
  if (bech32Hrp(raw) != 'svk') throw const FormatException('view_key');
  final p = decodeBech32Payload(raw);
  if (p == null || p.length != 85 || p[0] != 1) throw const FormatException('view_key');
  final viewKey = _hex(Uint8List.sublistView(p, 1, 33));
  final spendPub = Uint8List.sublistView(p, 33, 65);
  final hash20 = Uint8List.sublistView(p, 65, 85);
  final wallet = ViewOnlyWallet._(
    viewKey: viewKey,
    address: encodeShearAddress(Uint8List.fromList(hash20)),
    spendPub: Uint8List.fromList(spendPub),
    token: raw,
  );
  log?.watch(viewKey);
  log?.watch(raw);
  log?.line('view key imported');
  return wallet;
}

/// Adds [batch] onto [prior]. A commit already listed is not summed again.
ViewAudit mergeViewAudit(ViewAudit? prior, ViewAudit batch) {
  if (prior == null) return batch;
  final seen = <String>{
    for (final row in prior.received)
      if (row.commitHex.isNotEmpty) row.commitHex,
  };
  final extra = <ViewReceipt>[];
  var sum = prior.receivedNanos;
  for (final row in batch.received) {
    if (row.commitHex.isNotEmpty && !seen.add(row.commitHex)) continue;
    extra.add(row);
    final nanos = row.nanos;
    if (!row.change && !row.hidden && nanos != null) sum += nanos;
  }
  return ViewAudit(
    receivedNanos: sum,
    received: [...prior.received, ...extra],
    spendTagsSeen: prior.spendTagsSeen + batch.spendTagsSeen,
  );
}

ViewChain viewChainFromTxs(List<dynamic> txs) {
  final blocks = <ViewBlock>[];
  for (final raw in txs) {
    if (raw is! Map) continue;
    final vouts = <Map<String, dynamic>>[];
    for (final key in const ['vout', 'vouts', 'notes']) {
      final list = raw[key];
      if (list is! List) continue;
      for (final item in list) {
        if (item is Map) vouts.add(Map<String, dynamic>.from(item));
      }
    }
    if (vouts.isEmpty) continue;
    blocks.add(ViewBlock(
      height: (raw['height'] as num?)?.toInt() ?? 0,
      vouts: vouts,
      spendTags: [
        for (final t in (raw['spendTags'] as List? ?? const [])) t.toString(),
      ],
    ));
  }
  return ViewChain(blocks);
}

ViewChain viewChainFromRows(List<Map<String, dynamic>> rows) {
  final byH = <int, List<Map<String, dynamic>>>{};
  for (final row in rows) {
    final h = (row['height'] as num?)?.toInt() ?? 0;
    byH.putIfAbsent(h, () => []).add(row);
  }
  final heights = byH.keys.toList()..sort();
  return ViewChain([
    for (final h in heights) ViewBlock(height: h, vouts: byH[h]!),
  ]);
}

Map<String, dynamic> viewChainToJson(ViewChain chain) => {
      'blocks': [
        for (final b in chain.blocks)
          {
            'height': b.height,
            'vouts': [for (final v in b.vouts) _jsonify(v)],
            'spendTags': b.spendTags,
          },
      ],
    };

ViewChain viewChainFromJson(Object? raw) {
  if (raw is! Map) throw const FormatException('chain');
  final blocks = raw['blocks'];
  if (blocks is! List) throw const FormatException('chain');
  return ViewChain([
    for (final b in blocks)
      if (b is Map)
        ViewBlock(
          height: (b['height'] as num?)?.toInt() ?? 0,
          vouts: [
            for (final v in (b['vouts'] as List? ?? const []))
              if (v is Map) Map<String, dynamic>.from(v),
          ],
          spendTags: [
            for (final t in (b['spendTags'] as List? ?? const [])) t.toString(),
          ],
        ),
  ]);
}

/// Called after the temp file exists and before its secret bytes are written.
@visibleForTesting
void Function(String createdPath, String destPath)? debugViewKeyAtCreate;

/// Called immediately before the temp file is published to [destPath].
@visibleForTesting
void Function(String destPath)? debugViewKeyBeforePublish;

/// When set, [writePrivateText] uses this directory name instead of a fresh one.
@visibleForTesting
String? debugViewKeyBoxName;

/// When set, the publish step uses this link errno (0 means the link worked)
/// and does not call link.
@visibleForTesting
int? debugViewKeyLinkErrno;

/// When false, a link error other than EEXIST is not renamed into place.
@visibleForTesting
bool debugViewKeyAllowRenameFallback = true;

/// Awaited after the secret is written and before it is published.
@visibleForTesting
Future<void> Function(String destPath)? debugViewKeyHoldBeforePublish;

/// Called after the "destination absent" check and before link or move.
@visibleForTesting
void Function(String to)? debugViewKeyBeforeLink;

/// Called immediately before the Linux rename fallback.
@visibleForTesting
void Function(String to)? debugViewKeyBeforeRename;

/// Creates [path] only when it is absent. The bytes land in a 0600 temp file,
/// which is linked into place so an existing path is never replaced.
Future<void> writePrivateText(String path, String text) async {
  final dest = File(path);
  if (dest.existsSync()) throw const FormatException('view_key_exists');
  await dest.parent.create(recursive: true);
  _sweepStaleViewKeyDirs(dest.parent);
  final boxName = debugViewKeyBoxName ??
      '.shear-vk-$pid-${DateTime.now().microsecondsSinceEpoch}';
  if (boxName.contains('/') || boxName.contains('\\') || !boxName.startsWith('.shear-vk-')) {
    throw const FormatException('view_key_write');
  }
  final box = Directory('${dest.parent.path}/$boxName');
  _mkdir0700(box.path);
  final tmp = File('${box.path}/key');
  RandomAccessFile? handle;
  try {
    handle = _openNew0600(tmp.path);
    debugViewKeyAtCreate?.call(tmp.path, dest.path);
    handle.writeFromSync(utf8.encode(text));
    handle.flushSync();
    handle.closeSync();
    handle = null;
    if (Platform.isWindows) _winProtectOwnerOnly(tmp.path);
    debugViewKeyBeforePublish?.call(dest.path);
    final hold = debugViewKeyHoldBeforePublish;
    if (hold != null) await hold(dest.path);
    if (dest.existsSync()) throw const FormatException('view_key_exists');
    _publishNew(tmp.path, dest.path);
  } finally {
    try {
      handle?.closeSync();
    } catch (_) {}
    if (box.existsSync()) {
      try {
        box.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

/// Birth mode 0600. umask 077 is set only around the creating open, and the
/// secret is written on that same handle. The parent directory is 0700.
RandomAccessFile _openNew0600(String path) {
  if (Platform.isWindows) {
    // One creating handle. The parent directory is a new owner-only folder,
    // so this file cannot already exist. Do not create it and open it again.
    if (File(path).existsSync()) throw const FormatException('view_key_exists');
    return File(path).openSync(mode: FileMode.writeOnly);
  }
  final previous = _umask(kViewKeyUmask);
  try {
    return File(path).openSync(mode: FileMode.writeOnly);
  } finally {
    _umask(previous);
  }
}

void _mkdir0700(String path) {
  if (Directory(path).existsSync()) throw const FormatException('view_key_exists');
  if (Platform.isWindows) {
    _winMkdirOwnerOnly(path);
    return;
  }
  final rc = _posixMkdir(path, kViewKeyDirMode);
  if (rc != 0) {
    final err = _errno();
    if (Directory(path).existsSync() || err == 17) {
      throw const FormatException('view_key_exists');
    }
    throw const FormatException('view_key_write');
  }
}

/// A killed export leaves `.shear-vk-<pid>-<time>`. Remove one only when the
/// pid is not this process, that pid is dead, and the directory is at least
/// 60 seconds old. Unknown liveness waits five minutes. It must still be a
/// real directory, mode 0700, not a link, and empty or holding only `key`.
void _sweepStaleViewKeyDirs(Directory parent) {
  if (!parent.existsSync()) return;
  for (final ent in parent.listSync(followLinks: false)) {
    if (ent is! Directory) continue;
    try {
      final name = ent.path.split(Platform.pathSeparator).last;
      if (!_staleViewKeyDir(name)) continue;
      if (FileSystemEntity.typeSync(ent.path, followLinks: false) ==
          FileSystemEntityType.link) {
        continue;
      }
      if (!Platform.isWindows) {
        final mode = ent.statSync().mode & 0x1ff;
        if (mode != kViewKeyDirMode) continue;
      }
      final kids = ent.listSync(followLinks: false);
      final onlyKey = kids.every((k) {
        if (k is! File) return false;
        return k.path.split(Platform.pathSeparator).last == 'key';
      });
      if (!onlyKey) continue;
      ent.deleteSync(recursive: true);
    } catch (_) {}
  }
}

const _deadViewKeyAgeUs = 60 * 1000000;
const _unknownViewKeyAgeUs = 5 * 60 * 1000000;

/// True when [name] is a leftover this process may delete.
bool _staleViewKeyDir(String name) {
  const prefix = '.shear-vk-';
  if (!name.startsWith(prefix)) return false;
  final rest = name.substring(prefix.length);
  final dash = rest.indexOf('-');
  if (dash <= 0 || dash >= rest.length - 1) return false;
  final owner = int.tryParse(rest.substring(0, dash));
  final born = int.tryParse(rest.substring(dash + 1));
  if (owner == null || born == null || owner <= 0) return false;
  if (owner == pid) return false;
  final age = DateTime.now().microsecondsSinceEpoch - born;
  final alive = _pidAlive(owner);
  // A pid that is dead here can still be live on another host sharing the
  // directory. Wait a minute. Unknown liveness waits five minutes.
  if (alive == false) return age >= _deadViewKeyAgeUs;
  if (alive == null) return age > _unknownViewKeyAgeUs;
  return false;
}

bool? _pidAlive(int owner) {
  if (owner <= 0) return false;
  if (Platform.isLinux || Platform.isAndroid) {
    return Directory('/proc/$owner').existsSync();
  }
  if (Platform.isWindows) return _winPidAlive(owner);
  return _posixPidAlive(owner);
}

bool? _posixPidAlive(int owner) {
  try {
    final kill = ffi.DynamicLibrary.process()
        .lookupFunction<_KillC, _KillDart>('kill');
    final rc = kill(owner, 0);
    if (rc == 0) return true;
    final err = _errno();
    if (err == 3) return false;
    if (err == 1) return true;
    return null;
  } catch (_) {
    return null;
  }
}

bool? _winPidAlive(int owner) {
  final kernel = ffi.DynamicLibrary.open('kernel32.dll');
  final open = kernel.lookupFunction<_OpenProcessC, _OpenProcessDart>('OpenProcess');
  final lastError = kernel.lookupFunction<_GetLastErrorC, _GetLastErrorDart>('GetLastError');
  final get = kernel.lookupFunction<_ExitCodeC, _ExitCodeDart>('GetExitCodeProcess');
  final close = kernel.lookupFunction<_CloseHandleC, _CloseHandleDart>('CloseHandle');
  // PROCESS_QUERY_LIMITED_INFORMATION
  final handle = open(0x1000, 0, owner);
  if (handle.address == 0) {
    // ERROR_INVALID_PARAMETER: no such process. Access denied stays unknown.
    final last = lastError();
    if (last == 87) return false;
    return null;
  }
  final code = malloc<ffi.Uint32>();
  try {
    final ok = get(handle, code);
    if (ok == 0) return null;
    return code.value == 259;
  } finally {
    malloc.free(code);
    close(handle);
  }
}

int _umask(int mask) {
  final lib = ffi.DynamicLibrary.process();
  if (Platform.isMacOS || Platform.isIOS) {
    final umask = lib.lookupFunction<_Umask16C, _Umask16Dart>('umask');
    return umask(mask);
  }
  final umask = lib.lookupFunction<_UmaskC, _UmaskDart>('umask');
  return umask(mask);
}

int _posixMkdir(String path, int mode) {
  final lib = ffi.DynamicLibrary.process();
  final raw = path.toNativeUtf8();
  try {
    if (Platform.isMacOS || Platform.isIOS) {
      final mkdir = lib.lookupFunction<_Mkdir16C, _Mkdir16Dart>('mkdir');
      return mkdir(raw, mode);
    }
    final mkdir = lib.lookupFunction<_MkdirC, _MkdirDart>('mkdir');
    return mkdir(raw, mode);
  } finally {
    malloc.free(raw);
  }
}

void _publishNew(String from, String to) {
  if (File(to).existsSync()) throw const FormatException('view_key_exists');
  debugViewKeyBeforeLink?.call(to);
  if (Platform.isWindows) {
    if (!_moveExclusive(from, to)) {
      if (File(to).existsSync()) throw const FormatException('view_key_exists');
      throw const FormatException('view_key_link');
    }
    try {
      _winProtectOwnerOnly(to);
    } catch (e) {
      try {
        File(to).deleteSync();
      } catch (_) {}
      rethrow;
    }
    return;
  }
  final err = _linkErrno(from, to);
  if (err == 0) return;
  // The file on disk decides. EEXIST is only a hint: a missing errno symbol
  // must not turn "the destination is there" into a hard-link error.
  if (File(to).existsSync() || err == 17) throw const FormatException('view_key_exists');
  // FAT, exFAT, and some shares have no hard links. Rename only when the
  // rename itself refuses to replace an existing file.
  if (debugViewKeyAllowRenameFallback && _renameNoReplace(from, to)) return;
  throw const FormatException('view_key_link');
}

/// Puts the file `from` at `to` only when nothing is there, in one step of the system's own: true when it is there
/// now, false when something stands at `to` (it is not touched), null when this place knows no such step.
bool? moveToEmptyPlace(String from, String to) {
  bool taken() => FileSystemEntity.typeSync(to, followLinks: false) != FileSystemEntityType.notFound;
  if (Platform.isWindows) return _moveExclusive(from, to) ? true : (taken() ? false : null);
  final err = _linkErrno(from, to);
  if (err == 0) {
    File(from).deleteSync();
    return true;
  }
  if (err == 17 || taken()) return false;
  try {
    return debugViewKeyAllowRenameFallback && _renameNoReplace(from, to) ? true : null;
  } on FormatException {
    return false; // view_key_exists: something stands there
  }
}

bool _moveExclusive(String from, String to) {
  final move = ffi.DynamicLibrary.open('kernel32.dll').lookupFunction<
      _MoveC,
      _MoveDart>('MoveFileExW');
  final src = from.toNativeUtf16();
  final dst = to.toNativeUtf16();
  // Flag 0: fail if [to] already exists. Do not replace it.
  final rc = move(src, dst, 0);
  malloc.free(src);
  malloc.free(dst);
  return rc != 0;
}

int _linkErrno(String from, String to) {
  final forced = debugViewKeyLinkErrno;
  if (forced != null) return forced;
  final lib = ffi.DynamicLibrary.process();
  final link = lib.lookupFunction<_LinkC, _LinkDart>('link');
  final a = from.toNativeUtf8();
  final b = to.toNativeUtf8();
  final rc = link(a, b);
  malloc.free(a);
  malloc.free(b);
  if (rc == 0) return 0;
  return _errno();
}

int _errno() {
  try {
    final f = ffi.DynamicLibrary.process()
        .lookupFunction<_ErrnoC, _ErrnoDart>(_errnoSymbol());
    return f().value;
  } catch (_) {
    return -1;
  }
}

/// glibc exports __errno_location. Bionic exports __errno. Darwin exports __error.
String _errnoSymbol() {
  if (Platform.isMacOS || Platform.isIOS) return '__error';
  if (Platform.isAndroid) return '__errno';
  return '__errno_location';
}

/// Linux renameat2 with RENAME_NOREPLACE. Other platforms cannot rename
/// without replacing, so this returns false and the publish fails closed.
bool _renameNoReplace(String from, String to) {
  if (!Platform.isLinux) return false;
  debugViewKeyBeforeRename?.call(to);
  try {
    final fn = ffi.DynamicLibrary.process()
        .lookupFunction<_RenameAt2C, _RenameAt2Dart>('renameat2');
    final a = from.toNativeUtf8();
    final b = to.toNativeUtf8();
    // AT_FDCWD is -100. RENAME_NOREPLACE is 1.
    final rc = fn(-100, a, -100, b, 1);
    malloc.free(a);
    malloc.free(b);
    if (rc == 0) return true;
    final err = _errno();
    if (File(to).existsSync() || err == 17) throw const FormatException('view_key_exists');
    return false;
  } catch (e) {
    if (e is FormatException) rethrow;
    if (File(to).existsSync()) throw const FormatException('view_key_exists');
    return false;
  }
}

/// Windows has no POSIX mode bits. Create [path] only if it is absent, with
/// a protected owner-only DACL. A failure writes nothing.
void _winMkdirOwnerOnly(String path) {
  _winApplyOwnerDacl(
    path,
    'D:P(A;OICI;FA;;;OW)',
    createDirectory: true,
  );
}

/// The published file carries this DACL itself. Inheritance from the temp
/// directory is not the control: a move can keep an inherited ACL.
void _winProtectOwnerOnly(String path) {
  _winApplyOwnerDacl(path, 'D:P(A;;FA;;;OW)', createDirectory: false);
}

void _winApplyOwnerDacl(
  String path,
  String sddlText, {
  required bool createDirectory,
}) {
  final adv = ffi.DynamicLibrary.open('advapi32.dll');
  final kernel = ffi.DynamicLibrary.open('kernel32.dll');
  final convert = adv.lookupFunction<_ConvertSddlC, _ConvertSddlDart>(
    'ConvertStringSecurityDescriptorToSecurityDescriptorW',
  );
  final getDacl = adv.lookupFunction<_GetDaclC, _GetDaclDart>('GetSecurityDescriptorDacl');
  final setInfo = adv.lookupFunction<_SetNamedC, _SetNamedDart>('SetNamedSecurityInfoW');
  final localFree = kernel.lookupFunction<_LocalFreeC, _LocalFreeDart>('LocalFree');
  final create = kernel.lookupFunction<_CreateDirC, _CreateDirDart>('CreateDirectoryW');
  final lastError = kernel.lookupFunction<_GetLastErrorC, _GetLastErrorDart>('GetLastError');
  final sddl = sddlText.toNativeUtf16();
  final sd = malloc<ffi.Pointer<ffi.Void>>();
  sd.value = ffi.nullptr;
  final sdSize = malloc<ffi.Uint32>();
  ffi.Pointer<_WinSecurityAttributes>? sa;
  ffi.Pointer<Utf16>? raw;
  ffi.Pointer<ffi.Int32>? present;
  ffi.Pointer<ffi.Pointer<ffi.Void>>? dacl;
  ffi.Pointer<ffi.Int32>? defaulted;
  ffi.Pointer<Utf16>? name;
  try {
    // LPCWSTR, then SDDL_REVISION_1. The revision is not the first argument.
    final converted = convert(sddl, 1, sd, sdSize);
    if (converted == 0) throw const FormatException('view_key_write');
    if (!createDirectory) {
      present = malloc<ffi.Int32>();
      dacl = malloc<ffi.Pointer<ffi.Void>>();
      defaulted = malloc<ffi.Int32>();
      final ok = getDacl(sd.value, present, dacl, defaulted);
      if (ok == 0 || present.value == 0) throw const FormatException('view_key_write');
      name = path.toNativeUtf16();
      // SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION.
      final rc = setInfo(name, 1, 0x80000004, ffi.nullptr, ffi.nullptr, dacl.value, ffi.nullptr);
      if (rc != 0) throw const FormatException('view_key_write');
      return;
    }
    sa = malloc<_WinSecurityAttributes>();
    sa.ref
      ..nLength = ffi.sizeOf<_WinSecurityAttributes>()
      ..descriptor = sd.value
      ..inheritHandle = 0;
    raw = path.toNativeUtf16();
    final rc = create(raw, sa);
    final err = rc == 0 ? lastError() : 0;
    if (rc != 0) return;
    // ERROR_ALREADY_EXISTS
    if (err == 183) throw const FormatException('view_key_exists');
    throw const FormatException('view_key_write');
  } finally {
    malloc.free(sddl);
    if (sd.value.address != 0) localFree(sd.value);
    malloc.free(sd);
    malloc.free(sdSize);
    if (sa != null) malloc.free(sa);
    if (raw != null) malloc.free(raw);
    if (present != null) malloc.free(present);
    if (dacl != null) malloc.free(dacl);
    if (defaulted != null) malloc.free(defaulted);
    if (name != null) malloc.free(name);
  }
}

// Signatures checked against the documented C prototypes:
// link(const char *, const char *) -> int
// mkdir(const char *, mode_t) -> int. Darwin mode_t is uint16_t. Elsewhere it is unsigned int.
// umask(mode_t) -> mode_t. Same split as mkdir.
// kill(pid_t, int) -> int. pid_t is a 32-bit int.
// OpenProcess(DWORD, BOOL, DWORD) -> HANDLE
// GetExitCodeProcess(HANDLE, LPDWORD) -> BOOL
// CloseHandle(HANDLE) -> BOOL
// MoveFileExW(LPCWSTR, LPCWSTR, DWORD) -> BOOL
// __errno_location(void) / __errno(void) / __error(void) -> int *
// renameat2(int, const char *, int, const char *, unsigned int) -> int
// ConvertStringSecurityDescriptorToSecurityDescriptorW(
//   LPCWSTR, DWORD, PSECURITY_DESCRIPTOR *, PULONG) -> BOOL
// GetSecurityDescriptorDacl(PSECURITY_DESCRIPTOR, LPBOOL, PACL *, LPBOOL) -> BOOL
// SetNamedSecurityInfoW(LPWSTR, SE_OBJECT_TYPE, SECURITY_INFORMATION, PSID, PSID, PACL, PACL) -> DWORD
// CreateDirectoryW(LPCWSTR, LPSECURITY_ATTRIBUTES) -> BOOL
// GetLastError(void) -> DWORD
// LocalFree(HLOCAL) -> HLOCAL
// SECURITY_ATTRIBUTES is DWORD, then LPVOID, then BOOL. On x64 the pointer is at offset 8.
typedef _LinkC = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _LinkDart = int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _MkdirC = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Uint32);
typedef _MkdirDart = int Function(ffi.Pointer<Utf8>, int);
typedef _UmaskC = ffi.Uint32 Function(ffi.Uint32);
typedef _UmaskDart = int Function(int);
typedef _Umask16C = ffi.Uint16 Function(ffi.Uint16);
typedef _Umask16Dart = int Function(int);
typedef _Mkdir16C = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Uint16);
typedef _Mkdir16Dart = int Function(ffi.Pointer<Utf8>, int);
typedef _KillC = ffi.Int32 Function(ffi.Int32, ffi.Int32);
typedef _KillDart = int Function(int, int);
typedef _OpenProcessC = ffi.Pointer<ffi.Void> Function(ffi.Uint32, ffi.Int32, ffi.Uint32);
typedef _OpenProcessDart = ffi.Pointer<ffi.Void> Function(int, int, int);
typedef _ExitCodeC = ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>);
typedef _ExitCodeDart = int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>);
typedef _CloseHandleC = ffi.Int32 Function(ffi.Pointer<ffi.Void>);
typedef _CloseHandleDart = int Function(ffi.Pointer<ffi.Void>);
typedef _MoveC = ffi.Int32 Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>, ffi.Uint32);
typedef _MoveDart = int Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>, int);
typedef _ErrnoC = ffi.Pointer<ffi.Int32> Function();
typedef _ErrnoDart = ffi.Pointer<ffi.Int32> Function();
typedef _RenameAt2C = ffi.Int32 Function(
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Uint32,
);
typedef _RenameAt2Dart = int Function(
  int,
  ffi.Pointer<Utf8>,
  int,
  ffi.Pointer<Utf8>,
  int,
);
typedef _GetDaclC = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Int32>,
);
typedef _GetDaclDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Int32>,
);
typedef _SetNamedC = ffi.Uint32 Function(
  ffi.Pointer<Utf16>,
  ffi.Int32,
  ffi.Uint32,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
);
typedef _SetNamedDart = int Function(
  ffi.Pointer<Utf16>,
  int,
  int,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
);
typedef _ConvertSddlC = ffi.Int32 Function(
  ffi.Pointer<Utf16>,
  ffi.Uint32,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _ConvertSddlDart = int Function(
  ffi.Pointer<Utf16>,
  int,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _CreateDirC = ffi.Int32 Function(ffi.Pointer<Utf16>, ffi.Pointer<_WinSecurityAttributes>);
typedef _CreateDirDart = int Function(ffi.Pointer<Utf16>, ffi.Pointer<_WinSecurityAttributes>);
typedef _GetLastErrorC = ffi.Uint32 Function();
typedef _GetLastErrorDart = int Function();
typedef _LocalFreeC = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
typedef _LocalFreeDart = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);

final class _WinSecurityAttributes extends ffi.Struct {
  @ffi.Uint32()
  external int nLength;

  external ffi.Pointer<ffi.Void> descriptor;

  @ffi.Int32()
  external int inheritHandle;
}

Future<void> writeViewOnlyStore(String path, String token) {
  final body = jsonEncode({
    'kind': kViewOnlyStoreKind,
    'network': kBookMagic,
    'view': token.trim(),
  });
  return writePrivateText(path, body);
}

String? readViewOnlyToken(String path) {
  try {
    final j = jsonDecode(File(path).readAsStringSync());
    if (j is! Map || j['kind'] != kViewOnlyStoreKind) return null;
    if (j['network'] != kBookMagic) return null;
    final v = j['view']?.toString().trim() ?? '';
    if (!v.startsWith('svk1')) return null;
    return v;
  } catch (_) {
    return null;
  }
}

/// [icaclsSave] is `icacls /save` text. Null means the DACL is protected and
/// has one ACE: `A;;FA;;;OW` on a file, or `A;OICI;FA;;;OW` on a folder.
/// Deny entries, the inherited `ID` flag, and any mask other than `FA` are rejected.
@visibleForTesting
String? protectedOwnerOnlyDaclError(String icaclsSave, {bool folder = false}) {
  const fileAce = 'A;;FA;;;OW';
  const folderAce = 'A;OICI;FA;;;OW';
  final want = folder ? folderAce : fileAce;
  final dacl = icaclsSave
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.startsWith('D:'))
      .toList();
  if (dacl.length != 1) return 'expected one D: line in $icaclsSave';
  final line = dacl.single;
  final aceAt = line.indexOf('(');
  if (aceAt < 0) return 'no ACE in $line';
  final flags = line.substring(2, aceAt);
  if (!flags.contains('P')) return 'DACL is not protected: $line';
  final aces = RegExp(r'\(([^)]*)\)').allMatches(line).map((m) => m.group(1)!).toList();
  if (aces.length != 1) return 'expected one ACE, found ${aces.length}: $line';
  if (aces.single != want) return 'ACE is ${aces.single}, want $want: $line';
  return null;
}

/// Kind only. A watch file from another network is still not a spend wallet.
bool isViewOnlyStoreFile(String path) {
  try {
    final f = File(path);
    // Asked on the screen's thread at the start and at every unlock: a sealed wallet, which may be hundreds of MB,
    // is told by the fields at its two ends.
    if (isSealedWalletFile(f)) return false;
    final j = jsonDecode(f.readAsStringSync());
    return j is Map && j['kind'] == kViewOnlyStoreKind;
  } catch (_) {
    return false;
  }
}

/// [isViewOnlyStoreFile] for the screen's thread. A small file and a sealed wallet are answered at once; a big file
/// that its two ends do not tell (cut short, or its fields in another order) is read whole beside the window.
FutureOr<bool> viewOnlyStoreForWindow(String path) {
  try {
    final f = File(path);
    if (!f.existsSync() || isSealedWalletFile(f)) return false;
    if (f.lengthSync() > 1 << 16) return Isolate.run(() => isViewOnlyStoreFile(path));
  } catch (_) {
    // As the question itself: what cannot be read is no watch-only file.
  }
  return isViewOnlyStoreFile(path);
}

Set<String> _watchDest20(ViewOnlyWallet w) {
  final out = <String>{};
  void addAddr(String? a) {
    if (a == null) return;
    final h = hash20FromAddress(a);
    if (h != null && h.length >= 20) out.add(_hex(Uint8List.sublistView(h, 0, 20)));
  }

  addAddr(encodeDestAddress(destCommitFromSpendPub(w.spendPub)));
  addAddr(vaultDest(w.address, viewKey: w.viewKey));
  // R01a D2: the dedicated mining dest, rebuilt from the view key.
  final mining20 = miningDest20ForWatch(viewKey: w.viewKey, spendPub: w.spendPub);
  if (mining20 != null && mining20.length >= 20) out.add(_hex(Uint8List.sublistView(mining20, 0, 20)));
  return out;
}

bool _owns(Map raw, Set<String> dest20, ViewOnlyWallet w) {
  final nc = _asBytes(raw['noteCommit']);
  if (nc != null) {
    for (final hex in dest20) {
      if (_eq(nc, noteCommitOfDest20(hexToBytes(hex)))) return true;
    }
  }
  final row20 = _asBytes(raw['dest20']);
  if (row20 != null && row20.length >= 20) {
    if (dest20.contains(_hex(Uint8List.sublistView(row20, 0, 20)))) return true;
  }
  final addr = (raw['address'] ?? '').toString();
  if (isDestAddress(addr)) {
    final h = hash20FromAddress(addr);
    if (h != null && dest20.contains(_hex(Uint8List.sublistView(h, 0, 20)))) return true;
  }
  final eph = _asBytes(raw['ephPub']);
  if (eph != null && eph.length == 32 && isDestAddress(addr)) {
    final rec = recognizeSilentDest(
      viewKey: w.viewKey,
      spendPub: w.spendPub,
      dest: addr,
      ephPub: eph,
    );
    if (rec != null) return true;
  }
  return false;
}

BigInt? _publicNanos(Map raw) {
  final commit = _asBytes(raw['commit']);
  final vp = raw['valueProof'];
  if (commit == null || vp is! Map) return null;
  final r = _asBytes(vp['R']);
  final z = _asBytes(vp['z']);
  if (r == null || z == null) return null;
  final claimed = tryU64Units(vp['v'] ?? raw['nanos']);
  if (claimed == null || claimed <= BigInt.zero) return null;
  if (!verifyValueUnits(commit, claimed, {'R': r, 'z': z})) return null;
  return claimed;
}

Object? _jsonify(Object? v) {
  if (v is Uint8List) return _hex(v);
  if (v is Map) {
    return {for (final e in v.entries) e.key.toString(): _jsonify(e.value)};
  }
  if (v is List) return [for (final item in v) _jsonify(item)];
  return v;
}

Uint8List? _asBytes(Object? v) {
  if (v is Uint8List) return v;
  if (v is List<int>) return Uint8List.fromList(v);
  if (v is String) {
    final s = v.startsWith('0x') ? v.substring(2) : v;
    if (s.isEmpty || s.length.isOdd) return null;
    if (!RegExp(r'^[0-9a-fA-F]+$').hasMatch(s)) return null;
    return hexToBytes(s);
  }
  return null;
}

bool _eq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _hex(Uint8List b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
