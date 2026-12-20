#!/usr/bin/env bash
set -euo pipefail
# WSL helper. SHEAR_SRC is the Windows checkout as WSL sees it (/mnt/c/Users/<you>/shear-testnet).
: "${SHEAR_SRC:?set SHEAR_SRC to the shear-testnet checkout}"
export PATH="$HOME/flutter-sdk/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
mkdir -p "$HOME/src"
rsync -a --delete \
  --exclude build --exclude dist --exclude .dart_tool --exclude .git \
  "$SHEAR_SRC/" "$HOME/src/shear-testnet/"
cd "$HOME/src/shear-testnet/wallet"
flutter pub get
ADMIT="$HOME/src/shear-testnet/crypto/native/admit"
cargo build --release --manifest-path "$ADMIT/Cargo.toml"
# The wallet library and the prover the Linux CMake installs into the bundle.
bash "$HOME/src/shear-testnet/crypto/native/qr/build-desktop-natives.sh"
DEFINE="$(python3 "$HOME/src/shear-testnet/crypto/native/stamp_admit_pin.py" --define "$ADMIT/target/release/libshear_admit.so")"
# The pin and build number are wallet/pubspec.yaml's (scripts/wallet_pin.sh).
eval "$(bash "$HOME/src/shear-testnet/scripts/wallet_pin.sh")"
flutter build linux --release --build-name="$WALLET_NAME" --build-number="$WALLET_BUILD" $DEFINE
echo "LINUX_BUILD_OK"
