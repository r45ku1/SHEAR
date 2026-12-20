// Made by wallet/tool/launchpad_code.mjs from the launchpad's code; do not edit by hand.
// test/qr_launchpad_code_test.dart fails when it is not the hash of the files below.
// (R167; docs/qr/R09-QUILL-TOKEN-SPEC.md section 2.7.)

/// The launchpad's program id.
const String kQrLaunchpadProgram = 'shear-token-launchpad-v1';

/// The files that make the launchpad's code, in the order they are hashed.
const List<String> kQrLaunchpadFiles = [
  'crypto/native/qr/wallet/src/launchpad.rs',
  'crypto/qr/creator_words.txt',
  'wallet/lib/qr/qr_launchpad.dart',
  'wallet/lib/qr/qr_launchpad_panel.dart',
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrLaunchpadCodeHash = '4c5ef0d95553df2836aa5b5ae5d6d5b04bce2bb15dca8cc57df1f02e18e15eefea774951503833d39f0edf6c0b56db8a';

/// The vortice key that adds the launchpad to this build of the wallet.
const String kQrLaunchpadKey = 'vort1qyv8x6r9v9ez6ar0ddjkuttvv96kucmgwpskgttkx9x9auxe24fa72pk4fd44ewk6kcyhn3tk9wu4rx90hclqtscu90wl6nhf9g4qwpn6w0sahmvpdtdhzsffxkft';
