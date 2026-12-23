# View key and watch-only audit

**History.** This file describes the earlier v12 test chain. The `shear` commands it names belong to the old command-line wallet, which is no longer built or shipped.

The view key is the wallet's scan secret (`shear-view-v1` over the spend seed). Export it from Closure or `shear view-key export` only after the warning. The file is the export. It is not written to logs and it is not sent anywhere.

The export is `svk1…`. It carries the view key, the public spend key, and the rest-frame hash. It does not carry the spend seed or the admit base scalar. `shear view-key export` refuses an existing `--out` path and the session file. The token is created at mode 0600 and linked into place.

The bytes are written in a new directory named `.shear-vk-<pid>-<time>`. That directory is mode 0700. The file is opened once, with umask 077 (`0x3F`), and the secret is written on that same handle, so it is born mode 0600. It is then linked onto the destination. An existing destination is never replaced.

A killed export can leave `.shear-vk-<pid>-<time>` behind. The next export deletes a leftover only when the pid is not this process. A dead pid is removed once the directory is at least 60 seconds old, because a parent shared across hosts can make a live export somewhere else look dead. If liveness cannot be told, the directory has to be more than five minutes old. It still has to be a real directory, not a link, mode 0700 on POSIX, and empty or holding only the temp file `key`. This process never deletes a directory named with its own pid, so one export does not remove another that is still writing. A name that is not `<pid>-<time>`, a directory with any other entry, or any other mode, is left where it is.

On Windows there are no POSIX mode bits, so 0600 and 0700 are not the control. The directory is created with `CreateDirectoryW` only when that name is absent, and with a protected owner-only DACL (`D:P(A;OICI;FA;;;OW)`). The file is written on the one handle that creates it, then given its own protected owner-only DACL (`D:P(A;;FA;;;OW)`). The published file does not rely on inheriting the directory ACL. If the name already exists, or the security call fails, the export refuses and writes nothing. Windows does not publish the file with `link`. It moves it with `MoveFileExW` and a flag that does not replace an existing path. A leftover `.shear-vk-<pid>-<time>` on Windows uses the same rule: the pid is not this process, the pid is dead and the directory is at least 60 seconds old, or liveness cannot be told and the directory is more than five minutes old. It is not a link, and it is empty or contains only `key`. A directory the process cannot delete is left in place.

`link` is not the same as "the file is already there". `EEXIST` is `view_key_exists`. A filesystem with no hard links (FAT, exFAT, some shares) returns another error. On Linux the export then renames the temp file with `renameat2` and `RENAME_NOREPLACE`, which fails closed if the destination appeared. Any other failure is `view_key_link`, and the destination is left untouched.

A watch store records `network` as this book's name. `readViewOnlyToken` refuses a store whose network is anything else. The GUI refusal looks only at the kind `shear-view-only-v1`, so a watch file from another network still gets the lock-screen refusal and is not opened as a spend wallet.

A watch-only wallet (`shear view-key import`, then `shear audit --chain`) can:

- name the home mailbox (`destCommit` of the public spend key) and the reserve mailbox
- list outputs sealed to those mailboxes
- add amounts that open from a public value proof

It cannot send. Flow, `shear send`, `shear sign`, `shear reserve`, and `shear rewards --claim` refuse with `view_only`. Flow Consolidate and Export shewall.bin are disabled in that session, and `consolidateSpendableNotes` throws `view_only` before it can post. The GUI refuses to watch a key while a full wallet is stored, and a watch session holds no spend seed. `bindIdentity` refuses on that ledger, so the spend seed cannot come back.

The GUI does not open a CLI watch store (`shear-view-only-v1` on disk) as a spend wallet. The lock screen shows: "This file is a watch-only view key, not a spend wallet. The GUI does not open it. Use shear audit. It cannot spend." It does not ask for a password and it does not replace the file. `shear audit` is how that store is watched.

Spent detection is not available. A spend tag is `x·Hp(P)` where `x = x_base + delta(note)` and `x_base` is the spend scalar. Holding `x_base` is enough to build an FS-1 spend, so it is not a view key. The chain does not publish a separate tag a view key can match. A posted change output is a fresh silent dest, and the body does not carry that dest's ephemeral key, so this key does not list the change and cannot tell that a send happened. The received total does not subtract spends, and the wallet does not mark notes spent. Received visible adds body-proven rows only, across batches, and is not Spendable: Spendable is what a send can use, and this wallet cannot send.

Hidden amounts (no public value proof) stay unknown. Opening them needs the same spend scalar.

A full audit that subtracts spends would need a consensus change that separates spend detection from the spend scalar. This wallet does not make that change.

On a Windows laptop, the export smoke test is this file only. From `wallet`, with Flutter on `PATH` and `flutter pub get` already done, run:

```
flutter test test/view_key_windows_smoke_test.dart
```

It skips the live export on every other system. A plain-file check in that file runs everywhere. On Windows it writes one temp file under the test's own temp directory and prints the raw `icacls` text of the folder, the temp key, and the published key. Each has one protected OWNER RIGHTS entry. A second write to the published key is refused. It does not use the network, a node, a chain, or a datadir. `icacls` ships with Windows.
