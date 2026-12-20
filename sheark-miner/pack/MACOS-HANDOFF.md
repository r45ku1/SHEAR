# macOS ShearK-Miner pack handoff

This pack was not built on this machine. There is no Mac here. Do not treat
a Linux zip as a macOS miner.

On a Mac, from a clean checkout of this commit:

1. Install OpenSSL locally and pass its prefix as `OPENSSL_PREFIX`.
   `sheark-miner/pack/zip_unix.py` does not download OpenSSL.
2. `make -C sheark-miner OPENSSL_PREFIX=<prefix>`
3. `python3 sheark-miner/pack/zip_unix.py macos`
4. `python3 sheark-miner/pack/pack_check.py dist/ShearK-Miner-<ver>-macos.zip`

`<ver>` is `SHEAR_VERSION` in `sheark-miner/src/shear_hash.h`.

The zip is built on macOS so `ShearK-Miner` is Mach-O. `libSystem` and
`libc++` stay on the Mac. OpenSSL, and any other non-system dylib it needs,
are copied into the zip. Record the sha256 of the zip. Do not upload it
and do not tag a release from this handoff.
