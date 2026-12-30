#!/usr/bin/env python3
"""phone.py <wallet folder> <out folder> <made-up wallet folder> <id suffix> <name> [pieces]: the wallet for a round on a device.

A copy of the wallet with its own app id and name, a made-up wallet and its chain inside, and phone_main.dart as its
start. The places of the copy that are changed are printed; the rest is the wallet byte for byte."""
import os, re, shutil, sys

wallet, out, made, suffix, name = sys.argv[1:6]
pieces = int(sys.argv[6]) if len(sys.argv) > 6 else 0  # as --dart-define=MADE_UP_PIECES says it
if not re.fullmatch(r'\.[a-z0-9]+', suffix):
    sys.exit('the app needs an id of its own')
if os.path.exists(out):
    sys.exit('the out folder is there already')
shutil.copytree(wallet, out, ignore=shutil.ignore_patterns('build', '.dart_tool', '.m1', 'dist', 'key.properties'))


def change(path, a, b):
    p = os.path.join(out, path)
    s = open(p, encoding='utf8').read()
    if s.count(a) != 1:
        sys.exit(f'{path}: {s.count(a)} times: {a[:80]}')
    print(f'CHANGED {path}: {a[:100]!r}')
    open(p, 'w', encoding='utf8').write(s.replace(a, b))


# The developers' own network, and the node inside the app as this machine's own: a made-up chain has no work in it.
change('lib/qr/qr_networks.dart', "  if (use['mainnet'] != null) return 'mainnet';\n  if (use['testnet'] != null) return 'testnet';\n  return null;", '  return null;')
change('lib/main.dart', '        ownMachine: !_hostAndroid,\n', '        ownMachine: true,\n')
change('lib/main.dart', '      hash: widget.qrHash ?? shearV3Native,\n', '      hash: (_) => null,\n')
change('lib/main.dart', '      hashOff: widget.qrHash == null ? qrHashOffUi : null,\n', '      hashOff: null,\n')
change('pubspec.yaml', '    - assets/licenses/THIRD_PARTY_NOTICES.txt\n', '    - assets/licenses/THIRD_PARTY_NOTICES.txt\n' + ''.join(f'    - assets/made-up/session.json{x}\n' for x in ([f'.{i}' for i in range(pieces)] or [''])) + '    - assets/made-up/chain.json\n')
# On Windows: a program of its own name, and every folder of the user's that a wallet looks in is one beside the
# program (phone_main.dart does not start otherwise). The one folder the wallet asks Windows itself
# for, that of the vote plan, is changed here too. The plugins ask Windows and go by these two names.
change('lib/shear_vote_plan.dart', '    localAppData: windowsLocalAppData(),\n', "    localAppData: Platform.environment['LOCALAPPDATA']!,\n")
exe = 'shear_' + re.sub(r'[^a-z0-9]+', '_', name.lower().replace('shear', '')).strip('_')
change('windows/CMakeLists.txt', 'set(BINARY_NAME "shear_wallet")', f'set(BINARY_NAME "{exe}")')
change('windows/runner/Runner.rc', 'VALUE "CompanyName", "com.shear"', 'VALUE "CompanyName", "com.shear.test"')
change('windows/runner/Runner.rc', 'VALUE "ProductName", "Shear"', f'VALUE "ProductName", "{name}"')
change('windows/runner/main.cpp', 'window.Create(L"Shear",', f'window.Create(L"{name}",')
change('windows/runner/main.cpp', '  // Application dir and System32 only.', '''  wchar_t own[MAX_PATH];
  const DWORD length = ::GetModuleFileNameW(nullptr, own, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return EXIT_FAILURE;
  std::wstring folder(own, length);
  folder = folder.substr(0, folder.find_last_of(L'\\\\')) + L"\\\\test-data";
  ::CreateDirectoryW(folder.c_str(), nullptr);
  for (const wchar_t* name : {L"APPDATA", L"LOCALAPPDATA", L"USERPROFILE", L"HOME", L"TEMP", L"TMP", L"SHEAR_DATA"}) {
    if (!::SetEnvironmentVariableW(name, folder.c_str())) return EXIT_FAILURE;
  }

  // Application dir and System32 only.''')
change('windows/runner/main.cpp', '#include <windows.h>\n', '#include <windows.h>\n\n#include <string>\n')
# On Linux: a program and an app id of its own; its folders come from HOME, which its starter sets, and
# phone_main.dart does not start when that is not beside the program.
change('linux/CMakeLists.txt', 'set(BINARY_NAME "shear_wallet")', f'set(BINARY_NAME "{exe}")')
change('linux/CMakeLists.txt', 'set(APPLICATION_ID "com.shear.shear_wallet")', f'set(APPLICATION_ID "com.shear.shear_wallet{suffix}")')
change('linux/runner/my_application.cc', 'gtk_window_set_title(window, "Shear")', f'gtk_window_set_title(window, "{name}")')
change('android/app/src/main/AndroidManifest.xml', 'android:label="Shear"', f'android:label="{name}"')
# On Android the system itself keeps it off the net, and it asks for neither the camera nor a fingerprint.
manifest = 'android/app/src/main/AndroidManifest.xml'
change(manifest, '<manifest xmlns:android="http://schemas.android.com/apk/res/android">', '<manifest xmlns:android="http://schemas.android.com/apk/res/android" xmlns:tools="http://schemas.android.com/tools">\n    <uses-permission android:name="android.permission.USE_FINGERPRINT" tools:node="remove"/>')
for name in ('INTERNET', 'USE_BIOMETRIC', 'CAMERA'):
    change(manifest, f'<uses-permission android:name="android.permission.{name}"/>', f'<uses-permission android:name="android.permission.{name}" tools:node="remove"/>')
shutil.copy(os.path.join(out, 'tool', 'measure1133', 'phone_main.dart'), os.path.join(out, 'lib', 'phone_main.dart'))
os.makedirs(os.path.join(out, 'assets', 'made-up'))
for f in ('session.json', 'chain.json'):
    shutil.copy(os.path.join(made, f), os.path.join(out, 'assets', 'made-up', f))
if pieces:
    whole = os.path.join(out, 'assets', 'made-up', 'session.json')
    data = open(whole, 'rb').read()
    step = -(-len(data) // pieces)
    for i in range(pieces):
        open(f'{whole}.{i}', 'wb').write(data[i * step:(i + 1) * step])
    os.remove(whole)
print('made', out)
