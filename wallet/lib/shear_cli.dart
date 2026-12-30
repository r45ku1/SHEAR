import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'shear_admit.dart';
import 'shear_checkpoint.dart' show CheckpointPin;
import 'shear_ctf.dart';
import 'shear_eip712.dart';
import 'shear_identity.dart';
import 'shear_ledger.dart';
import 'shear_public_confirm.dart';
import 'shear_request_guard.dart';
import 'shear_levy.dart';
import 'shear_read_sync.dart';
import 'shear_reserve.dart';
import 'shear_password_key.dart' show kPasswordKeyText, passwordKeyDiffers;
import 'shear_session.dart';
import 'shear_vote_plan.dart';
import 'shear_shewall.dart';
import 'shear_light_sync.dart';
import 'shear_tip_tick.dart';
import 'shear_view_key.dart';
import 'mine_view_key.dart';
import 'miner_stats.dart';
import 'shear_vortex.dart';

/// Public wallet pin. Keep in lock-step with [kWalletVersion] in main.dart.
const kCliVersion = '11.3.3';

/// GUI surface each command covers. Tests assert this map stays complete.
const kCliGuiCoverage = <String, String>{
  'create': 'Closure — Create',
  'restore': 'Closure — Import shewall.bin',
  'unlock': 'lock screen',
  'status': 'Continuum',
  'id': 'Continuum — Copy ID (she1)',
  'dest': 'Continuum — Copy dest (ssa1 mining mailbox)',
  'balance': 'Continuum spendable / pending',
  'reread': kChainRereadLabel,
  'receive': 'the one spendable address (not the mining mailbox)',
  'send': 'Flow — sign and post a spend',
  'sign': 'Flow / vote / lock — sign with spend key',
  'vote': 'Vortex — The Reserve vote (signed)',
  'rewards': 'Vortex — The Reserve staked / accrued / claim',
  'history': 'Shearview',
  'tx': 'Shearview — Advanced / raw CTF transcript',
  'backup': 'Closure — Export shewall.bin',
  'view-key': 'Closure — export or import a view key',
  'audit': 'watch-only scan of a view key',
  'password': 'Closure — set / change password',
  'reset': 'Closure — explicit book reset',
  'sync': 'Closure — node link and sync',
  'reserve': 'Vortex — The Reserve lock / vote / withdraw',
  'vortex': 'Vortex — create vort1, register, call, list',
  'miner-stats': 'Flux — My miner stats (signed session, automatic)',
  'revoke-links': 'Flux — Revoke links',
  'version': 'title pin',
  'help': 'this help',
};

const kCliRootCommands = [
  'help',
  'version',
  'create',
  'restore',
  'unlock',
  'status',
  'id',
  'dest',
  'balance',
  'reread',
  'receive',
  'send',
  'sign',
  'vote',
  'rewards',
  'history',
  'tx',
  'backup',
  'view-key',
  'audit',
  'password',
  'reset',
  'sync',
  'reserve',
  'vortex',
  'miner-stats',
  'revoke-links',
];

const kCliReserveSubs = ['status', 'lock', 'vote', 'withdraw', 'rewards', 'claim'];

/// W23: the Reserve subcommands that post; each binds the node first.
const kCliReservePostSubs = {'lock', 'vote', 'withdraw', 'claim'};
const kCliVortexSubs = ['list', 'show', 'create', 'register', 'call', 'remove'];
// X12: pool pull is gone (W14); a typed `sign pull` still gets its refusal.
const kCliSignSubs = ['flow', 'vote', 'lock'];

const kCliHelp = '''
Shear wallet CLI $kCliVersion  (GUI pin $kCliVersion)
Book magic: $kBookMagic
A send uses a live ADMITv3 proof.
$kPublicNodeEverySendCopy

Every GUI function has a command. Nested --help prints that command only.
Password never belongs on argv (it shows in ps). Use --password-file or
SHEAR_WALLET_PASSWORD. Node RPC defaults to http://127.0.0.1:18332.

Usage:
  shear <command> [options]
  shear help
  shear <command> --help

Commands (GUI surface):
  help                 this help
  version              pin, magic, platforms
  create               Closure — new identity + password
  restore              Closure — import shewall.bin
  unlock               lock screen
  status               Continuum overview
  id                   Continuum — she1 (Copy ID)
  dest                 Continuum — ssa1 mining mailbox (Copy dest)
  balance              Continuum spendable + pending
  reread               $kChainRereadLabel
  receive              the one spendable address (not the mining mailbox)
  send                 Flow — sign + pay she1 or ssa1
  sign                 sign Flow / Reserve vote / lock
  vote                 The Reserve vote (signed kind=vote)
  rewards              The Reserve staked + accrued + claim
  history              Shearview
  tx <id>              Shearview — Advanced / raw CTF transcript
  backup               Closure — export shewall.bin
  view-key             export or import a read-only view key
  audit                watch-only scan (received coins; spends are not visible)
  password             Closure — set / change password
  reset                explicit reset off a foreign-book shewall
  sync                 Closure — headers + compact blocks from local node
  reserve              Vortex — The Reserve (lock | vote | withdraw | status)
  vortex               create vort1 | register | call | list | show | remove
  miner-stats          Flux — your own miner's stats from the pool (signed, automatic)
  revoke-links         Flux — close every stats link your miner printed

Global options:
  --store PATH         session.json (default: OS app-support path)
  --password-file PATH read password (no trailing-newline strip beyond one \\n)
  --rpc URL            local node (default http://127.0.0.1:18332)
  --public-ok          required before a node that is not on this device is contacted
  --json               machine-readable stdout
  --network MAGIC      must be $kBookMagic today; shear-v1 waits for genesis
  -h, --help           help

Examples:
  shear create --store ./session.json --password-file ./pw
  shear dest --store ./session.json --password-file ./pw
  shear send --to she1… --amount 0.001 --password-file ./pw
  shear sign flow --to ssa1… --amount 0.001 --password-file ./pw
  shear vote --choice hold --password-file ./pw
  shear vortex create --id mydapp --origin https://example.com/dapp --source-file ./dapp.json
  shear vortex register --vort1 'vort1.…'
  shear vortex call --id mydapp --kind send --to ssa1… --amount 0.001

Mainnet shear-v1 is not live. This CLI refuses to emit that book.
''';

class _BufSink implements IOSink {
  _BufSink(this.buf);
  final StringBuffer buf;
  @override
  void writeln([Object? o = '']) => buf.writeln(o);
  @override
  void write(Object? o) => buf.write(o);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Run the CLI. Returns process exit code. Does not call [exit].
Future<int> runShearCli(
  List<String> argv, {
  StringBuffer? stdout,
  StringBuffer? stderr,
  Map<String, String>? env,
}) async {
  armWalletConnect();
  final gotEnv = env ?? Platform.environment;
  armLocalRpcFromEnv(gotEnv);
  final outBuf = stdout ?? StringBuffer();
  final errBuf = stderr ?? StringBuffer();
  final out = _BufSink(outBuf);
  final err = _BufSink(errBuf);
  return guardShearCli(() => _run(argv, out, err, gotEnv), err);
}

/// Runs one CLI command. A throw becomes its exit code and one stderr line
/// that names the failure, not a url, a dest or a path ([shownFailure]).
Future<int> guardShearCli(Future<int> Function() body, StringSink err) async {
  try {
    return await body();
  } on FormatException catch (e) {
    err.writeln(sessionFileFaultText(e.message) ?? shownFailure(e.message));
    return 2;
  } on ArgumentError catch (e) {
    err.writeln(shownFailure('${e.message}'));
    return 2;
  } catch (e) {
    // W17 (owner ruling A): the levy refusal in plain words, as the GUI.
    if (e is StateError && e.message == 'fee_short') {
      err.writeln(kErrFeeShort);
      return 2;
    }
    // The two failures of a save that have a sentence of their own.
    if (e is StateError && sessionSaveMetOther(e)) {
      err.writeln(kSessionOtherText);
      return 2;
    }
    if (passwordKeyDiffers(e)) {
      err.writeln(kPasswordKeyText);
      return 2;
    }
    // Owner card 5 Dec 2026: a send of more than Spendable prints the one
    // line the GUI shows ([notEnoughSpendableCopy]), a refusal like fee_short.
    if (e is StateError && (isNotEnoughSpendableCopy(e.message) || isLevyShortCopy(e.message))) {
      err.writeln(e.message);
      return 2;
    }
    // V10 (FUX r6 P3-3): a StateError prints its message, never Dart's
    // 'Bad state: ' prefix; it still goes through shownFailure.
    err.writeln(shownFailure(e is StateError ? e.message : e));
    return 1;
  }
}

Future<int> _run(List<String> argv, IOSink out, IOSink err, Map<String, String> env) async {
  final args = [...argv];
  if (args.isEmpty || args.first == 'help' || args.contains('-h') && args.length == 1) {
    out.writeln(kCliHelp.trimRight());
    return 0;
  }
  final cmd = args.removeAt(0);
  if (cmd == '-h' || cmd == '--help') {
    out.writeln(kCliHelp.trimRight());
    return 0;
  }
  if (!kCliRootCommands.contains(cmd)) {
    err.writeln('unknown command: $cmd');
    err.writeln('Try: shear help');
    return 2;
  }
  if (args.contains('-h') || args.contains('--help')) {
    out.writeln(_commandHelp(cmd));
    return 0;
  }
  final flags = _parseFlags(args);
  if (flags.rest.contains('-h') || flags.rest.contains('--help')) {
    out.writeln(_commandHelp(cmd));
    return 0;
  }
  final network = flags['network'] ?? env['SHEAR_NETWORK'] ?? kBookMagic;
  if (network == kMagicMainnet) {
    err.writeln(jsonEncode({
      'ok': false,
      'emit': false,
      'reason': 'clock_wait',
      'magic': kMagicMainnet,
      'detail': 'mainnet is not cut. This CLI stays on $kBookMagic.',
    }));
    return 3;
  }
  if (network != kBookMagic) {
    err.writeln('unsupported network $network (this pin is $kBookMagic)');
    return 2;
  }

  switch (cmd) {
    case 'help':
      out.writeln(kCliHelp.trimRight());
      return 0;
    case 'version':
      return _version(out, flags.json);
    case 'create':
      return _create(out, err, flags, env);
    case 'restore':
      return _restore(out, err, flags, env);
    case 'unlock':
      return _unlock(out, err, flags, env);
    case 'status':
      return _status(out, err, flags, env);
    case 'id':
      return _id(out, flags, env);
    case 'dest':
      return _dest(out, err, flags, env);
    case 'balance':
      return _balance(out, err, flags, env);
    case 'reread':
      return _reread(out, err, flags, env);
    case 'receive':
      return _receive(out, flags, env);
    case 'send':
      return _send(out, err, flags, env);
    case 'sign':
      return _sign(out, err, flags, env);
    case 'vote':
      return _vote(out, err, flags, env);
    case 'rewards':
      return _rewards(out, err, flags, env);
    case 'history':
      return _history(out, err, flags, env);
    case 'tx':
      return _tx(out, err, flags, env);
    case 'backup':
      return _backup(out, err, flags, env);
    case 'view-key':
      return _viewKey(out, err, flags, env);
    case 'audit':
      return _audit(out, err, flags, env);
    case 'password':
      return _password(out, err, flags, env);
    case 'reset':
      return _reset(out, err, flags, env);
    case 'sync':
      return _sync(out, err, flags, env);
    case 'reserve':
      return _reserve(out, err, flags, env);
    case 'vortex':
      return _vortex(out, err, flags, env);
    case 'miner-stats':
      return _minerStats(out, err, flags, env);
    case 'revoke-links':
      return _revokeLinks(out, err, flags, env);
    default:
      err.writeln('unknown command: $cmd');
      return 2;
  }
}

class _Flags {
  _Flags(this.map, this.rest, this.json);
  final Map<String, String> map;
  final List<String> rest;
  final bool json;
  String? operator [](String k) => map[k];
}

_Flags _parseFlags(List<String> args) {
  final map = <String, String>{};
  final rest = <String>[];
  var json = false;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--json') {
      json = true;
      continue;
    }
    if (a.startsWith('--') && a.contains('=')) {
      final eq = a.indexOf('=');
      map[a.substring(2, eq)] = a.substring(eq + 1);
      continue;
    }
    if (a.startsWith('--') && !a.contains('=') && i + 1 < args.length) {
      final next = args[i + 1];
      final name = a.substring(2);
      if (!next.startsWith('-') || (name == 'amount' && _isAmountToken(next))) {
        map[name] = args[++i];
        continue;
      }
    }
    if (a.startsWith('--')) {
      map[a.substring(2)] = '1';
      continue;
    }
    rest.add(a);
  }
  return _Flags(map, rest, json);
}

bool _isAmountToken(String s) {
  final t = s.trim();
  if (t == 'NaN' || t == 'Infinity' || t == '-Infinity' || t == '+Infinity') return true;
  return RegExp(r'^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$').hasMatch(t);
}

/// 2^63-1 nanos. The int nanos path cannot name a larger exact amount.
final BigInt kMaxCliNanos = BigInt.parse('9223372036854775807');

/// Null when [raw] is a positive SHE amount with at most 11 decimal places,
/// at or below [kMaxCliNanos].
String? sheAmountError(String? raw, {required String missing}) {
  if (raw == null) return missing;
  final s = raw.trim();
  if (s.isEmpty) return 'amount is empty';
  final lower = s.toLowerCase();
  if (lower == 'nan' || lower == 'infinity' || lower == '+infinity' || lower == '-infinity') {
    return 'amount must be a finite number of SHE';
  }
  if (s.contains('e') || s.contains('E')) return 'amount must be a decimal number of SHE';
  if (s.startsWith('-') || s.startsWith('+')) return 'amount must be greater than zero';
  final parsed = parseSheDecimalToNanos(s);
  if (parsed == null) {
    final frac = RegExp(r'^\d+\.(\d+)$').firstMatch(s);
    if (frac != null && frac.group(1)!.length > 11) {
      return 'amount has more than 11 decimal places';
    }
    return 'amount must be a positive number of SHE';
  }
  final n = BigInt.parse(parsed);
  if (n <= BigInt.zero) return 'amount must be greater than zero';
  if (n > kMaxCliNanos) return 'amount is too large';
  return null;
}

/// Exact nanos digit string. Null when [sheAmountError] would reject [raw].
String? sheAmountNanos(String? raw) {
  if (sheAmountError(raw, missing: 'amount') != null) return null;
  return parseSheDecimalToNanos(raw!.trim());
}

BigInt _sheNanos(String? raw, {required String missing}) {
  final bad = sheAmountError(raw, missing: missing);
  if (bad != null) throw FormatException(bad);
  return BigInt.parse(parseSheDecimalToNanos(raw!.trim())!);
}

String _commandHelp(String cmd) {
  switch (cmd) {
    case 'create':
      return '''
shear create — Closure: new wallet

  --store PATH
  --password-file PATH   required (or SHEAR_WALLET_PASSWORD)
  --confirm-file PATH    optional; must match password

Writes a sealed session.json. Prints she1 and Copy dest.
''';
    case 'restore':
      return '''
shear restore — Closure: import shewall.bin

  --file PATH            shewall.bin
  --store PATH
  --password-file PATH   password of that shewall
  --birth-height N       $kRestoreBirthPrompt
  --mined                $kRestoreMinedPrompt
''';
    case 'unlock':
      return '''
shear unlock — open a sealed session

  --store PATH
  --password-file PATH
''';
    case 'status':
      return 'shear status — Continuum: she1, dest, spendable, pending, height, magic\n';
    case 'id':
      return 'shear id — print she1 (Copy ID). Never a dest. Never mine to this alone.\n';
    case 'dest':
      return 'shear dest — print the dedicated mining dest (one-time; --json adds its mineBase certificate for ShearK --mine-base and its viewKey, the stats key that opens your miner page and cannot spend: save it to a file only you can read (mode 0600) and pass ShearK --view-key-file <file>, or set SHEAR_VIEW_KEY). ShearK login is ssa1.worker\n';
    case 'balance':
      return 'shear balance — spendable and pending SHE\n';
    case 'reread':
      return 'shear reread — $kChainRereadLabel\n';
    case 'receive':
      return 'shear receive — the one spendable address (not the mining mailbox)\n';
    case 'send':
      return '''
shear send — Flow

  --to she1…|ssa1…       required
  --amount SHE           required
  --all                  in place of --amount: send all of Spendable after the fee
  --memo TEXT            optional
  --store PATH
  --password-file PATH
  --rpc URL
  --dry-run              read and plan locally; not signed, not posted, nothing saved

Fee is space (weight), not a percent of what you send.
A send signs with the spend key (same as GUI Send); a dry run signs nothing.
A send uses a live ADMITv3 proof.
''';
    case 'sign':
      return '''
shear sign — sign with the spend key (never prints the key)

  shear sign flow --to she1…|ssa1… --amount SHE [--memo TEXT]
      Same as `shear send`. A send uses a live ADMITv3 proof.
  shear sign vote --choice increase|decrease|hold
      Signed Reserve vote (kind=vote).
  shear sign lock --amount SHE
      Signed Reserve lock.

  --dry-run   read and plan locally; flow and lock are not signed, a vote is signed; nothing is posted or saved
  --password-file PATH
''';
    case 'vote':
      return '''
shear vote --choice increase|decrease|hold

Signed Reserve vote. Alias of `shear reserve vote` / `shear sign vote`.
One vote for each one-π lock. GUI: Vortex → The Reserve → Cast vote.
''';
    case 'rewards':
      return '''
shear rewards — staked + accrued locked return in the Reserve

  shear rewards                 print staked, idle, accrued, projected, claimDue
  shear rewards --claim         post the stake claim that is due
  shear reserve claim           stake claim, not a principal withdraw
  shear reserve withdraw        principal and the arrival stub (GUI unlock)

Reserve rate: set automatically by the protocol inside every node before each epoch. No operator, developer or vote can enter, set or change it. It is fixed for the epoch.
Extra mint is the locked return only.
The locked return is newly minted by the protocol: a period's locked return in the block that mines its stake claim, the part-period locked return in the block that mines the withdraw. It doesn't come from any pool or pot of existing Shear, and nobody holds your coins.
''';
    case 'history':
      return 'shear history — Shearview rows (id, kind/type, height, confirmations n/9, confirmed only at 9)\n';
    case 'tx':
      return 'shear tx <id> — Shearview Advanced / raw: the CTF transcript for one Shearview row\n';
    case 'backup':
      return 'shear backup --out shewall.bin — Closure export (encrypted with session password)\n';
    case 'miner-stats':
      return '''
shear miner-stats — Flux: your own miner's stats

  --pool URL             the pool (default $kPublicPoolHttp; or SHEAR_POOL_HTTP)
  --json                 the pool's stats object

Signs a fresh pool challenge with the mining dest's stats key and reads that
one miner's stats. No key is a command argument; nothing secret is printed.
$kMinerStatsPrivacyLine
''';
    case 'revoke-links':
      return '''
shear revoke-links — Flux: close every printed stats link

  --pool URL             the pool (default $kPublicPoolHttp; or SHEAR_POOL_HTTP)
  --json

Signs a fresh pool challenge with the mining dest's stats key; the pool
closes every link your miner printed. A link otherwise lasts 30 days.
$kMinerStatsPrivacyLine
''';
    case 'view-key':
      return '''
shear view-key — read-only view key

  export --acknowledge --out view.key
  import --file view.key --store watch.json

The export cannot spend and cannot see spends. It is written to --out,
not to the log. --acknowledge is required. The key is not a command argument.
''';
    case 'audit':
      return '''
shear audit — watch-only scan

  --store watch.json     from view-key import
  --view-file view.key   or the export file
  --chain chain.json

Prints received coins this key can see. Spends are not visible and are
not subtracted. This wallet cannot send.
''';
    case 'password':
      return 'shear password — set or change the session password (--password-file, --confirm-file)\n';
    case 'reset':
      return 'shear reset — drop a foreign-book shewall and mint a new identity on $kBookMagic\n';
    case 'sync':
      return 'shear sync — pull headers + compact blocks from --rpc (default 127.0.0.1:18332)\n';
    case 'reserve':
      return '''
shear reserve — Vortex / The Reserve

  shear reserve status
  shear reserve lock --amount SHE     signed lock
  shear reserve vote --choice increase|decrease|hold
  shear reserve withdraw
''';
    case 'vortex':
      return '''
shear vortex — vort1 create, register, use

  shear vortex list
  shear vortex show --id PROGRAM
  shear vortex create --id PROGRAM --origin https://host/path --source-file FILE [--name LABEL]
      Mint a vort1. key (origin URL + bundle hash). Same as GUI paste-and-create.
      Third-party mint is refused by consensus; this only issues the pin.
  shear vortex register --vort1 'vort1.…' [--source-file FILE]
      Fetch origin (or use --source-file), verify bundle, add to this wallet.
  shear vortex call --id PROGRAM --kind send|lock|vote --to DEST --amount SHE
      Sign a Flow that names that vortice programId (utilise a registered vortice).
  shear vortex remove --id PROGRAM
      Drop from this wallet only. Origin stays. The Reserve cannot be removed.
''';
    case 'version':
      return 'shear version — pin $kCliVersion, magic $kBookMagic, platform matrix\n';
    default:
      return kCliHelp;
  }
}

int _version(IOSink out, bool json) {
  final body = {
    'ok': true,
    'pin': kCliVersion,
    'magic': kBookMagic,
    'admit': 'ADMITv3',
    'gui': true,
    'cli': true,
    'platforms': ['macos', 'windows', 'linux', 'archlinux', 'android'],
    'executables': {
      'macos': ['Shear.app / shear-wallet-<pin>-macos.dmg', 'shear (CLI)'],
      'windows': ['shear_wallet.exe', 'shear.exe (CLI)'],
      'linux': ['shear_wallet', 'shear (CLI)'],
      'archlinux': ['PKGBUILD + shear_wallet', 'shear (CLI)'],
      'android': ['shear-wallet-<pin>-android.apk'],
    },
    'mainnet': false,
  };
  out.writeln(json ? jsonEncode(body) : 'Shear wallet $kCliVersion  magic $kBookMagic  GUI+CLI\nA send uses a live ADMITv3 proof.');
  return 0;
}

String _readPassword(_Flags flags, Map<String, String> env) {
  final path = flags['password-file'];
  if (path != null && path.isNotEmpty) {
    var s = File(path).readAsStringSync();
    if (s.endsWith('\n')) s = s.substring(0, s.length - 1);
    if (s.endsWith('\r')) s = s.substring(0, s.length - 1);
    return s;
  }
  final envPw = env['SHEAR_WALLET_PASSWORD'];
  if (envPw != null && envPw.isNotEmpty) return envPw;
  throw const FormatException('need --password-file or SHEAR_WALLET_PASSWORD');
}

ShearSession _session(_Flags flags) {
  final path = flags['store'];
  if (path != null && path.isNotEmpty) return ShearSession(store: File(path));
  return ShearSession();
}

Future<ShearIdentity> _needId(ShearSession session, _Flags flags, Map<String, String> env) async {
  await session.loadOrCreate();
  if (session.identity != null && session.sealed && session.password != null) {
    session.refuseOtherWritersFromNow();
    return session.identity!;
  }
  if (session.needsUnlock || (session.sealed && session.identity == null)) {
    final id = await session.unlock(_readPassword(flags, env));
    // CA-R12-1: this command works on the file as it loaded it. A save over
    // a copy another command wrote meanwhile is refused, never written over.
    session.refuseOtherWritersFromNow();
    return id;
  }
  // An identity only in memory (no sealed store on disk) would hand out a
  // dest no later run can open (WH F-N45).
  throw const FormatException('no wallet — run shear create');
}

/// A send's own new stealth dests (its change, a pay to its own code) are
/// written to the CLI session before the body leaves.
void wireCliStealthPersist(ShearLedger ledger, ShearSession session) {
  ledger.durablePersist = () async {
    session.rememberedDests = {...session.rememberedDests, ...ledger.exportedDests()}.toList();
    session.rememberedStealth = {...session.rememberedStealth, ...ledger.exportStealthDests()};
    // W5: the notes this send holds, as the GUI saves them.
    session.rememberedNotes = ledger.exportNotesForSession();
    session.rememberedLockDebitRows = ledger.exportLockDebitRows();
    session.rememberedMerges = ledger.exportMergesForSession();
    await session.persistDurable();
  };
}

/// CA-R12-2: the save after the node took a post. The post cannot be taken
/// back, so a write that fails does not hide it: the failure is named on
/// stderr, the caller still prints what was posted, and the command exits
/// non-zero (the file is behind until a later command saves).
Future<bool> _saveAfterPost(IOSink err, ShearSession session) async {
  try {
    await session.persistDurable();
    return true;
  } catch (e) {
    err.writeln(cliNotSavedLine(e));
    return false;
  }
}

/// What the CLI prints when the node took a post and the wallet file could
/// not be written after it.
String cliNotSavedLine(Object e) => 'not saved: ${shownFailure(e is StateError ? e.message : e)}';

/// W5 (whitepaper v3.0 section 9: a failed read shows as "syncing" or as the
/// error itself, never as zero): a figure only after a real read in this
/// process, the GUI's gate ([ShearLedger.spendableFigureReady]).
/// The pending figure ([_cliPendingSum]): the exact text of its summed
/// units (WH17-2), behind the Spendable gate. Null when a part of the sum has
/// no known units (owner ruling C-590: no figure then; WH23-1, CA-R23-1).
/// The sum is read before the gate.
String? _cliPendFigure(ShearLedger ledger, ShearIdentity id) {
  final pending = _cliPendingSum(ledger, id);
  return cliPendingFigure(pending, ready: ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode));
}

/// The figure of a pending sum: [kCliSyncing] before a read, the exact text
/// when every part had known units, else null (no figure).
String? cliPendingFigure(({BigInt units, bool exact}) pending, {required bool ready}) {
  if (!ready) return kCliSyncing;
  return pending.exact ? formatSheSum(pending) : null;
}

/// The Spendable figure: the exact text of the units [ShearLedger.spendableOwnedNanos]
/// named (skeptic SPEND, 29 Nov; C-548), behind the same gate.
String _cliSpendFigure(ShearLedger ledger, ShearIdentity id) {
  ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode);
  return ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode)
      ? formatSheNanos(ledger.spendableFigureNanos)
      : kCliSyncing;
}

/// What the text output prints for a figure with unknown units (owner card
/// 30 Nov: a plain hyphen, which every terminal draws; --json gives null).
const String kCliUnknown = '-';

String cliFigureText(String? figure) =>
    figure == null ? kCliUnknown : figure == kCliSyncing ? figure : '$figure SHE';

/// This wallet's coins that are not Spendable yet, each counted once, as the
/// GUI's two lines show them: a received coin short of its confirmations, and
/// own change or a merge output not mined yet. ([ShearLedger.pendingNanos] adds an
/// unmined note to the row that names it, so a saved send's change read twice.)
/// Exact only when every Unconfirmed part had known units (CA-R22-1); the
/// unmined change is notes, exact by their nanos.
({BigInt units, bool exact}) _cliPendingSum(ShearLedger ledger, ShearIdentity id) {
  final unconfirmed = ledger.unconfirmedIncomingSum(id.address, paymentCode: id.paymentCode);
  return (
    units: unconfirmed.units + ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode),
    exact: unconfirmed.exact,
  );
}

/// W22 (WH P2-3, Supply P2-1): status, balance and tx read the node once, as
/// send does, before they print a figure. A public node without --public-ok
/// is not contacted, and a node that cannot be reached or a read that fails
/// leaves the figure at "syncing" with the reason on stderr. The read never
/// merges, re-posts or consolidates ([ShearLedger.followWorker]).
Future<ShearLedger> _readFigureLedger(
  IOSink err,
  _Flags flags,
  Map<String, String> env,
  ShearIdentity id,
  ShearSession session, {
  bool forceReread = false,
}) async {
  final rpc = _rpc(flags, env);
  ShearPoolClient? client;
  if (remoteWarningNeeded(normalizeWalletRpc(rpc)) && flags['public-ok'] != '1') {
    err.writeln('not read: a public node needs --public-ok. $kRemoteNodeWarning');
  } else {
    _warnPublicIp(err, rpc);
    client = await _rpcClient(err, rpc, consent: _cliConsent(flags, rpc));
  }
  final ledger = ShearLedger(pool: client)..followWorker = true;
  _bindLedger(ledger, id, session);
  ledger.noteFileHeldChainBook(session.heldChainBook);
  final repairing = forceReread || ledger.savedBookNeedsReread;
  if (repairing) {
    await ledger.dropChainFiguresForReread();
    _rememberChainBook(ledger, session);
    await session.persistDurable();
    err.writeln(kChainRereadLine);
  }
  if (client == null) {
    _cliCoverageLine(err, ledger);
    return ledger;
  }
  try {
    final fault = debugCliReadFault;
    if (fault != null) await fault();
    await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
  } catch (e) {
    err.writeln('not read: ${shownFailure(e)}');
  } finally {
    client.close();
  }
  if (repairing) {
    _rememberChainBook(ledger, session);
    await session.persistDurable();
  }
  _cliCoverageLine(err, ledger);
  if (!ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode)) {
    final why = ledger.spendableReadError;
    err.writeln('syncing: ${why.isEmpty ? kCliSyncing : shownFailure(why)}');
  } else if (ledger.headerHostTip > ledger.bookTip) {
    // X5 follow-up: one read checks a bounded run of headers and the bodies
    // under them. A read that ended below the node tip says where it stopped.
    // Z7: the node tip is the one this read answered, never the saved tip.
    err.writeln(cliReadShortLine(ledger.bookTip, ledger.headerHostTip));
  }
  return ledger;
}

/// X5 follow-up: the stderr line of a read that verified headers to [reached]
/// while the node is at [nodeTip].
String cliReadShortLine(int reached, int nodeTip) =>
    'syncing: headers verified to $reached of $nodeTip; read again to reach the tip';

/// Test seam (Z8): runs inside the CLI read, before the node read, as a
/// read fault would. Null outside tests.
Future<void> Function()? debugCliReadFault;

/// What the CLI prints in place of a figure before a real read.
const String kCliSyncing = 'syncing';

/// PE-82: `sync` read no live tip from the node this run.
const String kCliTipNotRead = 'not read';

/// Test seam: the CLI's own bind of a ledger to a session.
void bindCliLedger(ShearLedger ledger, ShearIdentity id, ShearSession session) => _bindLedger(ledger, id, session);

/// C-856: where this wallet's coins were read from, when that is not the
/// whole chain ([ShearLedger.coverageNotice]). One stderr line; none for a
/// wallet read from height 1.
void _cliCoverageLine(StringSink err, ShearLedger ledger) {
  final notice = ledger.coverageNotice;
  if (notice.isNotEmpty) err.writeln(notice);
}

/// Test seam: the checkpoint a test chain's book verifies against, installed
/// in every ledger the CLI binds (a shipped build installs the release pin
/// itself). Null outside tests.
CheckpointPin? debugCliCheckpoint;

/// Test seam (V4): stands in for the vault reward claim the CLI posts, whose
/// proof needs a full vault period of verified chain, so a test reaches the
/// CLI's own branches after it (the dry-run line, the save). U4: it gets the
/// `local` binding the CLI gives the real post, so a test pins that a dry
/// claim can post nothing. Null outside tests.
Future<({ShearTx tx, Map<String, int> settled})?> Function({required bool local})? debugCliVaultClaim;

void _bindLedger(ShearLedger ledger, ShearIdentity id, [ShearSession? session]) {
  ledger.bindIdentity(id);
  final pin = debugCliCheckpoint;
  if (pin != null) ledger.installCheckpoint(pin);
  if (session == null) return;
  if (session.rememberedDests.isEmpty && session.rememberedTxs.isEmpty && session.rememberedStealth.isEmpty) {
    _restoreSessionBook(ledger, id, session);
    return;
  }
  applyUserArchive(ledger, {
    'dests': session.rememberedDests,
    'stealth': session.rememberedStealth,
    'destCount': session.rememberedDestCount,
    'destIndex': session.rememberedDestIndex,
    'sealedHeight': session.rememberedSealedHeight,
    if (session.rememberedChainGenesis != null && session.rememberedChainGenesis!.isNotEmpty)
      'chainGenesis': session.rememberedChainGenesis,
    'txs': session.rememberedTxs,
  });
  _restoreSessionBook(ledger, id, session);
}

/// W5 (CA P2-2): the session's notes, the merges and lock debits that hold
/// them, the body-scan cursor and a pending fork point, in the GUI login's
/// order (main.dart, after the archive), so a CLI send never plans over a
/// note the GUI holds. The verified headers the GUI saved are this book's.
void _restoreSessionBook(ShearLedger ledger, ShearIdentity id, ShearSession session) {
  final headers = verifiedHeaderStorePath(session.store.path);
  if (headers.isNotEmpty) ledger.bindHeaderStore(headers);
  if (session.rememberedNotes.isNotEmpty) {
    ledger.restoreSessionNotes(session.rememberedNotes, covered: session.rememberedNotesCovered, paymentCode: id.paymentCode);
    ledger.restoreSessionMerges(session.rememberedMerges);
    ledger.restoreSessionLockDebits(session.rememberedLockDebitRows);
  }
  ledger.restoreBodyScan(
    required: session.rememberedBodyProof,
    scanTo: session.rememberedBodyScanTo,
    leaves: session.rememberedBodyLeaves,
  );
  // C-856: the restore's coverage start comes back with the cursor, as at
  // the GUI login. Without it the coverage reads from height 1 here.
  if (session.rememberedRestore) {
    ledger.resumeSavedRestore(
      birthHeight: session.rememberedBirthHeight,
      hasMined: session.rememberedHasMined,
      scanStart: session.rememberedRestoreScanStart,
    );
  }
  ledger.applyPendingForkPoint();
}

/// W5 (FUX P3-3): the CLI send's progress, one stderr line per change, so a
/// 90-180 s gap between batches is never silent.
SendProgress cliSendProgress(StringSink err) {
  final p = SendProgress();
  var last = '';
  p.onChange = () {
    final line = sendPhaseLabel(p);
    if (line == last) return;
    last = line;
    err.writeln(line);
  };
  return p;
}

String _voteChoice(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'increase':
    case 'up':
    case 'increase bonus':
      return kVoteIncrease;
    case 'decrease':
    case 'down':
    case 'decrease bonus':
      return kVoteDecrease;
    case 'hold':
    case 'leave':
    case 'leave bonus as-is':
      return kVoteHold;
    default:
      throw FormatException('vote choice must be increase|decrease|hold (got $raw)');
  }
}

String _rpc(_Flags flags, Map<String, String> env) =>
    normalizeWalletRpc(flags['rpc'] ?? env['SHEAR_RPC'] ?? kWalletDefaultSeed);

void _warnPublicIp(IOSink err, String rpc) {
  if (!remoteWarningNeeded(normalizeWalletRpc(rpc))) return;
  err.writeln('warning: $kRemoteNodeWarning');
}

/// A public Shear host is not contacted unless the operator passed --public-ok.
/// V6 (PA r6 P3-F): a --dry-run binds and reads the node like the real
/// command (Z5), so the gate is the same for it: there is no dry exemption.
int? _needPublicOk(IOSink err, _Flags flags, String rpc) {
  if (!remoteWarningNeeded(normalizeWalletRpc(rpc))) return null;
  if (flags['public-ok'] == '1') return null;
  err.writeln('refusing public node without --public-ok. $kRemoteNodeWarning');
  return 2;
}

/// Z5: a Reserve post (vote, claim, withdraw) may go to the --rpc
/// node when it is on this device (loopback only: a LAN or remote own node
/// is not, and needs --public-ok as any other node does), or to any other
/// node with --public-ok. The
/// vote, claim and withdraw paths gate on it ([publicNodePostAllowed]);
/// [cliAllowsPublicPost] alone is false for every own node.
bool _cliPostConsent(_Flags flags, String rpc) =>
    !remoteWarningNeeded(normalizeWalletRpc(rpc)) || flags['public-ok'] == '1';

bool _cliConsent(_Flags flags, String rpc) =>
    cliAllowsPublicPost(rpc: rpc, publicOk: flags['public-ok'] == '1');

Future<ShearPoolClient?> _rpcClient(IOSink err, String rpc, {required bool consent}) async {
  final client = ShearPoolClient(userUrl: rpc);
  if (isPublicWalletHost(rpc)) {
    client.publicConsent = consent;
    client.remoteWarningSeen = consent;
    return client;
  }
  final host = Uri.tryParse(rpc)?.host ?? '';
  if (host.isEmpty) {
    client.close();
    err.writeln(kOwnNodeUrlError);
    return null;
  }
  // Loopback, LAN, and a remote own node are the only target. A LAN --rpc
  // is not dropped in favour of 127.0.0.1.
  final accepted = await acceptOwnNodeUrl(rpc);
  if (accepted == null) {
    client.close();
    err.writeln(kOwnNodeUrlError);
    return null;
  }
  client.useOwnNode(accepted);
  if (remoteWarningNeeded(accepted)) client.remoteWarningSeen = consent;
  return client;
}

Future<int> _create(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  await session.loadOrCreate();
  if (session.hasStoredWallet) {
    err.writeln('wallet_already_stored');
    return 2;
  }
  final pw = _readPassword(flags, env);
  String? confirm;
  final cpath = flags['confirm-file'];
  if (cpath != null) {
    confirm = File(cpath).readAsStringSync().replaceAll(RegExp(r'[\r\n]+$'), '');
  }
  await session.setPassword(pw, confirm: confirm);
  final id = session.identity!;
  final ledger = ShearLedger();
  _bindLedger(ledger, id, session);
  final dest = ledger.currentDest(id.address, paymentCode: id.paymentCode);
  final body = {
    'ok': true,
    'magic': kBookMagic,
    'she1': id.paymentCode,
    'dest': dest,
    'store': session.store.path,
  };
  out.writeln(flags.json ? jsonEncode(body) : 'created  she1=${id.paymentCode}\ndest  $dest\nstore ${session.store.path}');
  return 0;
}


bool _cliHasMined(_Flags flags) {
  final raw = flags['mined'];
  if (raw == null) return false;
  switch (raw.trim().toLowerCase()) {
    case '':
    case '1':
    case 'yes':
    case 'true':
      return true;
    case '0':
    case 'no':
    case 'false':
      return false;
  }
  throw const FormatException(kRestoreMinedPrompt);
}

Future<int> _restore(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  // A date is refused before the shewall is opened. The answers are not printed.
  final int? birth = flags['birth-height'] == null
      ? null
      : parseBirthHeight(flags['birth-height']!);
  final mined = _cliHasMined(flags);
  final file = flags['file'] ?? flags.rest.cast<String?>().firstWhere((_) => true, orElse: () => null);
  if (file == null || file.isEmpty) throw const FormatException('restore needs --file shewall.bin');
  final session = _session(flags);
  if (session.hasStoredWallet) {
    err.writeln('wallet_already_stored');
    return 2;
  }
  final ledger = ShearLedger();
  final reserve = ShearReserve();
  final pw = _readPassword(flags, env);
  Map<String, dynamic>? flux;
  final id = await importEncryptedShewall(
    src: File(file),
    password: pw,
    ledger: ledger,
    reserve: reserve,
    onVortices: (v) => session.deployedVortices = v,
    onFlux: (j) => flux = j,
  );
  session.identity = id;
  session.rememberedDests = ledger.exportedDests();
  session.rememberedStealth = ledger.exportStealthDests();
  session.rememberedTxs = [
    for (final t in ledger.shearviewTxs(id.address)) t.toJson(),
  ];
  final answers = RestoreAnswers(birthHeight: birth, hasMined: mined);
  ledger.beginRestore(answers);
  session.rememberedBodyScanTo = ledger.bodyScanTo;
  session.rememberedRestore = true;
  session.rememberedBirthHeight = answers.birthHeight;
  session.rememberedHasMined = answers.hasMined;
  session.rememberedRestoreScanStart = ledger.restoreScanStart;
  if (session.rememberedReserve == null && reserve.portals.isNotEmpty) {
    final dest = ledger.currentDest(id.address, paymentCode: id.paymentCode);
    session.rememberedReserve = cliPortalSnapshot(reserve, dest, DateTime.now().millisecondsSinceEpoch,
        claim: cliClaimDue(ledger, id, dest));
  }
  // Taken only once the import has gone through.
  if (flux != null) session.applyFluxBackup(flux!);
  await session.setPassword(pw, confirm: pw);
  out.writeln(flags.json
      ? jsonEncode({'ok': true, 'she1': id.paymentCode, 'store': session.store.path, 'file': file})
      : 'restored  she1=${id.paymentCode}\nstore ${session.store.path}');
  return 0;
}

Future<int> _unlock(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  await session.loadOrCreate();
  final id = await session.unlock(_readPassword(flags, env));
  out.writeln(flags.json ? jsonEncode({'ok': true, 'she1': id.paymentCode}) : 'unlocked  she1=${id.paymentCode}');
  return 0;
}

Future<int> _status(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = await _readFigureLedger(err, flags, env, id, session);
  final dest = ledger.currentDest(id.address, paymentCode: id.paymentCode);
  final spend = _cliSpendFigure(ledger, id);
  final pend = _cliPendFigure(ledger, id);
  final Object height =
      ledger.spendableFigureReady(id.address, paymentCode: id.paymentCode) ? ledger.bookTip : kCliSyncing;
  final body = {
    'ok': true,
    'pin': kCliVersion,
    'magic': kBookMagic,
    'she1': id.paymentCode,
    'dest': dest,
    'spendable': spend,
    'pending': pend,
    // X5 (FUX P3-3): the height is the verified tip after a live read (the
    // tip the GUI shows), and syncing before one, as Closure says.
    'height': height,
    'store': session.store.path,
    'rpc': _rpc(flags, env),
  };
  if (flags.json) {
    out.writeln(jsonEncode(body));
  } else {
    out.writeln('Shear $kCliVersion  $kBookMagic');
    out.writeln('she1       ${id.paymentCode}');
    out.writeln('dest       $dest');
    out.writeln('spendable  ${cliFigureText(spend)}');
    out.writeln('pending    ${cliFigureText(pend)}');
    out.writeln('height     $height');
  }
  return 0;
}

Future<int> _id(IOSink out, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  out.writeln(flags.json ? jsonEncode({'ok': true, 'she1': id.paymentCode}) : id.paymentCode);
  return 0;
}

Future<int> _dest(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = ShearLedger();
  _bindLedger(ledger, id, session);
  // R01a D2: mine to the dedicated one-time dest, never the home dest; its
  // certificate goes to ShearK-Miner (--mine-base) until the chain registers it.
  final dest = ledger.miningDest(id.address, paymentCode: id.paymentCode);
  final cert = ledger.miningCertificate(ledger.bookMagic, id.address, paymentCode: id.paymentCode);
  if (dest == null || cert == null) {
    err.writeln('mining_dest_unavailable');
    return 2;
  }
  final certHex = cert.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  // N5: the stats key only in the JSON form; the plain form is the dest alone.
  final viewKey = flags.json ? miningViewKeyHex(ledger, ledger.bookMagic, id.address, paymentCode: id.paymentCode) : '';
  if (flags.json && viewKey.isEmpty) {
    err.writeln('mining_dest_unavailable');
    return 2;
  }
  out.writeln(flags.json
      ? jsonEncode({
          'ok': true,
          'magic': ledger.bookMagic,
          'dest': dest,
          'login': '$dest.worker',
          'mineBase': certHex,
          'viewKey': viewKey,
        })
      : dest);
  return 0;
}

/// N5: the wallet's own miner stats session for the CLI (miner_stats.dart).
/// The command is the consent; the pool must be a pool host.
Future<MinerStatsSession?> _minerStatsSession(IOSink err, _Flags flags, Map<String, String> env) async {
  final pool = (flags['pool'] ?? env['SHEAR_POOL_HTTP'] ?? kPublicPoolHttp).trim();
  final uri = Uri.tryParse(pool);
  // W33 (PA P3-2): the tag, the delegation and the session go over cleartext
  // http only to this device.
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      (uri.scheme == 'http' && remoteWarningNeeded(pool)) ||
      hostClassOf(pool) != HostClass.poolHost) {
    err.writeln('pool_host_only');
    return null;
  }
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = ShearLedger(pool: ShearPoolClient(baseUrl: pool));
  _bindLedger(ledger, id, session);
  final tag = MinerStatsSession.tagOf(ledger, id);
  final made = tag == null
      ? null
      : MinerStatsSession.forLedger(ledger, id, MinerStatsConsent.userOpened(tag), poolBase: pool);
  if (made == null) {
    err.writeln('mining_dest_unavailable');
    return null;
  }
  err.writeln('note: $kMinerStatsPrivacyLine');
  return made;
}

Future<int> _minerStats(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final s = await _minerStatsSession(err, flags, env);
  if (s == null) return 2;
  final Map<String, dynamic> stats;
  try {
    stats = await s.read();
  } on MinerStatsFailure catch (e) {
    err.writeln(e.reason);
    return 1;
  } finally {
    s.close();
  }
  if (flags.json) {
    out.writeln(jsonEncode({'ok': true, 'tag': s.tag, 'stats': minerStatsShown(stats)}));
    return 0;
  }
  for (final (label, value) in minerStatsRows(stats)) {
    out.writeln('${label.padRight(18)} $value');
  }
  for (final (worker, client, rate, accepted) in minerStatsWorkers(stats)) {
    out.writeln('worker $worker  ${client.isEmpty ? '-' : client}  $rate  $accepted shares');
  }
  return 0;
}

Future<int> _revokeLinks(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final s = await _minerStatsSession(err, flags, env);
  if (s == null) return 2;
  final int n;
  try {
    n = await s.revokeLinks();
  } on MinerStatsFailure catch (e) {
    err.writeln(e.reason);
    return 1;
  } finally {
    s.close();
  }
  out.writeln(flags.json ? jsonEncode({'ok': true, 'tag': s.tag, 'revoked': n}) : 'revoked $n');
  return 0;
}

/// The ledger's book as the GUI saves it (main.dart `_rememberLedger`): the
/// notes with their spent and held marks, the rows that hold them, the
/// history and the scan cursor. The saved vault snapshot is left as it is.
void _rememberBook(ShearLedger ledger, ShearSession session) {
  session
    ..rememberedDests = ledger.exportedDests()
    ..rememberedStealth = ledger.exportStealthDests()
    ..rememberedDestCount = ledger.destCount
    ..rememberedDestIndex = ledger.destIndex
    ..rememberedSealedHeight = ledger.savedRestoreTip
    ..rememberedOpenedProofs = ledger.exportOpenedProofs()
    ..rememberedNotes = ledger.exportNotesForSession()
    ..rememberedLockDebitRows = ledger.exportLockDebitRows()
    ..rememberedMerges = ledger.exportMergesForSession()
    ..rememberedNotesCovered = ledger.notesCovered
    ..rememberedBodyProof = ledger.bodyProofRequired
    ..rememberedBodyScanTo = ledger.bodyScanTo
    ..rememberedBodyLeaves = ledger.exportProvenLeaves()
    ..rememberedChainGenesis = ledger.chainGenesis
    ..rememberedTxs = [for (final t in ledger.transactions) if (t.kind != 'sample') t.toJson()];
  // C-856: the restore start rides with the cursor (a re-read moves both).
  final answers = ledger.restoreAnswers;
  if (answers != null) {
    session
      ..rememberedRestore = true
      ..rememberedBirthHeight = answers.birthHeight
      ..rememberedHasMined = answers.hasMined;
    if (ledger.hasRestoreScanStart) session.rememberedRestoreScanStart = ledger.restoreScanStart;
  }
}

/// A re-read drops every chain figure, the saved vault snapshot with them.
void _rememberChainBook(ShearLedger ledger, ShearSession session) {
  _rememberBook(ledger, session);
  session.rememberedReserve = null;
}

/// The gate every command that plans a spend runs before its read: a saved
/// file the fixed code did not stamp (or a stamped one whose history names a
/// note it does not hold) is not a book to plan from. Its chain figures are
/// dropped, the emptied book is saved, and the command says so; the read
/// that follows starts at block 1.
Future<void> _rereadUnstampedBook(IOSink err, ShearLedger ledger, ShearSession session) async {
  ledger.noteFileHeldChainBook(session.heldChainBook);
  if (!ledger.savedBookNeedsReread) return;
  await ledger.dropChainFiguresForReread();
  _rememberChainBook(ledger, session);
  await session.persistDurable();
  err.writeln(kChainRereadLine);
}

Future<int> _reread(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  out.writeln(kChainRereadNote);
  out.writeln(kChainRereadLabel);
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = await _readFigureLedger(err, flags, env, id, session, forceReread: true);
  final spend = _cliSpendFigure(ledger, id);
  final pend = _cliPendFigure(ledger, id);
  if (flags.json) {
    out.writeln(jsonEncode({'ok': true, 'spendable': spend, 'pending': pend}));
  } else {
    out.writeln('spendable  ${cliFigureText(spend)}');
    out.writeln('pending    ${cliFigureText(pend)}');
  }
  return 0;
}

Future<int> _balance(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = await _readFigureLedger(err, flags, env, id, session);
  final spend = _cliSpendFigure(ledger, id);
  final pend = _cliPendFigure(ledger, id);
  if (flags.json) {
    out.writeln(jsonEncode({'ok': true, 'spendable': spend, 'pending': pend}));
  } else {
    out.writeln('spendable  ${cliFigureText(spend)}');
    out.writeln('pending    ${cliFigureText(pend)}');
  }
  return 0;
}

Future<int> _receive(IOSink out, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = ShearLedger();
  _bindLedger(ledger, id, session);
  final dest = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
  if (!session.rememberedDests.contains(dest)) {
    session.rememberedDests = [...session.rememberedDests, dest];
  }
  // Its ephemeral key: a restart rebuilds the dest as the wallet's own. On
  // disk before the dest is printed; a failed write prints nothing.
  session.rememberedStealth = {...session.rememberedStealth, ...ledger.exportStealthDests()};
  await session.persistDurable();
  out.writeln(flags.json ? jsonEncode({'ok': true, 'dest': dest}) : dest);
  return 0;
}

int? _watchOnlyRefusal(IOSink err, _Flags flags) {
  if (isViewOnlyStoreFile(_session(flags).store.path)) {
    err.writeln(kErrViewOnly);
    return 2;
  }
  return null;
}

Future<int> _send(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final refused = _watchOnlyRefusal(err, flags);
  if (refused != null) return refused;
  final to = flags['to'];
  final amtRaw = flags['amount'];
  if (to == null || to.isEmpty) throw const FormatException('send needs --to she1… or ssa1… or shear1…');
  if (isUnpayableSsa1(to)) {
    err.writeln(kErrShortSsa1);
    return 2;
  }
  final all = flags['all'] == '1';
  if (all && amtRaw != null) throw const FormatException('send takes --amount or --all, not both');
  var nanos = all ? BigInt.zero : _sheNanos(amtRaw, missing: 'send needs --amount');
  final session = _session(flags);
  final dry = flags['dry-run'] == '1';
  // Z5 (VS P3-1, FUX P3-A): a dry run binds the node and reads exactly like
  // the real command (a read is not a post), plans and signs locally, posts
  // nothing and saves nothing (the session writes nothing while dryRun).
  session.dryRun = dry;
  final id = await _needId(session, flags, env);
  final rpc = _rpc(flags, env);
  final blocked = _needPublicOk(err, flags, rpc);
  if (blocked != null) return blocked;
  _warnPublicIp(err, rpc);
  final pool = await _rpcClient(err, rpc, consent: _cliConsent(flags, rpc));
  if (pool == null) return 2;
  final ledger = ShearLedger(pool: pool);
  _bindLedger(ledger, id, session);
  wireCliStealthPersist(ledger, session);
  // The same gate as balance: an unstamped or partial book is not a sum.
  await _rereadUnstampedBook(err, ledger, session);
  // W5/W6: a real read in this process before planning (the GUI's gate).
  await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
  if (all) {
    nanos = await cliSendAllNanos(ledger, id, memo: flags['memo']);
    (flags.json ? err : out).writeln(sendAllLine(nanos));
  }
  final progress = cliSendProgress(err);
  final from = ledger.currentDest(id.address, paymentCode: id.paymentCode);
  final ShearTx tx;
  try {
    tx = await ledger.sendSpendableSum(
      from: from,
      to: to,
      nanos: nanos,
      memo: flags['memo'],
      // V3 (FUX r6 P2-A): a dry run is the real send up to its first proof
      // (the same plan, gate and levy), so its verdict is the real send's.
      planOnly: dry,
      publicConsent: _cliConsent(flags, rpc),
      restFrame: id.address,
      paymentCode: id.paymentCode,
      spendSeed: hexToBytes(id.seedHex),
      progress: progress,
    );
  } on StateError catch (e) {
    if (e.message == kErrSendUnavailable) {
      err.writeln(e.message);
      return 2;
    }
    rethrow;
  } on PartialSendError {
    // A later batch failed after the node took the earlier ones: what was
    // posted (its spent notes, its change, its send row) is saved on this
    // way out too, before the failure is reported.
    _rememberBook(ledger, session);
    await _saveAfterPost(err, session);
    rethrow;
  }
  // The node took the send: the spent notes, the change that waits and the
  // send row are on disk before the command returns, as the GUI saves them,
  // so the next command's Spendable is what a send can use. A dry run saved
  // nothing above and saves nothing here.
  var saved = true;
  if (!dry) {
    _rememberBook(ledger, session);
    saved = await _saveAfterPost(err, session);
  }
  final body = {
    'ok': true,
    // V3: a dry run names no transaction.
    if (!dry) 'id': tx.id,
    'kind': tx.kind,
    'from': tx.from,
    'to': tx.to,
    'dryRun': dry,
    'levy': 'weight (space, not a percent of what you send)',
    if (!saved) 'saved': false,
  };
  out.writeln(flags.json
      ? jsonEncode(body)
      : dry
          ? cliDryRunPlannedLine('send')
          : 'sent  id=${tx.id}  kind=${tx.kind}');
  return saved ? 0 : 1;
}

Future<int> _history(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  // X5 (FUX P3-2): history reads the node first, as status does (W22), and a
  // mined row has a count only from a verified tip that reached the saved
  // tip, as Shearview shows it (W54).
  final ledger = await _readFigureLedger(err, flags, env, id, session);
  final q = flags['query'];
  final rows = (q == null || q.isEmpty)
      ? ledger.shearviewTxs(id.address)
      : ledger.shearviewSearch(id.address, q);
  // W8 (owner ruling B): each row carries its live count, and is confirmed
  // only at nine. X5: the count is from the verified tip, and a mined row has
  // none (null, never 0) until that tip reached the saved tip.
  int? confs(ShearTx t) =>
      (t.height ?? 0) >= 1 && ledger.countBelowSavedTip ? null : ledger.historyConfirmations(t, tip: ledger.bookTip);
  bool confirmed(ShearTx t) => (confs(t) ?? 0) >= ShearLedger.spendableConfirmations;
  if (flags.json) {
    out.writeln(jsonEncode({
      'ok': true,
      'txs': [
        for (final t in rows)
          {
            'id': t.id,
            'type': t.kind,
            if (t.toSelf) 'toSelf': true,
            'height': t.height,
            'confirmations': confs(t),
            'confirmed': confirmed(t),
          },
      ],
    }));
    return 0;
  }
  if (rows.isEmpty) {
    out.writeln('(no Shearview rows yet)');
    return 0;
  }
  out.writeln('id\ttype\theight\tconfirmations\tconfirmed');
  for (final t in rows) {
    final n = confs(t);
    final count = n == null ? '-' : '${n > ShearLedger.spendableConfirmations ? ShearLedger.spendableConfirmations : n}/${ShearLedger.spendableConfirmations}';
    out.writeln('${t.id}\t${t.kind}\t${t.height ?? '-'}\t$count\t${confirmed(t)}');
  }
  return 0;
}

Future<int> _tx(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final idn = flags.rest.isNotEmpty ? flags.rest.first : flags['id'];
  if (idn == null || idn.isEmpty) throw const FormatException('tx needs an id');
  final session = _session(flags);
  final ident = await _needId(session, flags, env);
  final ledger = await _readFigureLedger(err, flags, env, ident, session);
  final rows = ledger.shearviewTxs(ident.address);
  final hit = rows.where((t) => t.id == idn).toList();
  if (hit.isEmpty) {
    err.writeln('unknown tx $idn');
    return 1;
  }
  final t = hit.first;
  final spend = _cliSpendFigure(ledger, ident);
  out.writeln(_transcript(ident, t, spend));
  return 0;
}

String _transcript(ShearIdentity identity, ShearTx tx, String spendableAfter) {
  final view = identity.viewKey;
  final height = tx.height ?? 1;
  final destAtHeight = destForLogin(identity.address, height: height, viewKey: view);
  final buf = StringBuffer();
  buf.writeln('======== SHEAR CTF  tx=${tx.id}  ========');
  buf.writeln('kind        ${tx.kind}');
  buf.writeln('height      $height');
  buf.writeln('from        ${tx.from}');
  buf.writeln('to          ${tx.to}');
  buf.writeln('she1        ${identity.paymentCode}');
  buf.writeln('destForLogin(h=$height)  ${destAtHeight ?? '(none)'}');
  buf.writeln('spendable   ${cliFigureText(spendableAfter)}');
  buf.writeln('========');
  return buf.toString();
}

Future<int> _viewKey(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final sub = flags.rest.isNotEmpty ? flags.rest.first : '';
  if (sub == 'export') return _viewKeyExport(out, err, flags, env);
  if (sub == 'import') return _viewKeyImport(out, err, flags);
  err.writeln('view-key subcommand: export | import');
  return 2;
}

Future<int> _viewKeyExport(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final log = ViewKeyLog();
  final ack = flags['acknowledge'] == '1';
  final token = exportViewKey(id, acknowledgeWarning: ack, log: log);
  if (!ack || token == null) {
    err.writeln(kViewKeyWarning);
    return 2;
  }
  err.writeln(kViewKeyWarning);
  if (log.text.contains(token) || log.text.contains(id.viewKey) || log.text.contains(id.seedHex)) {
    err.writeln('view_key_log_leak');
    return 1;
  }
  final dest = flags['out'];
  if (dest == null || dest.isEmpty) {
    err.writeln('view-key export needs --out');
    return 2;
  }
  final storePath = _session(flags).store.path;
  if (_sameFile(dest, storePath)) {
    err.writeln('view_key_store');
    return 2;
  }
  if (File(dest).existsSync()) {
    err.writeln('view_key_exists');
    return 2;
  }
  try {
    await writePrivateText(dest, token);
  } on FormatException catch (e) {
    err.writeln(e.message);
    return 2;
  }
  final body = {'ok': true, 'out': dest, 'logged': false, 'canSpend': false, 'spendsVisible': false};
  out.writeln(flags.json ? jsonEncode(body) : 'wrote view key to $dest\n${kViewOnlySpendsNotice}');
  return 0;
}

Future<int> _viewKeyImport(IOSink out, IOSink err, _Flags flags) async {
  final file = flags['file'];
  if (file == null || file.isEmpty) {
    err.writeln('view-key import needs --file');
    return 2;
  }
  final session = _session(flags);
  if (session.hasStoredWallet && !isViewOnlyStoreFile(session.store.path)) {
    err.writeln('wallet_already_stored');
    return 2;
  }
  final log = ViewKeyLog();
  final ViewOnlyWallet watch;
  try {
    watch = importViewKey(File(file).readAsStringSync(), log: log);
  } on FormatException {
    err.writeln('view_key');
    return 2;
  }
  if (log.text.contains(watch.viewKey) || log.text.contains(watch.token)) {
    err.writeln('view_key_log_leak');
    return 1;
  }
  await writeViewOnlyStore(session.store.path, watch.token);
  final body = {
    'ok': true,
    'store': session.store.path,
    'canSpend': false,
    'spendsVisible': false,
  };
  out.writeln(flags.json ? jsonEncode(body) : 'watch-only\n${kViewOnlySpendsNotice}\nstore ${session.store.path}');
  return 0;
}

Future<int> _audit(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final chainPath = flags['chain'];
  if (chainPath == null || chainPath.isEmpty) {
    err.writeln('audit needs --chain');
    return 2;
  }
  String? token = flags['view-file'] == null ? null : File(flags['view-file']!).readAsStringSync();
  token ??= readViewOnlyToken(_session(flags).store.path);
  if (token == null || token.isEmpty) {
    err.writeln('audit needs --store from view-key import, or --view-file');
    return 2;
  }
  final log = ViewKeyLog();
  final ViewOnlyWallet watch;
  try {
    watch = importViewKey(token, log: log);
  } on FormatException {
    err.writeln('view_key');
    return 2;
  }
  final ViewChain chain;
  try {
    chain = viewChainFromJson(jsonDecode(File(chainPath).readAsStringSync()));
  } on FormatException {
    err.writeln('chain');
    return 2;
  }
  final audit = watch.audit(chain, log: log);
  if (log.text.contains(watch.viewKey) || log.text.contains(watch.token)) {
    err.writeln('view_key_log_leak');
    return 1;
  }
  final body = {
    'ok': true,
    'receivedNanos': audit.receivedNanos.toString(),
    'received': audit.received.length,
    'hidden': audit.received.where((r) => r.hidden).length,
    'canSend': false,
    'spendsVisible': false,
    'spendTagsSeen': audit.spendTagsSeen,
    'notice': audit.spendsNotice,
  };
  out.writeln(flags.json
      ? jsonEncode(body)
      : 'received_nanos ${audit.receivedNanos}\nreceived ${audit.received.length}\n${audit.spendsNotice}');
  return 0;
}

Future<int> _backup(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final destPath = flags['out'] ?? 'shewall.bin';
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = ShearLedger();
  _bindLedger(ledger, id, session);
  final pw = _readPassword(flags, env);
  final dest = File(destPath);
  await exportEncryptedShewall(
    identity: id,
    ledger: ledger,
    password: pw,
    dest: dest,
    reserveSnapshot: session.rememberedReserve,
    vortices: session.deployedVortices,
    flux: session.fluxBackup(),
  );
  out.writeln(flags.json ? jsonEncode({'ok': true, 'file': dest.path}) : 'wrote ${dest.path}');
  return 0;
}

Future<int> _password(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  await session.loadOrCreate();
  // A stored wallet changes its password only once opened with the old one.
  if (session.identity == null && session.hasStoredWallet) {
    final oldPath = flags['old-password-file'];
    if (oldPath == null || oldPath.isEmpty) {
      err.writeln('password: a wallet is stored here; pass --old-password-file to open it first');
      return 2;
    }
    await session.unlock(File(oldPath).readAsStringSync().replaceAll(RegExp(r'[\r\n]+$'), ''));
  }
  final pw = _readPassword(flags, env);
  String? confirm;
  final cpath = flags['confirm-file'];
  if (cpath != null) {
    confirm = File(cpath).readAsStringSync().replaceAll(RegExp(r'[\r\n]+$'), '');
  }
  // X10 (FUX P3-4): the OS-bound biometric store still holds the old
  // password and the CLI cannot reach it, so a change here turns biometric
  // unlock off in the same sealed write, and says so (as the GUI does, W49).
  final bioOff = session.biometricsEnabled;
  if (bioOff) session.biometricsEnabled = false;
  await session.setPassword(pw, confirm: confirm);
  out.writeln(flags.json
      ? jsonEncode({'ok': true, if (bioOff) 'biometrics': 'off'})
      : bioOff
          ? 'password set\n$kCliBiometricsOff'
          : 'password set');
  return 0;
}

/// X10: what `shear password` prints when it turned biometric unlock off.
const String kCliBiometricsOff =
    'Biometric unlock is off: the device keeps the old password. Unlock once with the new password and turn it on again in Closure.';

Future<int> _reset(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final session = _session(flags);
  await session.loadOrCreate();
  String? pw;
  try {
    pw = _readPassword(flags, env);
  } catch (_) {}
  // The new identity is printed only once it is sealed on disk (WH-R11-2).
  if (pw == null || pw.isEmpty) {
    err.writeln('reset needs a password (--password-file): the new wallet must be saved before it is shown');
    return 2;
  }
  final id = await session.resetForNewBook(password: pw);
  out.writeln(flags.json
      ? jsonEncode({'ok': true, 'she1': id.paymentCode, 'magic': kBookMagic})
      : 'reset  she1=${id.paymentCode}  magic=$kBookMagic');
  return 0;
}

Future<int> _sync(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final rpc = _rpc(flags, env);
  final blocked = _needPublicOk(err, flags, rpc);
  if (blocked != null) return blocked;
  _warnPublicIp(err, rpc);
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final client = await _rpcClient(err, rpc, consent: _cliConsent(flags, rpc));
  if (client == null) return 2;
  final ledger = ShearLedger(pool: client)..followWorker = true;
  _bindLedger(ledger, id, session);
  // A sync is live only when the node answered a read. The configured url
  // alone is not an answer, and the history read keeps the local book when
  // the node is silent, so the tip is read first and its failure is the
  // sync's. The reason names neither the url nor the address.
  // PE-82: the live tip is printed only from this run's own read.
  int? liveTip;
  try {
    final stats = await client.stats().timeout(const Duration(seconds: 5));
    if (isUsableTipStats(stats)) {
      final raw = stats['height'];
      liveTip = raw is num ? raw.toInt() : int.tryParse('$raw');
    }
    await ledger.syncHistory(id.address);
    // W22: the notes read, then the figures it gives ("syncing" until it
    // reached the verified tip).
    await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
  } catch (e) {
    client.close();
    err.writeln('sync failed: ${shownFailure(e is TimeoutException ? kFailNodeSilent : e)}');
    return 1;
  }
  final spend = _cliSpendFigure(ledger, id);
  final pend = _cliPendFigure(ledger, id);
  final live = client.nodeLive;
  client.close();
  // PE-82: the sealed height is the verified tip the book holds, never the
  // saved tipHeight (sealed + 1).
  final Object sealed = ledger.bookTip > 0 ? ledger.bookTip : kCliSyncing;
  final Object tip = liveTip ?? kCliTipNotRead;
  out.writeln(flags.json
      ? jsonEncode({
          'ok': true,
          'rpc': rpc,
          'sealed': sealed,
          'tip': tip,
          'live': live,
          'spendable': spend,
          'pending': pend,
        })
      : 'sync  rpc=$rpc  sealed=$sealed  tip=$tip  live=$live\n'
          'spendable  ${cliFigureText(spend)}\n'
          'pending    ${cliFigureText(pend)}');
  return 0;
}

Future<int> _reserve(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  // R1 (owner GO 22 Nov "Hide roll now"): no v12 node takes a roll this
  // wallet builds. `reserve roll` in any form (--dry-run, --json) refuses
  // first, before the session, the password or the node is read: it posts
  // nothing and saves nothing.
  if (flags.rest.isNotEmpty && flags.rest.first == 'roll') {
    err.writeln(kReserveRollNotAvailable);
    return 2;
  }
  final refused = _watchOnlyRefusal(err, flags);
  if (refused != null) return refused;
  final sub = flags.rest.isNotEmpty ? flags.rest.first : 'status';
  if (!kCliReserveSubs.contains(sub)) {
    err.writeln('reserve subcommand: ${kCliReserveSubs.join(' | ')}');
    return 2;
  }
  final BigInt? lockNanos = sub == 'lock'
      ? _sheNanos(flags['amount'], missing: 'reserve lock needs --amount')
      : null;
  // A lock is one π leaf; nothing is posted for any other amount.
  if (lockNanos != null && !isOnePiLeafNanos(lockNanos)) {
    err.writeln(kErrLockAmount);
    return 2;
  }
  final session = _session(flags);
  final dry = flags['dry-run'] == '1';
  // Z5 (VS P3-1, FUX P3-A): a dry run saves nothing (the session writes
  // nothing while dryRun), and it reads like the real command below.
  session.dryRun = dry;
  final id = await _needId(session, flags, env);
  // W23 (VS P2-1): every subcommand that posts binds the node and the
  // session as `shear send` does and reads the chain before it plans. A
  // --dry-run binds and reads the same way (Z5); it only posts nothing.
  ShearPoolClient? node;
  if (kCliReservePostSubs.contains(sub)) {
    final rpc = _rpc(flags, env);
    final blocked = _needPublicOk(err, flags, rpc);
    if (blocked != null) return blocked;
    _warnPublicIp(err, rpc);
    node = await _rpcClient(err, rpc, consent: _cliConsent(flags, rpc));
    if (node == null) return 2;
  }
  final ledger = ShearLedger(pool: node);
  _bindLedger(ledger, id, session);
  if (node != null) {
    wireCliStealthPersist(ledger, session);
    // The gate send runs: an unstamped file is read again before a plan.
    await _rereadUnstampedBook(err, ledger, session);
    await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
  }
  final reserve = ShearReserve();
  if (session.rememberedReserve != null) {
    reserve.installRemembered(ledger, session.rememberedReserve!);
  }
  final dest = ledger.currentDest(id.address, paymentCode: id.paymentCode);
  if (node != null) {
    // W23 (VS P2-1): the chain epoch a lock signs comes from the node's
    // public vault view, read here as the GUI reads it. The view names no
    // portal principal, so only the vault clock and figures are taken.
    final read = await readVaultPortal(node, dest);
    final view = read.portal;
    if (view != null) reserve.applyRemotePortal(dest, view, book: ledger.bookMagic);
  }
  final now = DateTime.now().millisecondsSinceEpoch;
  switch (sub) {
    case 'status':
      out.writeln(flags.json ? reserve.publicJson(now) : reserve.publicJson(now));
      return 0;
    case 'lock':
      final sheNanos = lockNanos!;
      final rpc = _rpc(flags, env);
      final blocked = _needPublicOk(err, flags, rpc);
      if (blocked != null) return blocked;
      final from = dest;
      // The chain epoch consensus checks the lock against (WH r9 P2-1).
      final lockClock = reserve.lockClockAt(now);
      final tx = await ledger.sendSpendableSum(
        from: from,
        to: dest,
        nanos: sheNanos,
        kind: 'lock',
        programId: 'shear-reserve-v1',
        // V3: a lock dry run is the real lock up to its first proof.
        planOnly: dry,
        publicConsent: _cliConsent(flags, rpc),
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: hexToBytes(id.seedHex),
        currentEpoch: lockClock?.epoch,
        epochStartMs: lockClock?.startMs,
        lockEpoch: lockClock?.epoch,
        unlockAtMs: lockClock?.unlockAtMs,
      );
      if (dry) {
        out.writeln(flags.json
            ? jsonEncode({'ok': true, 'dryRun': true, 'kind': 'lock'})
            : cliDryRunPlannedLine('lock'));
        return 0;
      }
      reserve.deposit(dest: dest, nanos: sheNanos.toInt(), nowMs: now);
      // The node took the lock: the book is saved as after a posted send.
      _rememberBook(ledger, session);
      session.rememberedReserve = cliPortalSnapshot(reserve, dest, now, claim: cliClaimDue(ledger, id, dest));
      final saved = await _saveAfterPost(err, session);
      out.writeln(flags.json
          ? jsonEncode({'ok': true, 'id': tx.id, 'kind': 'lock', if (!saved) 'saved': false})
          : 'lock  id=${tx.id}');
      return saved ? 0 : 1;
    case 'vote':
      final choiceRaw = flags['choice'];
      if (choiceRaw == null) throw const FormatException('reserve vote needs --choice increase|decrease|hold');
      final choice = _voteChoice(choiceRaw);
      final rpc = _rpc(flags, env);
      final blocked = _needPublicOk(err, flags, rpc);
      if (blocked != null) return blocked;
      final bookRev = ledger.sessionNoteRev;
      final voted = await castPlannedLeafVotes(
        ledger: ledger,
        reserve: reserve,
        planDir: votePlanFolder(votePlanAppRoot(session.store.parent.path)),
        dest: dest,
        choice: choice,
        restFrame: id.address,
        paymentCode: id.paymentCode,
        spendSeed: hexToBytes(id.seedHex),
        local: ledger.pool == null,
        dryRun: dry,
        publicIpConsent: _cliPostConsent(flags, rpc),
      );
      final dryTx = voted.dryRunTx;
      if (dry && dryTx != null) {
        out.writeln(flags.json
            ? jsonEncode({'ok': true, 'dryRun': true, 'txid': dryTx, 'kind': 'vote', 'vote': choice})
            : cliDryRunLine('vote', dryTx));
        return 0;
      }
      if (!voted.enacted) {
        // A later leaf failed after the node took an earlier one: the fee
        // notes of the posted leaves are spent in the saved book. A vote
        // that posted nothing changed no saved row and saves nothing.
        if (ledger.sessionNoteRev != bookRev) {
          _rememberBook(ledger, session);
          await _saveAfterPost(err, session);
        }
        err.writeln(voted.remark);
        return 1;
      }
      // The node took the vote: its fee note is spent in the saved book.
      _rememberBook(ledger, session);
      session.rememberedReserve = cliPortalSnapshot(reserve, dest, now, claim: cliClaimDue(ledger, id, dest));
      final saved = await _saveAfterPost(err, session);
      out.writeln(flags.json ? jsonEncode({'ok': true, 'vote': choice, if (!saved) 'saved': false}) : 'vote  $choice');
      return saved ? 0 : 1;
    case 'claim':
      return _claimRewardOnly(out, err, session, id, ledger, reserve, dest, now, flags, env);
    case 'withdraw':
      return _claimRewards(out, err, session, id, ledger, reserve, dest, now, flags, env);
    case 'rewards':
      return _printRewards(out, reserve, dest, now, flags, claim: cliClaimDue(ledger, id, dest), ledger: ledger);
  }
  return 2;
}

/// The reserve state the CLI saves in the session; it is reloaded through
/// applyLocalSnapshot, which takes an index with a clock as a read. So the
/// epoch index is saved only when the epoch is known: a clock alone stays a
/// clock alone, never a known epoch 0 (WH round 8 P1). Public for the tests.
/// W4 (owner card 23 Nov): the stake claim the chain plan has due, the plan
/// `reserve claim` and the GUI post from ([vaultClaimPlan]): its period, or
/// null when none is due. Never an amount (the chain sets it when it pays).
/// Y8: [known] is false while the chain is unread (the body scan is behind
/// the period start); then the JSON leaves claimDue out and the text says
/// so, never none due.
typedef CliClaimDue = ({int? period, bool known});

CliClaimDue cliClaimDue(ShearLedger ledger, ShearIdentity id, String dest) {
  // A page height from a block the checked chain replaced is not a height.
  ledger.settlePageHeights();
  final read = vaultClaimRead(ledger, seed: hexToBytes(id.seedHex), dest: dest);
  return (period: read.plan?.period, known: read.known);
}

Map<String, dynamic> cliPortalSnapshot(ShearReserve reserve, String dest, int now, {int? claimDue, CliClaimDue? claim}) {
  final due = claim == null ? claimDue : claim.period;
  final known = claim?.known ?? true;
  final r = reserve.rewards(dest, now);
  final p = reserve.portal(dest);
  return {
    'dest': dest,
    'staked': r.staked,
    'idle': r.idle,
    'accrued': r.accrued,
    if (known) 'claimDue': due,
    'joined': p.joined,
    'vote': p.vote,
    'voteEpoch': p.voteEpoch,
    'voteFees': p.voteFees,
      'voteSeqByLock': p.voteSeqExport(),
    'epochBps': reserve.epochBps,
    'oracleBps': reserve.oracleBps,
    // r46b VS46b-2: the clock is saved only with its index, as a node read
    // names them. A clock saved alone came back as a state no read gives
    // (an index read as 0), and a withdraw was timed from it.
    if (reserve.epochKnown && !reserve.clockMovedLocally) ...{
      'epochStartMs': reserve.epochStartMs,
      'currentEpoch': reserve.currentEpoch,
    },
    'bonusEnacted': reserve.bonusEnacted,
    'liveHashBonusNanos': reserve.liveHashBonusNanos,
    'totalLockedNanos': reserve.totalLockedNanos,
  };
}

/// Reward figures for `shear rewards`. An unknown epoch is null, not 0.
/// `projected` is what the chain pays [ledger]'s leaves for the epoch
/// ([lockedReturnForEpochNanos]); null with no ledger or an unread input.
Map<String, dynamic> reserveRewardsBody(ShearReserve reserve, String dest, int now, {int? claimDue, CliClaimDue? claim, ShearLedger? ledger}) =>
    _rewardsBody(reserve, dest, now, claim: claim ?? (period: claimDue, known: true), ledger: ledger);

Map<String, dynamic> _rewardsBody(ShearReserve reserve, String dest, int now, {required CliClaimDue claim, ShearLedger? ledger}) {
  final known = reserve.epochKnown;
  final r = reserve.rewards(dest, now, ledger: ledger);
  final projected = r.projected;
  final p = reserve.portal(dest);
  return {
    'ok': true,
    'dest': dest,
    'staked': formatSheFromNanos(r.staked),
    'idle': formatSheFromNanos(r.idle),
    'accrued': known && r.accrued != null ? formatSheFromNanos(r.accrued!) : null,
    'projected': known && projected != null ? formatSheFromNanos(projected) : null,
    if (claim.known) 'claimDue': claim.period,
    'bps': r.oracleBps,
    'elapsedMs': known ? r.elapsedMs : null,
    'canVote': p.canVote,
  };
}

int _printRewards(IOSink out, ShearReserve reserve, String dest, int now, _Flags flags, {required CliClaimDue claim, ShearLedger? ledger}) {
  final body = _rewardsBody(reserve, dest, now, claim: claim, ledger: ledger);
  final claimDue = claim.period;
  final dueLine = 'claimDue   ${!claim.known ? kReserveWaitingForSync : claimDue == null ? 'none' : 'period $claimDue'}';
  if (flags.json) {
    out.writeln(jsonEncode(body));
  } else if (!reserve.epochKnown) {
    out.writeln('staked     ${body['staked']} SHE');
    out.writeln('idle       ${body['idle']} SHE');
    out.writeln('accrued    $kReserveWaitingForSync');
    out.writeln('projected  $kReserveWaitingForSync');
    out.writeln(dueLine);
  } else {
    out.writeln('staked     ${body['staked']} SHE');
    out.writeln('idle       ${body['idle']} SHE');
    out.writeln(body['accrued'] == null
        ? 'accrued    ${reserveMissingFigure(epochKnown: true)}'
        : 'accrued    ${body['accrued']} SHE  (in-epoch)');
    out.writeln(body['projected'] == null
        ? 'projected  ${reserveMissingFigure(epochKnown: true)}'
        : 'projected  ${body['projected']} SHE  (${reserveEpochLengthCopy()})');
    out.writeln(dueLine);
    out.writeln('bps        ${body['bps']}');
  }
  return 0;
}

Future<int> _claimRewards(
  IOSink out,
  IOSink err,
  ShearSession session,
  ShearIdentity id,
  ShearLedger ledger,
  ShearReserve reserve,
  String dest,
  int now,
  _Flags flags,
  Map<String, String> env,
) async {
  final payout = flags['payout'] ?? dest;
  final rpc = _rpc(flags, env);
  final blocked = _needPublicOk(err, flags, rpc);
  if (blocked != null) return blocked;
  final postedAll = await postMaturedWithdraws(
    ledger,
    reserve: reserve,
    dest: dest,
    payout: payout,
    nowMs: now,
    spendSeed: hexToBytes(id.seedHex),
    local: ledger.pool == null,
    dryRun: flags['dry-run'] == '1',
    publicIpConsent: _cliPostConsent(flags, rpc),
  );
  if (postedAll.isEmpty) {
    err.writeln(reservePostWaitCopy(remark: ledger.reserveRemark, waitMs: ledger.reserveWaitMs));
    return 1;
  }
  final posted = postedAll.last;
  // Z5: a dry run signed the withdraw and posted nothing; it says so.
  if (flags['dry-run'] == '1') {
    out.writeln(flags.json
        ? jsonEncode({'ok': true, 'dryRun': true, 'txid': posted.tx.id, 'kind': 'withdraw'})
        : cliDryRunLine('withdraw', posted.tx.id));
    return 0;
  }
  final got = posted.settled;
  // The node took the withdraw: the book is saved as after a posted send.
  _rememberBook(ledger, session);
  session.rememberedReserve = cliPortalSnapshot(reserve, dest, now, claim: cliClaimDue(ledger, id, dest));
  final saved = await _saveAfterPost(err, session);
  // S17-2: the payout in its units, cut from them.
  final payoutNanos = got['payout'] ?? 0;
  final shown = Map<String, Object?>.from(got);
  final reward = shown.remove('interest');
  // U2: a reward figure the local book does not have is left out, never
  // printed as null.
  if (reward != null) shown['lockedReturn'] = reward;
  out.writeln(flags.json
      ? jsonEncode({
          'ok': true,
          'payoutDest': payout,
          'txid': posted.tx.id,
          'kind': posted.tx.kind,
          ...shown,
          'payoutShe': formatSheFromNanos(payoutNanos),
          if (!saved) 'saved': false,
        })
      : 'claimed  principal=${shown['principal']}${reward != null ? '  lockedReturn=$reward' : ''}  onto $payout');
  return saved ? 0 : 1;
}

Future<int> _claimRewardOnly(
  IOSink out,
  IOSink err,
  ShearSession session,
  ShearIdentity id,
  ShearLedger ledger,
  ShearReserve reserve,
  String dest,
  int now,
  _Flags flags,
  Map<String, String> env,
) async {
  final payout = flags['payout'] ?? dest;
  final rpc = _rpc(flags, env);
  final blocked = _needPublicOk(err, flags, rpc);
  if (blocked != null) return blocked;
  final seed = hexToBytes(id.seedHex);
  final stand = debugCliVaultClaim;
  // Z5: the node is bound for a dry run too; a dry claim proves and posts
  // nothing: its claim post is local.
  final claimLocal = flags['dry-run'] == '1' || ledger.pool == null;
  final posted = stand != null ? await stand(local: claimLocal) : await postReserveVaultClaim(
    ledger,
    reserve: reserve,
    dest: dest,
    payout: payout,
    nowMs: now,
    spendSeed: seed,
    local: claimLocal,
    publicIpConsent: _cliPostConsent(flags, rpc),
  );
  if (posted == null) {
    err.writeln(reservePostWaitCopy(remark: ledger.reserveRemark, waitMs: ledger.reserveWaitMs, action: 'Claim'));
    return 1;
  }
  // X6 (VS P3-3): a dry run signs locally and posts nothing, so it records
  // nothing either: no snapshot is saved, and it says it was a dry run.
  // r46b FUX N-4: 'kind' is the chain's tx kind (the node keys on it), so it
  // stays; 'label' carries the words the text line says.
  if (flags['dry-run'] == '1') {
    out.writeln(flags.json
        ? jsonEncode({'ok': true, 'dryRun': true, 'txid': posted.tx.id, 'kind': 'reward-claim', 'label': kCliStakeClaimLabel})
        : cliDryRunLine(kCliStakeClaimLabel, posted.tx.id));
    return 0;
  }
  // The node took the claim: the book is saved as after a posted send.
  _rememberBook(ledger, session);
  session.rememberedReserve = cliPortalSnapshot(reserve, dest, now, claim: cliClaimDue(ledger, id, dest));
  final saved = await _saveAfterPost(err, session);
  out.writeln(flags.json
      ? jsonEncode({
          'ok': true,
          'txid': posted.tx.id,
          'kind': 'reward-claim',
          'label': kCliStakeClaimLabel,
          if (!saved) 'saved': false,
        })
      : 'claimed  locked return  tx ${posted.tx.id}');
  return saved ? 0 : 1;
}

/// r46b FUX N-4: the words the CLI uses for a stake claim, in its text and
/// in its --json 'label' (the 'kind' field stays the chain tx kind).
const kCliStakeClaimLabel = 'stake claim';

/// X6: what a reserve dry run prints in place of "claimed".
String cliDryRunLine(String kind, String txid) =>
    'dry run  $kind  tx $txid  (signed locally; not posted, nothing saved)';

/// Z5: what a send or lock dry run prints. It plans on the book after the
/// read (the local path signs no proof), so it names no transaction.
String cliDryRunPlannedLine(String kind) =>
    'dry run  $kind  (planned locally; not signed, not posted, nothing saved)';

/// `shear send --all`: the send screen's send-all figure
/// ([ShearLedger.sendAllQuote]) on the book the CLI just read.
Future<BigInt> cliSendAllNanos(ShearLedger ledger, ShearIdentity id, {String? memo}) async {
  final quote = await ledger.sendAllQuote(
    id.address,
    paymentCode: id.paymentCode,
    memo: memo != null && memo.isNotEmpty,
  );
  if (quote == null) throw ledger.fundsRefusal();
  return quote.payNanos;
}

bool _sameFile(String a, String b) {
  try {
    return File(a).absolute.path == File(b).absolute.path;
  } catch (_) {
    return false;
  }
}

Future<int> _rewards(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  if (flags['claim'] == '1' || flags.rest.contains('claim')) {
    // W23: a claim posts, so it binds the node and reads first, as
    // `shear reserve withdraw` does.
    flags.rest.removeWhere((r) => r == 'claim');
    flags.rest.insert(0, 'withdraw');
    return _reserve(out, err, flags, env);
  }
  final session = _session(flags);
  final id = await _needId(session, flags, env);
  final ledger = ShearLedger();
  _bindLedger(ledger, id, session);
  final reserve = ShearReserve();
  if (session.rememberedReserve != null) {
    reserve.installRemembered(ledger, session.rememberedReserve!);
  }
  final dest = ledger.currentDest(id.address, paymentCode: id.paymentCode);
  final now = DateTime.now().millisecondsSinceEpoch;
  return _printRewards(out, reserve, dest, now, flags, claim: cliClaimDue(ledger, id, dest), ledger: ledger);
}

Future<int> _vote(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  flags.rest.insert(0, 'vote');
  return _reserve(out, err, flags, env);
}

Future<int> _sign(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final sub = flags.rest.isNotEmpty ? flags.rest.first : 'flow';
  if (sub != 'pull' && !kCliSignSubs.contains(sub)) {
    err.writeln('sign subcommand: ${kCliSignSubs.join(' | ')}');
    return 2;
  }
  switch (sub) {
    case 'flow':
      return _send(out, err, flags, env);
    case 'pull':
      return _signPull(out, err, flags, env);
    case 'vote':
      flags.rest.insert(0, 'vote');
      return _reserve(out, err, flags, env);
    case 'lock':
      flags.rest.insert(0, 'lock');
      return _reserve(out, err, flags, env);
  }
  return 2;
}

/// W14: there is no pool balance to pull. Consensus refuses a non-coinbase
/// pool-withdraw; mining credit reaches this wallet by a claim (whitepaper
/// v3.0 section 5). Nothing is signed or posted.
const String kErrPoolPullGone =
    'There is no pool pull: mining credit reaches this wallet by a claim, not a pool withdraw.';

Future<int> _signPull(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final refused = _watchOnlyRefusal(err, flags);
  if (refused != null) return refused;
  err.writeln(kErrPoolPullGone);
  return 2;
}

Future<int> _vortex(IOSink out, IOSink err, _Flags flags, Map<String, String> env) async {
  final sub = flags.rest.isNotEmpty ? flags.rest.first : 'list';
  if (!kCliVortexSubs.contains(sub)) {
    err.writeln('vortex subcommand: ${kCliVortexSubs.join(' | ')}');
    return 2;
  }
  final session = _session(flags);
  await _needId(session, flags, env);
  var list = session.deployedVortices.isEmpty ? <Vortice>[reserveVortice] : session.deployedVortices;
  switch (sub) {
    case 'list':
      if (flags.json) {
        out.writeln(jsonEncode({'ok': true, 'vortices': list.map((v) => v.toJson()).toList()}));
      } else {
        for (final v in list) {
          out.writeln('${v.id}\t${v.origin ?? ''}');
        }
      }
      return 0;
    case 'show':
      final idn = flags['id'];
      if (idn == null) throw const FormatException('vortex show needs --id');
      final hit = list.where((v) => v.id == idn).toList();
      if (hit.isEmpty) {
        err.writeln('no vortice $idn');
        return 1;
      }
      out.writeln(flags.json ? jsonEncode(hit.first.toJson()) : '${hit.first.id}\t${hit.first.name}\t${hit.first.origin ?? ''}');
      return 0;
    case 'create':
      final pid = flags['id'];
      final origin = flags['origin'];
      final srcPath = flags['source-file'];
      if (pid == null || origin == null || srcPath == null) {
        throw const FormatException('vortex create needs --id --origin --source-file');
      }
      final source = File(srcPath).readAsStringSync();
      final key = mintVorticeDeployKey(programId: pid, origin: origin, source: source, name: flags['name']);
      if (key == null) {
        err.writeln('vort1 create failed (bad id/origin, or reserved program)');
        return 1;
      }
      out.writeln(flags.json ? jsonEncode({'ok': true, 'vort1': key, 'id': pid}) : key);
      return 0;
    case 'register':
      final key = flags['vort1'] ?? flags['key'];
      if (key == null || key.isEmpty) throw const FormatException('vortex register needs --vort1');
      final origin = parseVorticeKey(key)?.origin ?? '';
      if (origin.isNotEmpty && remoteWarningNeeded(origin)) {
        if (flags['public-ok'] != '1') {
          err.writeln('refusing public node without --public-ok. $kRemoteNodeWarning');
          return 2;
        }
        _warnPublicIp(err, origin);
      }
      final srcPath = flags['source-file'];
      final pasted = srcPath != null ? File(srcPath).readAsStringSync() : null;
      final Vortice? v;
      try {
        // W32 (PA P2-B): the session's remembered dests are the wallet's too,
        // as in the GUI's bound ledger.
        final guard = ShearLedger();
        _bindLedger(guard, session.identity!, session);
        v = await downloadVorticeFromOrigin(
          key,
          source: pasted,
          publicConsent: flags['public-ok'] == '1',
          remoteWarningSeen: flags['public-ok'] == '1',
          identifiers: guard.guardIdentifiers(),
          published: guard.guardPublished(),
        );
      } on RequestRefused catch (e) {
        // W32: a refusal on this device names its reason (identifier, route).
        err.writeln(e.reason);
        return 2;
      } on StateError catch (e) {
        err.writeln(e.message);
        return 2;
      }
      if (v == null) {
        err.writeln('vort1 fetch failed');
        return 1;
      }
      list = deployVortice(list, v);
      session.deployedVortices = list;
      await session.persist();
      out.writeln(flags.json ? jsonEncode({'ok': true, 'id': v.id}) : 'registered  ${v.id}');
      return 0;
    case 'call':
      final pid = flags['id'];
      if (pid == null) throw const FormatException('vortex call needs --id');
      if (!list.any((v) => v.id == pid) && pid != reserveProgram) {
        err.writeln('vortice $pid is not in this wallet — register it first');
        return 1;
      }
      flags.map['kind'] = flags['kind'] ?? 'send';
      if (pid == reserveProgram || flags['kind'] == 'lock' || flags['kind'] == 'vote') {
        flags.rest.insert(0, flags['kind'] == 'vote' ? 'vote' : (flags['kind'] == 'lock' ? 'lock' : 'status'));
        return _reserve(out, err, flags, env);
      }
      return _send(out, err, flags, env);
    case 'remove':
      final idn = flags['id'];
      if (idn == null) throw const FormatException('vortex remove needs --id');
      list = removeVortice(list, idn);
      session.deployedVortices = list;
      await session.persist();
      out.writeln(flags.json ? jsonEncode({'ok': true}) : 'removed  $idn');
      return 0;
  }
  return 2;
}
