# biometric_storage 6.0.0-dev.9 (vendored)

Upstream: https://github.com/authpass/biometric_storage, the pub.dev archive
`biometric_storage-6.0.0-dev.9.tar.gz` (SHA-256 `689cdb591165d73c20b1d471fd19e695c651bbe69385c3b641356e86ebf3bc02`).
Licence: MIT, `LICENSE` kept byte-identical. Copyright (c) 2019 Herbert Poul.

The wallet keeps its remembered password behind this plugin (W56): an Android
Keystore key that needs a strong biometric for every use, opened through
BiometricPrompt with a CryptoObject, and on iOS/macOS a Keychain item with
biometry-current-set access control. It is vendored, not taken from pub.dev,
because the pub.dev package declares a Windows implementation that needs
`win32` 6, while the wallet's `file_picker` 8 and `flutter_secure_storage` 9
need `win32` 5. The wallet never stores the password on Windows, Linux or the
web, so those implementations are left out.

Every file here is byte-identical to upstream except:

| File | Change | Upstream SHA-256 | Shear SHA-256 |
| --- | --- | --- | --- |
| `pubspec.yaml` | Windows, Linux and web platforms and their dependencies (`win32`, `ffi`, `web`, `flutter_web_plugins`), dev dependencies and pub.dev metadata removed; `publish_to: none` | `dd3239e82ddedfbf0ce72807526527ab0d721fe4284f23d7235f50c989bcc4ce` | `ddf4421d61f4529b84c98270d847164033dc81238fa0a745d143533387dbdcb0` |
| `lib/biometric_storage.dart` | the Windows export removed | `0f871075c2edad278cad3cdada948a5cfc50b8476003870f72c522777b477d32` | `a27346ebbe59e20be83532da42da64ae0b1b6593c3341e587e46a51b8c180b59` |

Left out (not copied): `lib/src/biometric_storage_win32.dart` (`b38c0ea2953b8b8d770bd269eb39508f148468c7e157fcfb8afb89a1c9b7efdb`),
`lib/src/biometric_storage_win32_fake.dart` (`2e1f78ce748ff56fc2f46e597be543823e09429a8fd06b053fa3569104ec67d3`),
`lib/src/biometric_storage_web.dart` (`1ce2b1b66b5e72cd680f82f6fe04881df2d98cc930cb6c1c921512f1cad91bd3`), `linux/` (plugin source
`debb32d651b89477177f1f6cc7882b556ba47df8be0efcdad95a3c8c7dd8adcd`), `example/`, `test/`, `doc/`, `README.md`, `CHANGELOG.md`,
`analysis_options.yaml`.
