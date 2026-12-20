# Known environment reds

A row here is a test that goes red because a gitignored build input is
absent on the machine. The product code is unchanged. Each row names the
test, why that input is missing, the failure text that marks this row, and
that the row is not a product bug.

A failure whose text is outside the text named in the row is a product or
build failure. Leave the test as it is.

## crypto/android_arm64_libs.test.js

Case: `libshear_admit.so is present for the APK and pin-matched`.

Why it goes red. The library
`wallet/android/app/src/main/jniLibs/arm64-v8a/libshear_admit.so` is
gitignored. `.gitignore` ignores `wallet/android/app/src/main/jniLibs/**/*.so`
and `wallet/android/app/src/main/jniLibs/**/*.sha256`. A checkout that has
not built the library fails `fs.existsSync` on that path. The absent
library is an environment red. This row is not a product bug.

How to tell it apart. The assertion message is
`libshear_admit.so is gitignored. android-admit CI builds it with NDK r27c.`
The other case in the same file, `minSdk is 29 and the script is arm64 with
16 KiB pages`, reads the committed Gradle file and the arm64 build script,
and checks an ELF header built in memory. That case does not open the
library. A library that is present and then fails the arm64, 16 KiB page,
or sha256 pin check is a build failure. A missing `.sha256` beside a
present library fails with `sha256 missing`.

`android-admit` and the full-suite android step build the library before
they run this file. A red after that build is outside this row.

## node/tests/test_node_pack_smoke.js

Case: `builds the linux pack, starts it on localhost, then stops it`.

Why it goes red. The case sets `SHEAR_NODE_OFFLINE=1` and
`CARGO_NET_OFFLINE=true`, then runs `node/pack/build_linux_pack.sh`. With
`SHEAR_NODE_OFFLINE=1` the script does not fetch the official Node.js
linux-x64 tarball. That tarball is not in git. `dist/` and `scratch/` are
gitignored, and the case keeps its cache under `scratch/`. With no cached
`node-v24.22.2-linux-x64.tar.xz` the script exits 1. The same flag exits 1
when `node_modules/` is missing. `node_modules/` is gitignored. The missing
cache is an environment red. This row is not a product bug.

How to tell it apart. The script writes one of these lines and exits before
it writes a pack:

`missing node-v24.22.2-linux-x64.tar.xz in the runtime cache and SHEAR_NODE_OFFLINE=1`

`node_modules is missing and SHEAR_NODE_OFFLINE=1`

A failure after that script exits 0 (archive members, the runtime pin,
boot, or the local stats and network reads) is a product failure.
