# ShearK-Miner pack dependencies

The zip carries everything the miner needs except the host C library (and,
on Windows, the system DLLs). It does not download a binary when the miner
starts. RandomX is inside the executable. libstdc++ and libgcc are inside
the executable. OpenSSL is a shared library next to it, and so is every
other shared library those files still name.

A row below is `bundled` or `system-guaranteed`. `pack_check.py` prints
`MISSING` and exits 1 when a built zip still needs something this table
does not leave on the host. This table has no MISSING row.

| Platform | Component | Status | What satisfies it |
| --- | --- | --- | --- |
| linux | RandomX | bundled | static librandomx.a inside ShearK-Miner |
| linux | OpenSSL libssl and libcrypto | bundled | copied beside the binary, loader path $ORIGIN |
| linux | any other non-system shared library those files need | bundled | same directory, closure walk in zip_unix.py |
| linux | libc, libm, libpthread, libdl, librt, libresolv, libutil, ld-linux | system-guaranteed | glibc |
| linux | libstdc++ and libgcc | bundled | static link; the shared objects are not shipped |
| windows | RandomX | bundled | static librandomx.a inside ShearK-Miner.exe |
| windows | OpenSSL libssl-3-x64.dll and libcrypto-3-x64.dll | bundled | beside the exe |
| windows | zlib1.dll and libzstd.dll when OpenSSL imports them | bundled | beside the exe; licences are LICENSES/Zlib.txt and LICENSES/BSD-3-Clause.txt |
| windows | any other non-system DLL the import closure names | bundled | beside the exe, and the pack stops if its licence is not on record |
| windows | the Windows system DLLs named in dep_table.py | system-guaranteed | Windows |
| windows | libstdc++, libgcc, and winpthread | bundled | static link; those DLLs are not shipped |
| macos | RandomX | bundled | static librandomx.a, when the Mac build runs |
| macos | OpenSSL libssl and libcrypto | bundled | zip_unix.py on macOS |
| macos | any other non-system dylib | bundled | closure walk in zip_unix.py |
| macos | libSystem and libc++ | system-guaranteed | macOS |

The macOS zip is a handoff. See `MACOS-HANDOFF.md`. This host did not build it.

Licence notices in every zip this row writes: `LICENSE`,
`THIRD_PARTY_NOTICES.txt`, `LICENSES/`, `NOTICES-BUNDLED.txt`,
`RUNTIME-VERSIONS.txt`, and `openssl-licenses/` for the Unix OpenSSL copies.
