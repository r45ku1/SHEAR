# Measuring where the wallet holds the screen's thread (stage 1 of 11.3.3)

- `build.py`: makes a copy of `lib/` without the screen parts and compiles `measure.dart` ahead of time.
  Two files lose their widgets (named in the script, it prints each cut); every other file goes in byte for byte.
- `measure.dart make <dir> <notes> <credits> <shares>`: a made-up wallet, built with the wallet's own claim
  builder on the tests' chain (test/support/qr_test_chain.dart), read by the wallet's own follow, saved by its own session.
- `measure.dart run <dir>`: opens a copy of it and times each cause once. One process is one run.
- `measure.dart live <dir> <seconds> <parts>`: the open wallet with blocks coming by the clock; how far it is behind.
- `measure.dart kill <dir>`: the program ends in the middle of a save.
- `measure.dart cut <dir> <ms>`, then `whole <dir>`: the program killed at a moment of its work, many times, and every wallet
  it left opened: no note, share, place or claim that was true by then is lost.
- `phone.py`, `phone_main.dart`: the wallet for a round on a device, with its own app id, a made-up wallet and a node
  inside the app; a strip shows the longest block of the screen's thread. Not the wallet: nothing under `lib/` knows it.
- `names.py`: names for the addresses of an Android record, from the symbols of a build with the same code, matched piece by piece.

It measures the work on the thread that also draws. It draws nothing.
