import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_view_key.dart';

/// Windows laptop. From wallet/, with Flutter on PATH and `flutter pub get`:
/// `flutter test test/view_key_windows_smoke_test.dart`
/// No network, node, chain, or datadir. `icacls` ships with Windows.
/// The test prints the raw icacls text of the private folder and the file.
void main() {
  test('icacls /save UTF-16LE with a D: path still yields one protected ACE', () {
    final dir = Directory.systemTemp.createTempSync('shear-vk-sddl-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final save = File('${dir.path}/view.key.acl');
    // The laptop file: UTF-16LE, BOM, CRLF, a D:\ name, then D:PAI.
    save.writeAsBytesSync(_utf16LeBom(
      'D:\\Users\\<you>\\AppData\\Local\\Temp\\view.key\r\n'
      'D:PAI(A;;FA;;;OW)\r\n',
    ));
    final body = _aclForCheck(_readIacls(save.path));
    print(body);
    expect(protectedOwnerOnlyDaclError(body), isNull, reason: body);
    final folder = File('${dir.path}/folder.acl');
    folder.writeAsBytesSync(_utf16LeBom(
      'D:\\Users\\<you>\\AppData\\Local\\Temp\\.shear-vk-1\r\n'
      'D:P(A;OICI;FA;;;OW)\r\n',
    ));
    expect(
      protectedOwnerOnlyDaclError(_aclForCheck(_readIacls(folder.path)), folder: true),
      isNull,
    );
  });

  test(
    'writePrivateText is owner-only and refuses a second write',
    () async {
      final dir = Directory.systemTemp.createTempSync('shear-vk-win-');
      addTearDown(() {
        debugViewKeyAtCreate = null;
        debugViewKeyBeforePublish = null;
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dest = File('${dir.path}\\view.key');
      const secret = 'svk1-windows-smoke';
      String? folder;
      String? tempFile;
      String? folderSave;
      String? tempSave;
      debugViewKeyAtCreate = (created, _) {
        tempFile = created;
        folder = File(created).parent.path;
      };
      debugViewKeyBeforePublish = (_) {
        folderSave = _printAcl('folder', folder!);
        tempSave = _printAcl('temp file', tempFile!);
      };
      await writePrivateText(dest.path, secret);
      expect(dest.existsSync(), isTrue);
      expect(dest.readAsStringSync(), secret);
      final published = _printAcl('published file', dest.path);
      expect(protectedOwnerOnlyDaclError(_aclForCheck(folderSave!), folder: true), isNull, reason: folderSave);
      expect(protectedOwnerOnlyDaclError(_aclForCheck(tempSave!)), isNull, reason: tempSave);
      expect(protectedOwnerOnlyDaclError(_aclForCheck(published)), isNull, reason: published);
      await expectLater(
        writePrivateText(dest.path, 'svk1-second'),
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message', 'view_key_exists'),
        ),
      );
      expect(dest.readAsStringSync(), secret);
    },
    skip: Platform.isWindows ? false : 'Windows export smoke',
  );
}

String _printAcl(String label, String path) {
  final human = Process.runSync('icacls', [path]);
  final savePath = '$path.acl';
  final saved = Process.runSync('icacls', [path, '/save', savePath, '/Q']);
  final body = _readIacls(savePath);
  try {
    File(savePath).deleteSync();
  } catch (_) {}
  print('--- icacls $label $path ---\n${human.stdout}${human.stderr}');
  print('--- icacls /save $label exit ${saved.exitCode} ---\n$body');
  return body;
}

List<int> _utf16LeBom(String text) {
  final bytes = <int>[0xFF, 0xFE];
  for (final unit in text.codeUnits) {
    bytes
      ..add(unit & 0xFF)
      ..add((unit >> 8) & 0xFF);
  }
  return bytes;
}

/// `icacls /save` is UTF-16LE, with a BOM and CRLF. A name on drive D: is also
/// a line that starts with `D:`, so the ACL is the line that contains `D:P`
/// (`D:P` or `D:PAI`). `P` is the protected flag.
String _readIacls(String path) {
  final bytes = File(path).readAsBytesSync();
  final bom = bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE;
  final utf16 = bom || (bytes.length >= 4 && bytes[1] == 0x00 && bytes[3] == 0x00);
  if (!utf16) return String.fromCharCodes(bytes);
  final start = bom ? 2 : 0;
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    final unit = bytes[i] | (bytes[i + 1] << 8);
    if (unit == 0xFEFF) continue;
    units.add(unit);
  }
  return String.fromCharCodes(units).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
}

String _aclForCheck(String decoded) {
  final text = decoded.replaceAll('\uFEFF', '').replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    final at = line.indexOf('D:P');
    if (at >= 0 && line.contains('(')) return line.substring(at);
  }
  return text;
}
