# Verify a release, and keep it where no one host can take it away

A release of Shear is a set of files (the Sentinel node packs with ShearK-Miner, the Continuum
wallet packs) and one sums file, `SHA256SUMS.txt`, that holds the SHA-256 of each. The files are
the same bytes wherever they are published. This page is for two people: someone who downloaded
a release and wants to know it is the real one, and someone who wants to keep a copy others can
use if a host or a domain disappears.

## Check what you downloaded

Put the files and `SHA256SUMS.txt` in one folder, then:

```sh
bash scripts/release/verify-release.sh --dir <folder>
```

It says by name which files of the release are not in the folder, and checks the ones that are, so
one pack can be checked by itself. With `--all` a file that is not there fails the run: use it when
you keep or publish the whole release.

It reads the files and prints `ok` or `DIFFERS` for each file the sums file names, and `NOT
CHECKED` for each file in the folder that the sums file does not name: nothing vouches for
such a file, and the run does not end well while one is there. (A signature of the sums file
that lies beside it is passed over; it is checked only when you give it with `--sig`.) It downloads, installs and
publishes nothing. A file that differs, or was not checked, must not be run. Without the script, `sha256sum -c
--ignore-missing SHA256SUMS.txt` in the folder checks the files the sums file names (it says
nothing of a file the sums file does not name), and on Windows
`certutil -hashfile <file> SHA256` prints a sum to compare by eye.

A sums file proves only that the files are the ones it names. Whether the sums file itself is
the real one is a second question, with two answers:

1. **More than one place.** Get `SHA256SUMS.txt` again from a place that does not share a host
   with the first (another mirror, a copy someone you trust kept), and give it to the script:

   ```sh
   bash scripts/release/verify-release.sh --dir <folder> --also <the second copy>
   ```

   Every copy must name the same files with the same sums. Someone who changes a release has to
   change it in every place at once.

2. **A signature**, when a release has one:

   ```sh
   bash scripts/release/verify-release.sh --dir <folder> --sig SHA256SUMS.txt.sig --key <public key file>
   ```

   The script checks that the key you give signed the sums file (signify for `.sig`,
   minisign for `.minisig`, GnuPG for `.asc`). Which key to trust is yours to decide: get it from more than one
   place too.

**Where this stands today.** Releases are published with sums and without a signature. The
script says so in its output ("not signed") and tells you to compare copies. Signing needs a
release key that is made, kept offline and published by the project's owner; the steps are in
the checklist below and none of them has been done by this document.

## Build it yourself

You do not need anyone's files. From a clone of the source at the release's tag:

- **Sentinel and ShearK-Miner:** `bash sentinel/pack/build_linux.sh` (and
  `bash sentinel/pack/build_windows.sh` for the Windows pack, on Linux). The builder fetches a
  pinned Node.js runtime and a pinned proof verifier source and checks both against sums kept
  in the tree (`sentinel/pack/NODE-RUNTIME.json`, the verifier's fetch script), so what it
  builds from is fixed by the source. Both can be given from a local copy instead, for a build
  with no network: see the settings at the top of `sentinel/pack/build_linux.sh`.
- **Continuum:** the Flutter app in `wallet/`, built with the Flutter version `README.md`
  names; the release workflows in `.github/workflows/` are its build steps.

A pack you build runs the same rules and joins the same network. Its bytes will usually not be
identical to the published pack: the build is repeatable on one builder, and compilers and
system libraries differ between machines. So a different SHA-256 for your own build is
expected, and is not a sign of tampering; what you check for your own build is the source you
built from (the tag, and the commit it names).

The source itself is checked the same way as any git history: the tag names one commit, the
commit names every file. Two clones from two hosts that show the same commit for the tag hold
the same source:

```sh
git rev-parse <tag>^{commit}
```

## Mirror a release

A mirror is the same files in one more place. Anyone can run one; it needs no permission and
no key, because every file is checked against the sums by whoever downloads it.

```sh
bash scripts/release/mirror-plan.sh --tag <tag> --dir <folder with the release files> [--names <list>]
```

prints the steps and runs none of them. Give `--names` if you make the release: the plan then joins
the check of the names to its steps 0 and 3 (steps 1 and 4 of the table below). In short:

| Step | What | Check |
| --- | --- | --- |
| 1 | If you make the release, first check the names with `full-version-names.sh --dir <folder> --names <list>`: the folder holds the files of the list written for this release, no other file and no folder, and each but PKGBUILD has its full three-part version in its name, as 11.3.2 (the sums file is not on the list; PKGBUILD is); then check the files with `verify-release.sh --all`. A copy of a release already out needs only `verify-release.sh --all`. Keep the sums file | `ok` for the names, if you checked them; then every file `ok` |
| 2 | Push the source with its tag to each git host you use (GitHub, Codeberg, a Forgejo of your own), each push after `no-private-files.sh <tag>` says ok (it looks for tests that are not published, in the tag and in its history), as the plan prints it | `git rev-parse <tag>^{commit}` is the same on each |
| 3 | Put the release files and the sums file on each host's release page | the same bytes on each |
| 4 | Add the folder to IPFS (`ipfs add -r --cid-version 1`) and pin it | the address is the folder's own hash: the same files give the same address anywhere |
| 5 | From another machine, download from each mirror and run `verify-release.sh --all --also <your kept sums>` | a mirror whose files differ is not a mirror |
| 6 | `git bundle create` a copy of the source that needs no host at all, after the same check as step 2 | `git bundle verify` |

The list for step 1 is written by hand for each release, from the versions being released: never made from the folder, and never from a version file in the code.

For the project's owner, to add signatures (not done yet):

- make a release key offline (signify, minisign or GnuPG; the first two keep it in one small key file);
- publish the public key in the source tree and in at least two other places that share no host;
- sign `SHA256SUMS.txt` for each release and publish the signature beside it on every mirror;
- say in the release notes which key signed it.

Nothing on this page needs a host of the project to be up. With a clone of the source and one
copy of the sums file, a release can be checked, built and handed on by anyone.
