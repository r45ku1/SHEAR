import 'dart:io';

/// Tests: the access entries Windows itself lists for [path] (`icacls`,
/// from the system folder), read independently of the wallet's own
/// read-back. Each entry is `TRUSTEE:(flags)`.
List<String> windowsAclEntries(String path) {
  final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  final out = Process.runSync('$root\\System32\\icacls.exe', [path]);
  if (out.exitCode != 0) throw StateError('icacls ${out.exitCode}: ${out.stderr}');
  final lines = (out.stdout as String).split(RegExp(r'\r?\n'));
  final entries = <String>[];
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    if (line.trim().isEmpty || line.startsWith('Successfully processed')) continue;
    // The first line starts with the path itself.
    if (i == 0 && line.startsWith(path)) line = line.substring(path.length);
    final e = line.trim();
    if (e.contains(':(')) entries.add(e);
  }
  return entries;
}

/// Why [path]'s list is not owner-only (the user, SYSTEM and
/// Administrators, none inherited, directories with (OI)(CI)), or null.
String? windowsOwnerOnlyProblem(String path, {required bool directory}) {
  final user = '${Platform.environment['USERDOMAIN']}\\${Platform.environment['USERNAME']}'.toLowerCase();
  const others = {r'nt authority\system', r'builtin\administrators'};
  final entries = windowsAclEntries(path);
  final trustees = <String>{};
  for (final e in entries) {
    final cut = e.indexOf(':(');
    final who = e.substring(0, cut).toLowerCase();
    final flags = e.substring(cut + 1);
    if (flags.contains('(I)')) return 'inherited entry $e';
    if (who != user && !others.contains(who)) return 'other trustee $e';
    if (directory && !(flags.contains('(OI)') && flags.contains('(CI)'))) return 'directory entry without (OI)(CI): $e';
    trustees.add(who);
  }
  if (!trustees.contains(user)) return 'the user is not listed: $entries';
  return null;
}
