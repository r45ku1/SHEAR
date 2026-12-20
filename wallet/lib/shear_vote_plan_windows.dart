import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'shear_shewall_acl.dart';

/// Windows vote plan (owner card A, combined-1120).
///
/// The plan lives in the user's local AppData (not Roaming, which a domain
/// profile copies to a server): `<LocalAppData>\Shear\wallets\<key>\vote`,
/// one folder per wallet store, so two wallets never share or replace each
/// other's plan. The vote folder and the plan file carry an explicit
/// owner-only list (the user, SYSTEM, Administrators; inheritance off), set
/// through the Windows security API and read back before the save returns.
/// A link, junction or other reparse point anywhere on the path, or at the
/// plan's name, is refused. The file is written to a temp name created with
/// its owner-only descriptor (`CREATE_NEW`), flushed, then moved over the
/// plan (`MoveFileExW`, replace + write-through).

/// `<localAppData>\Shear\wallets\<key>`: key is the first 16 hex digits of
/// the SHA-256 of the store folder's normalised, lower-cased path.
String windowsVotePlanRoot({required String localAppData, required String storeParent}) {
  final norm = p.windows.normalize(storeParent).toLowerCase();
  final key = sha256.convert(utf8.encode(norm)).toString().substring(0, 16);
  return p.windows.join(localAppData, 'Shear', 'wallets', key);
}

/// The local AppData folder (`FOLDERID_LocalAppData`), from the shell, not
/// from the environment.
String windowsLocalAppData() {
  if (!Platform.isWindows) throw StateError('vote_plan_mode');
  final shell = DynamicLibrary.open('shell32.dll');
  final ole = DynamicLibrary.open('ole32.dll');
  final getPath = shell.lookupFunction<
      Int32 Function(Pointer<Uint8>, Uint32, IntPtr, Pointer<Pointer<Utf16>>),
      int Function(Pointer<Uint8>, int, int, Pointer<Pointer<Utf16>>)>('SHGetKnownFolderPath');
  final free = ole.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('CoTaskMemFree');
  // {F1B32785-6FBA-4FCF-9D55-7B8E7F157091}
  const guid = [0x85, 0x27, 0xB3, 0xF1, 0xBA, 0x6F, 0xCF, 0x4F, 0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91];
  final id = calloc<Uint8>(16);
  final out = calloc<Pointer<Utf16>>();
  try {
    id.asTypedList(16).setAll(0, guid);
    final hr = getPath(id, 0, 0, out);
    if (hr != 0 || out.value == nullptr) throw StateError('vote_plan_mode');
    final path = out.value.toDartString();
    if (path.isEmpty) throw StateError('vote_plan_mode');
    return path;
  } finally {
    if (out.value != nullptr) free(out.value.cast());
    calloc.free(out);
    calloc.free(id);
  }
}

const _attrDirectory = 0x10;
const _attrReparse = 0x400;
const _invalidAttrs = 0xFFFFFFFF;
const _ownerInfo = 0x1;
const _daclInfo = 0x4;
const _protectedDacl = 0x80000000;
const _seFileObject = 1;

/// Writes [bytes] as `[dir]\[name]` (see the library doc). Throws
/// `StateError('vote_plan_exists')` when something is at the plan's name and
/// [replace] is off, or when it is not a plain file; `vote_plan_mode` for a
/// link on the path or any failure to set or read back the owner-only list.
void saveVotePlanWindows(String dir, String name, Uint8List bytes, {required bool replace}) {
  if (!Platform.isWindows) throw StateError('vote_plan_mode');
  final w = _Win32();
  final String sid;
  try {
    sid = windowsTokenUserSid();
  } on FormatException {
    throw StateError('vote_plan_mode');
  }
  final folder = p.normalize(p.absolute(dir));
  _ensureFolders(w, folder);
  _setOwnerOnly(w, folder, ownerOnlyDirSddl(sid));
  if (!shewallDaclIsOwnerOnly(_readSddl(w, folder), ownerSid: sid, directory: true)) {
    throw StateError('vote_plan_mode');
  }
  final dest = p.join(folder, name);
  final at = w.attrs(dest);
  if (at != _invalidAttrs) {
    if (at & (_attrReparse | _attrDirectory) != 0 || !replace) throw StateError('vote_plan_exists');
  }
  final tmp = p.join(folder, '.$name.${Random.secure().nextInt(1 << 30)}.tmp');
  try {
    createOwnerOnlyFileWin32(tmp, bytes, ownerOnlyFileSddl(sid));
  } on FormatException {
    throw StateError('vote_plan_mode');
  }
  var moved = false;
  try {
    // 0x1 replace existing, 0x8 write through. A move on one volume keeps
    // the temp file's descriptor.
    if (!w.move(tmp, dest, 0x1 | 0x8)) throw StateError('vote_plan_mode');
    moved = true;
    if (!shewallDaclIsOwnerOnly(_readSddl(w, dest), ownerSid: sid, directory: false)) {
      throw StateError('vote_plan_mode');
    }
  } catch (_) {
    w.delete(moved ? dest : tmp);
    rethrow;
  }
}

/// Creates the missing folders of [folder] and refuses any reparse point on
/// the way (each existing part is checked before the next is used).
void _ensureFolders(_Win32 w, String folder) {
  final parts = p.split(folder);
  var current = parts.first;
  for (var i = 0; i < parts.length; i++) {
    if (i > 0) current = p.join(current, parts[i]);
    var at = w.attrs(current);
    if (at == _invalidAttrs) {
      if (!w.mkdir(current)) throw StateError('vote_plan_mode');
      at = w.attrs(current);
    }
    if (at == _invalidAttrs || at & _attrDirectory == 0 || at & _attrReparse != 0) {
      throw StateError('vote_plan_mode');
    }
  }
}

/// Sets [path]'s owner and a protected DACL from [sddl].
void _setOwnerOnly(_Win32 w, String path, String sddl) {
  final sd = w.descriptor(sddl);
  final owner = calloc<Pointer<Void>>();
  final dacl = calloc<Pointer<Void>>();
  final present = calloc<Int32>();
  final defaulted = calloc<Int32>();
  final name = path.toNativeUtf16();
  try {
    if (w.sdOwner(sd, owner, defaulted) == 0 || owner.value == nullptr) throw StateError('vote_plan_mode');
    if (w.sdDacl(sd, present, dacl, defaulted) == 0 || present.value == 0 || dacl.value == nullptr) {
      throw StateError('vote_plan_mode');
    }
    final rc = w.setNamed(name, _seFileObject, _ownerInfo | _daclInfo | _protectedDacl, owner.value, nullptr,
        dacl.value, nullptr);
    if (rc != 0) throw StateError('vote_plan_mode');
  } finally {
    w.localFree(sd);
    calloc.free(owner);
    calloc.free(dacl);
    calloc.free(present);
    calloc.free(defaulted);
    malloc.free(name);
  }
}

/// [path]'s owner and DACL as SDDL, read from the file system.
String _readSddl(_Win32 w, String path) {
  final name = path.toNativeUtf16();
  final sd = calloc<Pointer<Void>>();
  final text = calloc<Pointer<Utf16>>();
  try {
    final none = Pointer<Pointer<Void>>.fromAddress(0);
    if (w.getNamed(name, _seFileObject, _ownerInfo | _daclInfo, none, none, none, none, sd) != 0 ||
        sd.value == nullptr) {
      throw StateError('vote_plan_mode');
    }
    if (w.toSddl(sd.value, 1, _ownerInfo | _daclInfo, text, Pointer<Uint32>.fromAddress(0)) == 0 ||
        text.value == nullptr) {
      throw StateError('vote_plan_mode');
    }
    return text.value.toDartString();
  } finally {
    if (text.value != nullptr) w.localFree(text.value.cast());
    if (sd.value != nullptr) w.localFree(sd.value);
    calloc.free(text);
    calloc.free(sd);
    malloc.free(name);
  }
}

class _Win32 {
  _Win32()
      : _kernel = DynamicLibrary.open('kernel32.dll'),
        _adv = DynamicLibrary.open('advapi32.dll');

  final DynamicLibrary _kernel;
  final DynamicLibrary _adv;

  late final _getAttrs =
      _kernel.lookupFunction<Uint32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('GetFileAttributesW');
  late final _createDir = _kernel.lookupFunction<Int32 Function(Pointer<Utf16>, Pointer<Void>),
      int Function(Pointer<Utf16>, Pointer<Void>)>('CreateDirectoryW');
  late final _moveEx = _kernel.lookupFunction<Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
      int Function(Pointer<Utf16>, Pointer<Utf16>, int)>('MoveFileExW');
  late final _deleteFile =
      _kernel.lookupFunction<Int32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('DeleteFileW');
  late final _localFree = _kernel
      .lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>('LocalFree');
  late final _fromSddl = _adv.lookupFunction<
      Int32 Function(Pointer<Utf16>, Uint32, Pointer<Pointer<Void>>, Pointer<Uint32>),
      int Function(Pointer<Utf16>, int, Pointer<Pointer<Void>>,
          Pointer<Uint32>)>('ConvertStringSecurityDescriptorToSecurityDescriptorW');
  late final sdOwner = _adv.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Pointer<Void>>, Pointer<Int32>),
      int Function(Pointer<Void>, Pointer<Pointer<Void>>, Pointer<Int32>)>('GetSecurityDescriptorOwner');
  late final sdDacl = _adv.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Int32>, Pointer<Pointer<Void>>, Pointer<Int32>),
      int Function(Pointer<Void>, Pointer<Int32>, Pointer<Pointer<Void>>, Pointer<Int32>)>('GetSecurityDescriptorDacl');
  late final setNamed = _adv.lookupFunction<
      Uint32 Function(Pointer<Utf16>, Int32, Uint32, Pointer<Void>, Pointer<Void>, Pointer<Void>, Pointer<Void>),
      int Function(Pointer<Utf16>, int, int, Pointer<Void>, Pointer<Void>, Pointer<Void>,
          Pointer<Void>)>('SetNamedSecurityInfoW');
  late final getNamed = _adv.lookupFunction<
      Uint32 Function(Pointer<Utf16>, Int32, Uint32, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>),
      int Function(Pointer<Utf16>, int, int, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>, Pointer<Pointer<Void>>)>('GetNamedSecurityInfoW');
  late final toSddl = _adv.lookupFunction<
      Int32 Function(Pointer<Void>, Uint32, Uint32, Pointer<Pointer<Utf16>>, Pointer<Uint32>),
      int Function(Pointer<Void>, int, int, Pointer<Pointer<Utf16>>,
          Pointer<Uint32>)>('ConvertSecurityDescriptorToStringSecurityDescriptorW');

  int attrs(String path) {
    final name = path.toNativeUtf16();
    try {
      return _getAttrs(name);
    } finally {
      malloc.free(name);
    }
  }

  /// A plain folder (its descriptor is set by the caller, before use).
  bool mkdir(String path) {
    final name = path.toNativeUtf16();
    try {
      return _createDir(name, nullptr) != 0;
    } finally {
      malloc.free(name);
    }
  }

  bool move(String from, String to, int flags) {
    final a = from.toNativeUtf16();
    final b = to.toNativeUtf16();
    try {
      return _moveEx(a, b, flags) != 0;
    } finally {
      malloc.free(a);
      malloc.free(b);
    }
  }

  void delete(String path) {
    final name = path.toNativeUtf16();
    try {
      _deleteFile(name);
    } finally {
      malloc.free(name);
    }
  }

  void localFree(Pointer<Void> ptr) {
    if (ptr != nullptr) _localFree(ptr);
  }

  /// A self-relative descriptor from [sddl]; free it with [localFree].
  Pointer<Void> descriptor(String sddl) {
    final text = sddl.toNativeUtf16();
    final out = calloc<Pointer<Void>>();
    try {
      if (_fromSddl(text, 1, out, Pointer<Uint32>.fromAddress(0)) == 0 || out.value == nullptr) {
        throw StateError('vote_plan_mode');
      }
      return out.value;
    } finally {
      calloc.free(out);
      malloc.free(text);
    }
  }
}
