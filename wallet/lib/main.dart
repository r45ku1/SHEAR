import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'follow_keeper.dart';
import 'she_figure.dart';
import 'shear_identity.dart';
import 'shear_ledger.dart';
import 'shear_licenses.dart';
import 'shear_light_sync.dart';
import 'shear_lock.dart';
import 'shear_macos_install.dart';
import 'shear_theme_prefs.dart';
import 'shear_password_key.dart' show passwordKeyDiffers;
import 'shear_session.dart';
import 'shear_send_sign.dart';
import 'shear_shewall.dart';
import 'shear_theme.dart';
import 'qr/qr_keys.dart';
import 'qr/qr_add_node.dart';
import 'qr/qr_closest.dart';
import 'qr/qr_networks.dart';
import 'qr/qr_open_wallet.dart';
import 'qr/qr_wallet_client.dart';
import 'qr/qr_wallet_sync.dart';
import 'qr_shell.dart';
import 'shear_v3_ffi.dart';
import 'shear_coin_loader.dart';
import 'qr/qr_private_codes.dart';
import 'qr/qr_prover.dart';
import 'qr/qr_auto_claim.dart';
import 'qr/qr_claim_panel.dart';
import 'qr/qr_claim_rule.dart';
import 'qr/qr_coin_goal_line.dart' show QrUnfinishedLine;
import 'qr/qr_miner_stats.dart';
import 'qr/qr_share_pickup_box.dart';
import 'qr/qr_share_pickup_flux.dart';
import 'qr/qr_worker_tag.dart';
import 'qr/qr_vortex_panel.dart';
import 'qr/qr_reserve_stats_card.dart';
import 'qr/qr_reserve_tally_graph.dart';
import 'qr/qr_launchpad.dart';
import 'qr/qr_launchpad_code.dart';
import 'qr/qr_launchpad_panel.dart';
import 'qr/qr_block.dart' show qrSameBytes;
import 'qr/qr_privacy_vpn.dart' show QrPrivacyVpnLink, kQrPrivacyVpnProgram;
import 'qr/qr_privacy_vpn_billing.dart';
import 'qr/qr_privacy_vpn_pay.dart';
import 'qr/qr_privacy_vpn_panel.dart';
import 'qr/qr_vortices.dart';
import 'qr/qr_send_panel.dart';
import 'qr/qr_state_text.dart';
import 'qr/qr_pay_code.dart';
import 'qr/qr_claim_tag_copy.dart';
import 'qr/qr_pay_code_copy.dart';
import 'qr/qr_claim_tag_text.dart';
import 'qr/qr_waiting_table.dart';
import 'qr/qr_wallet_controller.dart';
import 'qr/qr_pending_change.dart';
import 'qr/qr_suite.dart';
import 'qr/qr_hash_off_ui.dart';
import 'qr/qr_open_off_ui.dart';
import 'qr/qr_history.dart';
import 'qr/qr_continuity_rows.dart';
import 'qr/qr_incoming_waiting.dart';
import 'qr_private_codes_section.dart';
import 'shear_ctf.dart';
import 'shear_ctf_cli.dart';
import 'shear_vortex.dart';
import 'shear_reserve.dart';
import 'reserve_epoch_end.dart';
import 'reserve_relock.dart';
import 'rest_frame_address.dart';
import 'shear_vote_plan.dart';
import 'shear_vault_reward.dart' hide kPiSheNanos;
import 'shear_reserve_towers.dart';
import 'shear_confirm_pie.dart';
import 'shear_biometrics.dart';
import 'shear_export.dart';
import 'shear_view_key.dart';
import 'shear_view_key_ui.dart';
import 'shear_qr.dart';
import 'receive_qr_animated.dart';
import 'receive_qr_scan.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'shear_social.dart';
import 'shear_levy.dart';
import 'shear_eip712.dart';
import 'shear_tip_tick.dart';
import 'shear_read_sync.dart';
import 'shear_public_confirm.dart';
import 'shear_request_guard.dart';
import 'shear_checkpoint.dart';
import 'shear_closure.dart';
import 'rx_privacy_browser.dart';
import 'rp_mail.dart';
import 'mine_view_key.dart';
import 'miner_stats.dart' show minerStatsPostFor;
import 'miner_stats_tab.dart';
import 'pool_setting.dart';
import 'shear_password_field.dart';

/// The version this wallet shows everywhere, its packs and their file names carry: the full one, so a user can
/// tell it from an earlier wallet of the same line.
const kWalletVersion = '11.3.3';

/// The build number of wallet/pubspec.yaml (test/wallet_release_line_test.dart holds the two together).
const kWalletBuild = 103;

/// The release this wallet came in: the Arch package takes its zip from this release's tag
/// (wallet/pack/archlinux/PKGBUILD, held by tests).
const kWalletRelease = '11.3.3';

/// What Closure shows: the name of that release, and the build.
const kWalletReleaseLine = 'Shear $kWalletRelease (build $kWalletBuild)';

/// The name of this wallet release. Its version is [kWalletVersion].
const kWalletReleaseName = "Shear";

/// In place of the Spendable figure until a read from the selected source succeeds.
const kSpendableSyncing = 'Syncing…';

/// Connect bare without consent, or an own node that did not resolve.
const kSpendableNotSyncing = 'not syncing: choose a node';

/// The Flow progress line for [p], shown in the existing progress Text.
/// An inter-batch gap names what was sent and the time left, counting down
/// (W13; [sendPhaseLabel], shared with the CLI).
String flowPhaseLabel(SendProgress p, {int? nowMs}) => sendPhaseLabel(p, nowMs: nowMs);

/// W13 (FUX P3-2): Cancel in a merge gap after merged rounds names the merge
/// and the rounds; the merged notes are Pending until mined.
String consolidateFailText(Object e, SendProgress? p) {
  final text = flowSendAdvisoryOf(e);
  // W44 (FUX P3-1): the merged rounds the consolidate counted, in any phase.
  if (text == kErrSendCancelled && p != null && p.mergedRounds > 0) {
    final rounds = p.mergedRounds == 1 ? '1 merged round' : '${p.mergedRounds} merged rounds';
    return 'Consolidate cancelled after $rounds. The merged notes are Pending until mined.';
  }
  return text;
}

/// What "Consolidate now" shows after [rounds] merges. [busy] is true when
/// another merge or a background ladder cut held the gate as the button was
/// pressed (round 46 FUX N-3: the text names both, the user started neither).
({String text, bool ok}) consolidateOutcome({required int rounds, required bool busy, bool held = false}) {
  if (rounds > 0) return (text: 'Consolidated', ok: true);
  if (busy) {
    return (text: 'The wallet is already merging or splitting coins. Try again when it ends.', ok: false);
  }
  // U7: the run left out a note another spend holds; that is why it merged nothing.
  if (held) return (text: kConsolidateHeldCopy, ok: false);
  return (text: 'Nothing to merge.', ok: false);
}

/// U7: a consolidate that merged nothing because a note it picked is held by
/// another spend (a send, a vote, a withdraw or a lock in flight).
/// What the page of the nodes says when the wallet could not be opened on the chain.
const String kQrNotOpenedText = 'This wallet could not be opened. Try again.';

/// What Flux says when shares picked by hand were taken in and the save after it failed.
const String kQrSharesUnsavedText = 'The shares were read, but the wallet could not be saved. Keep it open: it tries again by itself.';

const kConsolidateHeldCopy = 'A note is held by another spend in progress. Try again when it ends.';

/// The Spendable figure. A read that failed or has not finished is never a
/// number, 0 included: it is [kSpendableSyncing], and the ledger's
/// [ShearLedger.spendableReadError] shows under it. The text is cut from
/// [spendNanos], the exact units the figure was named from, exact at every
/// size (skeptic SPEND, 29 Nov; C-548).
String spendableFigureText({
  required bool sourceBlocked,
  required bool ready,
  required BigInt spendNanos,
}) {
  if (sourceBlocked) return kSpendableNotSyncing;
  if (!ready) return kSpendableSyncing;
  return '${formatSheNanos(spendNanos)} SHE';
}

/// Recipient amount on the flow screen, before the user sends.
Widget flowRecipientAmountLine(String? she) {
  if (she == null || she.isEmpty) return const SizedBox.shrink();
  return SheText('Recipient $she SHE', key: const Key('flow-recipient-amount'));
}

/// Lock-in card stays up at least this long; Dismiss is disabled until then.
const kReserveLockHold = Duration(seconds: 6);

/// Shown after a Reserve lock is accepted. Spendable drops and staking starts now.
const kReserveLockSent =
    'Deposit accepted. Spendable is reduced and staking has started.';

/// Your deposits scroller: two rows visible; extra deposits scroll inside.
const kDepositRowHeight = 22.0;
/// N5: the on-screen label of the miner stats tab (MinerStatsTab). Code,
/// tests and routes name it miner stats.
const kMinerStatsTabLabel = 'Flux';

/// Flux: when the wallet claims mined shares by itself, and that Claim works at any time (Owner
/// ruling on claim timing). Built from the claim rule's own numbers (qr_claim_rule.dart), so the
/// words cannot drift from the rule.
final String kQrClaimRemark = () {
  final hours = qrClaimAgeCapBlocks * 24 ~/ qrBlocksADay;
  final blocks = '$qrClaimAgeCapBlocks'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  return 'A full set of $qrClaimSlots shares is claimed automatically at once, and a smaller set '
      'once its oldest share is $hours hours old (about $blocks blocks). You can tap Claim at any time.';
}();

/// Owner ruling 21 Nov: the same six tabs in this order on every platform.
/// Resistance is not a tab: Shearview's Advanced / raw view shows it.
const kTabs = [
  'Continuum',
  'Flow',
  'Vortex',
  kMinerStatsTabLabel,
  'Shearview',
  'Closure',
];
const kSymbols = ['∇·J = 0', 'J^μ', 'Ω^{μν}', 'Φ', 'S_{μν}', 'G_{μν}'];

/// Continuum side-by-side spendable | stats at this width and above.
const kContinuumSplitWidth = 720.0;
const kExplains = [
  'Spendable first, then Pending, then your payment code.',
  'Send and receive: pay a published payment code or an ssa1 dest.',
  'Contracts which are deployed into your wallet.',
  'Your own miner: hashrate, workers and shares, read from the pool.',
  'Your own history, pending n/9 rows, and the Advanced / raw Tx detail.',
  'Settings: password, backup, restore, node connection, remote-node warning, link and sync.',
];

/// The new-chain bar (Owner ruling C-1174, over C-1106 on Flux): six tabs. Flux is its own
/// tab between Flow and Vortex; Cypher is a section inside Flow. The v12 bar stays [kTabs].
const kV13Tabs = [
  'Continuum',
  'Flow',
  kMinerStatsTabLabel,
  'Vortex',
  'Shearview',
  'Closure',
];
const kV13Symbols = ['∇·J = 0', 'J^μ', 'Φ', 'Ω^{μν}', 'S_{μν}', 'G_{μν}'];
const kV13Explains = [
  'Spendable first, then Pending, then your payment code.',
  'Send and receive: pay a published payment code or an ssa1 dest.',
  'Mining: Claimable, Claim, mined shares, your claim tag, worker tag and miner stats.',
  'Contracts which are deployed into your wallet.',
  'Your own history, pending n/9 rows, and the Advanced / raw Tx detail.',
  'Settings: password, backup, restore, node connection, remote-node warning, link and sync.',
];

/// What login populated, in order. Spendable is first. Sync chrome is later.
final List<String> debugPopulationOrder = <String>[];

Future<void> main(List<String> args) async {
  if (releaseCheckpointMissing()) {
    runApp(const CheckpointMissingApp());
    return;
  }
  armWalletConnect();
  final tipFlag = args.indexOf('--print-tip');
  if (tipFlag >= 0) {
    final report = await continuumTipReport();
    final body = 'pin=$kWalletVersion\n$report\n';
    final out = tipFlag + 1 < args.length ? args[tipFlag + 1] : '';
    if (out.isNotEmpty && !out.startsWith('-')) {
      final f = File(out);
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(body);
    }
    stdout.writeln(body.trimRight());
    final height = RegExp(r'displayHeight=(\d+)').firstMatch(report);
    exit((int.tryParse(height?.group(1) ?? '') ?? 0) >= 1 ? 0 : 2);
  }
  registerShearLicenses();
  installShearFaultScreen();
  runApp(ShearWalletApp(demoTx: false, biometrics: DeviceBiometrics(), newChain: true));
}

/// Release build whose checkpoint pin is still empty. Debug and tests do not
/// reach this. The text is the whole screen.
class CheckpointMissingApp extends StatelessWidget {
  const CheckpointMissingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      // No corner ribbon on any screen of the wallet (C-1248).
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: SheText('checkpoint missing', key: Key('checkpoint-missing')),
        ),
      ),
    );
  }
}

/// The Flow levy line. X14 (FUX P3-9): a quote fault that is not the send
/// gate's wait names itself; 'Fee …' is only the wait for a quote.
String flowFeeLine(String? quote, {String? fault}) {
  if (fault != null) return 'Fee not available: $fault';
  return quote == null ? 'Fee …' : 'Fee $quote SHE';
}

class ShearWalletApp extends StatefulWidget {
  const ShearWalletApp({
    super.key,
    this.session,
    this.ledger,
    this.launchExecutable,
    this.demoTx = false,
    this.reserve,
    this.downloadVortice,
    this.biometrics,
    this.exportDest,
    this.savePicker,
    this.importSrc,
    this.openUrl,
    this.scanQr,
    this.pickQrImage,
    this.startUnlocked = false,
    this.skipPoolSync = false,
    this.askPublicNode = false,
    this.postReserveLock = false,
    this.hostAndroid,
    this.bookLoading = false,
    this.nodeBinary,
    this.startNode,
    this.newChain = false,
    this.qrProve,
    this.qrMinerStatsFetch,
    this.qrPickupFetch,
    this.qrConnect,
    this.qrHash,
    this.qrNowMs,
    this.privacyVpnLink,
    this.privacyVpnNow,
  });

  final ShearSession? session;
  final ShearLedger? ledger;
  final String? launchExecutable;

  /// Local observation only: confirm one testnet round so Shearview has a tx.
  final bool demoTx;
  final ShearReserve? reserve;

  /// Test hook. When set, boot can spawn this binary instead of the pack.
  final String? nodeBinary;

  /// Test hook. Counts or replaces the sidecar process start.
  final ClosureProcessStart? startNode;

  /// Test hook. Production fetches the origin named in the vort1. key.
  final Future<Vortice?> Function(String key)? downloadVortice;
  final ShearBiometrics? biometrics;

  /// Test hook. Production opens a user save dialog (SAF on Android).
  final File Function()? exportDest;

  /// Test hook. Production uses [defaultShewallSavePicker] (no bytes on desktop).
  final Future<String?> Function({Uint8List? bytes})? savePicker;

  /// Test hook. Production opens a user open dialog for shewall.bin.
  final File Function()? importSrc;
  final Future<bool> Function(Uri url)? openUrl;

  /// Test hook. Production opens the device camera to scan a Continuum receive QR.
  final Future<String?> Function()? scanQr;

  /// Test hook for Scan QR image pick. Production uses FilePicker, and ReceiveQrScanPage reads
  /// the picture off the UI isolate (Windows has no mobile_scanner plugin).
  final Future<Uint8List?> Function()? pickQrImage;

  /// Tests: session already sealed and identity in memory.
  final bool startUnlocked;

  /// Tests: skip unlock HTTP so the sign-pull dialog can be driven without a hung pool.
  final bool skipPoolSync;

  /// Tests: show the first-run public-node screen even when [skipPoolSync] is set.
  final bool askPublicNode;

  /// Tests: post Reserve lock to [ledger.pool] even when [skipPoolSync] is set.
  final bool postReserveLock;

  /// Null uses the real platform. Tests set this so a phone bar can be
  /// measured on a desktop host. iOS will use this same coins-only shell.
  final bool? hostAndroid;

  /// Tests: show the first-open Loading spinner without a live credit follow.
  final bool bookLoading;

  /// The wallet on the new chain (PL-9 B, C-1102): after login the original
  /// tabs, plus Cypher, and nothing of v12 reaches the network. The shipped
  /// build sets it (main()); the v12 tests leave it off.
  final bool newChain;

  /// The prover of the new chain's sends (the input file in, the proof out); the bundled
  /// program unless a test gives its own.
  final Future<Uint8List> Function(Map<String, Object?> inputs)? qrProve;

  /// The read of the new chain's miner stats from a pool; the wallet's own unless a test gives one.
  final Future<QrMinerStatsAnswer> Function(Uri uri)? qrMinerStatsFetch;

  /// Tests: the pool's answer for the wallet's box of sealed share receipts.
  final Future<QrMinerStatsAnswer> Function(Uri uri)? qrPickupFetch;

  /// Test hook: how the new-chain wallet reaches a node (default: the node link).
  final Future<QrWalletSource> Function(QrNodeAddress address)? qrConnect;

  /// Test hook: the work hash the new-chain wallet checks headers with (default: ShearHash).
  final Uint8List? Function(Uint8List header)? qrHash;

  /// Test hook: the clock blocks are checked against (default: this machine's).
  final BigInt Function()? qrNowMs;

  /// Test hook: the loopback link to the Shear Privacy VPN app (default: the app's own port).
  final QrPrivacyVpnLink? privacyVpnLink;

  /// Test hook: the clock the Privacy VPN's billing goes by (default: this machine's).
  final DateTime Function()? privacyVpnNow;


  @override
  ShearWalletAppState createState() => ShearWalletAppState();
}

/// Owner ruling C-1175 (19 Dec 2026): the wallet keeps following the chain while it is
/// minimised, hidden, unfocused or behind a dark screen, on a desktop and on a phone; it stops
/// only when it is closed. No lifecycle state stops anything. Coming back to the front is the
/// one state that acts: the wallet reads the chain at once, in case the system held its
/// network back meanwhile.
bool lifecycleReadsAtOnce(AppLifecycleState state) => state == AppLifecycleState.resumed;

/// One lifecycle change, given whether the app was away (hidden or paused: minimised, behind the
/// phone's home screen or a dark screen) since it was last at the front: whether it is away now,
/// whether it resumes the follow (P4) now, and whether it only reads at once (`round`). Only
/// coming back from away resumes: a desktop window that only lost focus (inactive) and got it
/// back was never away, and resuming there would hang up the node link at every click in
/// another window. Such a window still reads the chain at once (a laptop whose lid was shut
/// with the window in front reports only a lost and regained focus): a round, which hangs
/// nothing up.
({bool away, bool resume, bool round}) lifecycleStep(bool away, AppLifecycleState state) => switch (state) {
      AppLifecycleState.hidden || AppLifecycleState.paused => (away: true, resume: false, round: false),
      AppLifecycleState.resumed => (away: false, resume: away, round: !away),
      _ => (away: away, resume: false, round: false),
    };

class ShearWalletAppState extends State<ShearWalletApp>
    with WidgetsBindingObserver {
  /// Phone shell. Android today. The iOS wallet, when it is cut, is this same
  /// coins-only app: no local node and no block continuity card.
  bool get _hostAndroid =>
      widget.hostAndroid ?? (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

  /// First open, before a saved book or a finished note read. Later blocks
  /// keep Continuum on screen.
  bool get _showBookLoading =>
      widget.bookLoading ||
      (_spendableAwaiting && !ledger.restoredBook && !ledger.chainRereadActive);

  /// The wallet on the new chain (testnet v13): its keys, its private codes and its checked tip.
  /// Null until the wallet is open on it; the sync on the new chain sets them.
  QrWalletKeys? qrKeys;
  QrPrivateCodes? qrPrivateCodes;
  int? qrTipHeight;

  /// Keeps the private codes in the wallet file; set with the sync on the new chain.
  void Function(QrPrivateCodes codes)? onQrPrivateCodesChanged;

  late final ShearSession session = widget.session ?? ShearSession();

  /// The theme as chosen, in clear text beside the sealed session (shear_theme_prefs.dart).
  late final ShearThemePrefs _themePrefs = ShearThemePrefs.beside(session.store);
  late final ShearLedger ledger =
      widget.ledger ?? ShearLedger(pool: ShearPoolClient());
  late final ShearBiometrics biometrics =
      widget.biometrics ?? const NoBiometrics();
  final GlobalKey<NavigatorState> _nav = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _snack =
      GlobalKey<ScaffoldMessengerState>();
  ShearIdentity? id;
  String password = '';
  bool unlocked = false;

  /// Nothing of v12 reaches the network: in tests (skipPoolSync) and in a new-chain build.
  bool get _v12Quiet => widget.skipPoolSync || widget.newChain;
  bool _verifying = false;

  /// Sync chrome and the block-height label wait until spendable has painted.
  bool _chromeReady = false;

  /// True from the responding shell until the unlock credit read returns.
  /// The figure is not 0 SHE during that wait.
  bool _spendableAwaiting = false;

  /// The emptied book, on its way to disk. A follow waits for this write.
  Future<void>? _rereadDisk;

  Future<void> _awaitRereadDisk() {
    final pending = _rereadDisk;
    if (pending == null) return Future<void>.value();
    return pending.whenComplete(() {
      if (identical(_rereadDisk, pending)) _rereadDisk = null;
    });
  }

  /// True while opened coins are still being collated. The bar says SYNCING.
  bool _spendSyncing = false;

  /// True after a notes read finished and the sealed height is known.
  bool _bookCollated = false;

  /// Connect bare Flyclient sample. Local-node mode does not read these.
  bool _flySampling = false;
  bool _flyOk = false;
  bool _flyFailed = false;
  bool _flyBusy = false;
  int _flyTip = 0;
  String? _flyGenesis;
  bool _openedPersistOnce = false;
  String? _lockError;

  /// A password is being checked or set: the lock screen says so, and nothing else starts from it.
  bool _lockBusy = false;
  bool _bioReady = false;
  bool _bioStored = false;
  int tab = 0;
  final flowTo = TextEditingController();
  String _flowAcceptedTo = '';
  final flowAmt = TextEditingController();
  final flowMemo = TextEditingController();
  final unlockCtrl = TextEditingController();
  final confirmCtrl = TextEditingController();
  final _birthHeightCtrl = TextEditingController();
  bool _restoreHasMined = false;
  // The lock screen's password fields are hidden until their eye is tapped.
  bool _showLockPw = false;
  bool _showConfirmPw = false;
  final vorticeKeyCtrl = TextEditingController();
  final shearviewQuery = TextEditingController();
  /// Shearview shows the history list, or its Advanced / raw Tx detail.
  bool _shearviewRaw = false;
  final _rawScroll = ScrollController();
  final _pwCurrentCtrl = TextEditingController();
  final _pwNewCtrl = TextEditingController();
  final _pwConfirmCtrl = TextEditingController();
  String? _pwChangeError;
  bool _vorticeBusy = false;
  late final ShearReserve reserve = widget.reserve ?? ShearReserve();
  late final ShearNodeSidecar sidecar;
  Timer? _nodeLogPaint;
  bool _nodeLogDirty = false;
  bool _proofBusy = false;
  bool _proofAgain = false;
  final _nodeConsoleScroll = ScrollController();
  int vortexTab = 0;
  List<Vortice> vortices = leanContinuumVortices();
  final Set<String> openedMemos = {};
  String? lastMemoPlain;
  ThemeMode _themeMode = ThemeMode.light;
  /// X4: the rows opened in Advanced / raw. The transcript is built from the
  /// ledger each time it is shown, never cached text.
  final Map<String, ShearTx> _cliById = {};
  String? _focusedTxId;

  /// The new chain's Shearview History row opened in Advanced / raw ([QrHistoryRow.id]).
  String? _qrFocusedRowId;
  final QrHistoryCache _qrHistory = QrHistoryCache();
  bool _showCtfTranscript = false;
  Timer? _accrualTick;
  Timer? _preloginTick;
  bool _preloginBusy = false;
  int _tipWatchGen = 0;

  /// The tip stream to the consented public node (Android, Connect bare).
  /// Held only while the app is in the foreground.
  TipWatch? _tipWatch;
  bool _tipBusy = false;
  bool _creditBusy = false;
  int _copiedSessionRev = -1;
  int _tipNoteKicks = 0;
  bool _creditAgain = false;
  bool _pullBusy = false;
  Timer? _creditFollow;
  DateTime _lastPersist = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPoll = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastVault = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastPaintSealed = -1;
  BigInt _lastPaintSpendable = BigInt.zero;
  int _lastPaintPending = 0;
  Map<String, dynamic>? _pullOffer;
  bool _pullPrompting = false;
  final Set<String> _handledPullIds = {};
  bool _showReceiveQr = false;
  Map<String, dynamic>? _reserveLockNotice;

  /// The last Reserve portal read failed. Shown on the pane, never painted.
  String? _vaultReadError;
  String? _reserveVoteDraft;
  Timer? _reserveLockHold;
  bool _reserveLockDismissable = false;
  int _mempoolDepth = 0;
  String? _flowSendAdvisory;
  bool _flowSendOk = false;
  bool _flowSending = false;
  bool _reserveVoteBusy = false;
  // The epoch-end relock this wallet signed, read from disk once.
  bool _relockBusy = false;
  bool _relockLoaded = false;
  RelockRecord? _relockRecord;

  /// In-flight Flow send. Plate tests read the Cancel flag from here.
  bool get debugFlowSending => _flowSending;
  SendProgress? get debugFlowProgress => _flowProgress;
  String? _flowFeeQuote;
  String? _flowRecipientShe;
  String? _flowProgressText;
  SendProgress? _flowProgress;
  int _flowQuoteGen = 0;
  // Send all: the pay the line names, the figure and memo it was planned for.
  BigInt? _sendAllNanos;
  String? _sendAllBasis;
  int _sendAllGen = 0;
  String? _flowReceiveDest;
  String? _spentDestWarn;
  bool _newMemoExpanded = false;
  late final List<ScrollController> _tabScroll;
  final _depositsScroll = ScrollController();
  bool _reserveUnprivateOk = false;
  bool _awaitingPublicChoice = false;

  /// False while a locked session still holds the default Connect bare mode.
  /// Persist must not write that default over the sealed choice.
  bool _nodeChoiceLive = false;
  bool _localNodePending = false;
  bool _localChoiceOpening = false;
  final _ownNodeCtrl = TextEditingController();
  String? _ownNodeError;
  String? _reserveDepositProgress;
  final _reserveLockSetsCtrl = TextEditingController(text: '1');

  final List<String> _pendingNodeLines = [];
  Future<void>? _nodeLogApply;

  void _ingestNodeLine(String line) {
    if (!mounted || line.isEmpty) return;
    _pendingNodeLines.add(line);
    _nodeLogApply ??= _drainNodeLog();
  }

  Future<void> _drainNodeLog() async {
    try {
      while (mounted && _pendingNodeLines.isNotEmpty) {
        final batch = List<String>.from(_pendingNodeLines);
        _pendingNodeLines.clear();
        await followNodeLog(batch);
      }
    } finally {
      _nodeLogApply = null;
      if (mounted && _pendingNodeLines.isNotEmpty) {
        _nodeLogApply = _drainNodeLog();
      }
    }
  }

  /// Node log lines while sync is moving. The status scan is [parseNodeLogBatchOffUi].
  /// Appending the text and painting stay on this isolate so a frame can run.
  @visibleForTesting
  Future<void> followNodeLog(List<String> lines) async {
    await Future<void>.delayed(Duration.zero);
    if (!mounted || lines.isEmpty) return;
    sidecar.seekerTip = ledger.pool?.liveTip ?? ledger.displayHeight;
    for (final line in lines) {
      sidecar.addLog(line);
    }
    final st = await parseNodeLogBatchOffUi(lines);
    if (!mounted) return;
    var matched = false;
    if (st != null) {
      sidecar.reportedHeight = st.height;
      sidecar.reportedIbd = st.ibd;
      if (!st.ibd &&
          desktopNodeTipCounts(
            sidecar.committed,
            ownNode:
                session.ownNodeUrl.trim().isNotEmpty ||
                ledger.pool?.usesOwnNode == true,
          )) {
        ledger.noteNodeCheckedTip(st.height);
      }
      matched = sidecar.takeOverIfMatched();
    }
    _requestShellPaint();
    if (_localNodePending && sidecar.honest) unawaited(_finishLocalChoice());
    if (sidecar.localSyncNoticeDue(caughtTip: matched)) _showLocalNodeSynced();
    if (sidecar.hasHeldBlocks) unawaited(_openSidecarProofs());
  }

  /// The header tip already moved. Read notes now, and again while the note
  /// host is still a block behind that header. Four tries, then the hot poll.
  Future<void> _kickNotesForTip() async {
    final ident = id;
    if (!mounted || !unlocked || ident == null || _v12Quiet) return;
    if (!ledger.notesBehindSealedTip && !ledger.spendableReadFailed) {
      _tipNoteKicks = 0;
      return;
    }
    if (_creditBusy) {
      Timer(const Duration(milliseconds: 400), () {
        unawaited(_kickNotesForTip());
      });
      return;
    }
    _tipNoteKicks++;
    _creditBusy = true;
    if (mounted) setState(() => _spendSyncing = true);
    try {
      // LAG-6 in place: at the tip the UI ledger follows the new block
      // itself (header hash on the hash isolate); a longer gap, a branch
      // below its checked window, or no window yet goes to the follow worker.
      var done = false;
      if (ledger.inPlaceRefusal().isEmpty) {
        done = await ledger.followInPlace(
          restFrame: ident.address,
          paymentCode: ident.paymentCode,
          onCoins: _onOpenedCoins,
        );
      }
      if (!done) {
        await _followCredits(
          ident,
          full: false,
          spendableFirst: true,
          onCoins: _onOpenedCoins,
        );
      } else {
        // The new tip and Spendable paint before the ledger copy for the
        // save runs on this isolate.
        if (mounted) _requestShellPaint();
        await Future<void>.delayed(Duration.zero);
      }
      final tCopy = DateTime.now().microsecondsSinceEpoch;
      _rememberLedger();
      debugFollowStepSink?.call('gui.rememberLedger', DateTime.now().microsecondsSinceEpoch - tCopy, const <String, Object?>{});
      unawaited(session.persist());
      if (mounted) _requestShellPaint();
    } catch (_) {
      ledger.noteSpendableReadFailed();
    } finally {
      _creditBusy = false;
      _spendableAwaiting = false;
      if (_spendSyncing && mounted) setState(() => _spendSyncing = false);
      if (_creditAgain && mounted && unlocked) _armCreditFollow();
    }
    if (!mounted || !unlocked) return;
    if (!ledger.notesBehindSealedTip && !ledger.spendableReadFailed) {
      _tipNoteKicks = 0;
      return;
    }
    // LAG-6: an open wallet keeps reading until it is at the tip.
    Timer(tipNoteKickDelay(_tipNoteKicks), () {
      unawaited(_kickNotesForTip());
    });
  }

  /// About 8 Hz. Log lines, tip height, and proof walks share this paint.
  void _requestShellPaint() {
    if (!mounted) return;
    _nodeLogDirty = true;
    _nodeLogPaint ??= Timer(const Duration(milliseconds: 125), _paintNodeLog);
  }

  /// One follow-up credit sync after a burst. It does not re-enter on the
  /// same turn as the sync that just finished.
  void _armCreditFollow() {
    if (_creditFollow != null) return;
    _creditFollow = Timer(const Duration(milliseconds: 125), () {
      _creditFollow = null;
      if (!mounted || !unlocked) return;
      if (!_creditAgain) return;
      if (_creditBusy) {
        _armCreditFollow();
        return;
      }
      _creditAgain = false;
      unawaited(_onNodeTip(ledger.displayHeight));
    });
  }

  /// About 8 Hz. Every line is already ingested; this only publishes.
  void _paintNodeLog() {
    _nodeLogPaint = null;
    if (!mounted || !_nodeLogDirty) return;
    _nodeLogDirty = false;
    setState(() {});
    _pinNodeConsole();
  }

  void _pinNodeConsole() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_nodeConsoleScroll.hasClients) return;
      final max = _nodeConsoleScroll.position.maxScrollExtent;
      if (max > 0 && _nodeConsoleScroll.offset != max) {
        _nodeConsoleScroll.jumpTo(max);
      }
    });
  }

  /// The wallet starts no node of its own (the v12 sidecar is gone): it follows the Sentinel
  /// node the user adds. A test may still hand in a start hook; this ends its log painting.
  Future<void> _stopSharedNode() async {
    _nodeLogPaint?.cancel();
    _nodeLogPaint = null;
  }

  @override
  void initState() {
    super.initState();
    // The saved theme, before the first frame: the sealed session cannot be read until unlock.
    if (_themePrefs.readDark() case final dark?) _themeMode = dark ? ThemeMode.dark : ThemeMode.light;
    final headers = verifiedHeaderStorePath(session.store.path);
    if (headers.isNotEmpty) ledger.bindHeaderStore(headers);
    // A merge's record is on disk before its body leaves (WH F-N19).
    wireMergePersist(ledger, () async {
      _rememberLedger();
      await session.persistDurable();
    }, onAborted: _rememberLedger);
    ledger.onHeaderProgress = () {
      if (mounted) _requestShellPaint();
    };
    WidgetsBinding.instance.addObserver(this);
    final beside = File(Platform.resolvedExecutable).parent.path;
    final dataDir = closureNodeDataDir(
      override:
          Platform.environment['SHEAR_DATA'] ??
          Platform.environment['SHEAR_NODE_DATA'],
      besideDir: beside,
    );
    _ownNodeCtrl.text = session.ownNodeUrl;
    sidecar =
        ShearNodeSidecar(
            android: widget.hostAndroid ?? (!kIsWeb && Platform.isAndroid),
            storedMode: widget.session?.closureSendMode,
            nodeBinary: widget.nodeBinary,
            dataDir: dataDir,
            datadirEmpty: () => closureDatadirEmpty(dataDir),
            startProcess: widget.startNode,
            onStop: _stopSharedNode,
          )
          ..proofSink = ledger;
    final scrollSlots = kTabs.length > kV13Tabs.length ? kTabs.length : kV13Tabs.length;
    _tabScroll = List.generate(scrollSlots, (_) => ScrollController());
    _boot();
  }

  @override
  void dispose() {
    _fluxLive?.cancel();
    _qrPickup?.dispose();
    _qrAutoClaim?.dispose();
    _qr?.controller.removeListener(_onQrWallet);
    _qr?.controller.dispose();
    _qrPulse.dispose();
    _fluxPulse.dispose();
    unawaited(_followKeeper.release());
    _vpnDriver?.dispose(); // no round, call or timer of the Privacy VPN outlives the open wallet
    session.releasePrivacyVpn(); // another window on this wallet may pay from here on
    _qrNodeCtrl.dispose();
    _ownNodeCtrl.dispose();
    _reserveLockSetsCtrl.dispose();
    flowTo.dispose();
    flowAmt.dispose();
    flowMemo.dispose();
    unlockCtrl.dispose();
    confirmCtrl.dispose();
    _birthHeightCtrl.dispose();
    vorticeKeyCtrl.dispose();
    shearviewQuery.dispose();
    _rawScroll.dispose();
    _pwCurrentCtrl.dispose();
    _pwNewCtrl.dispose();
    _pwConfirmCtrl.dispose();
    for (final c in _tabScroll) {
      c.dispose();
    }
    _depositsScroll.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _tipWatchGen += 1;
    _tipWatch?.close();
    _tipWatch = null;
    stopFollowService();
    _accrualTick?.cancel();
    _preloginTick?.cancel();
    _nodeLogPaint?.cancel();
    _creditFollow?.cancel();
    _nodeConsoleScroll.dispose();
    _reserveLockHold?.cancel();
    super.dispose();
  }

  /// How long a window that is closed waits for a save that is out. A longer one is given up: the wallet file
  /// is then the last whole one, and the next opening clears what the save left ([clearSessionParts]).
  static const Duration closeWait = Duration(seconds: 15);

  @override
  Future<ui.AppExitResponse> didRequestAppExit() async {
    try {
      await Future.wait([?_qr?.controller.savesLanded()]).then((_) => session.writesLanded()).timeout(closeWait);
    } catch (_) {
      // Closed all the same.
    }
    return ui.AppExitResponse.exit;
  }

  // Hidden or paused since the app was last at the front (lifecycleStep).
  bool _wasAway = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in front: the Privacy VPN's receipt and top-up are looked at now, not at the next tick.
    if (lifecycleReadsAtOnce(state)) unawaited(_vpnDriver?.roundNow());
    final step = lifecycleStep(_wasAway, state);
    _wasAway = step.away;
    // Focus back on a window that was never away: the chain is read at once, on the link held.
    if (step.round) unawaited(_qr?.controller.round(timed: false));
    if (!step.resume) return;
    // Back at the front from away: every node is asked again, a link the system dropped while
    // the app slept is dialled again, and the follow runs now (P4).
    unawaited(_qr?.controller.resume());
  }

  /// Copy the unlocked choice onto the sidecar. A locked session still has the
  /// default Connect bare string, and that default is not the stored choice.
  void _installStoredNodeChoice() {
    final mode = closureModeFromStored(
      session.closureSendMode,
      android: _hostAndroid,
    );
    sidecar
      ..committed = mode
      ..pending = mode;
    _nodeChoiceLive = true;
  }

  Future<void> _spawnStoredNode() {
    if (_hostAndroid) return Future<void>.value();
    final underTest = Platform.environment['FLUTTER_TEST'] == 'true';
    if (underTest && widget.startNode == null) return Future<void>.value();
    final mode = sidecar.committed;
    if (mode == ClosureSendMode.localNode ||
        mode == ClosureSendMode.localNodeFull) {
      return sidecar.apply();
    }
    return Future<void>.value();
  }

  void _keepStoredNodeChoice() {
    if (!_nodeChoiceLive) return;
    session.closureSendMode = closureModeStored(sidecar.committed);
  }

  Future<void> _boot() async {
    if (await viewOnlyStoreForWindow(session.store.path)) {
      _lockError = kViewOnlyGuiRefusal;
      if (mounted) setState(() {});
      return;
    }
    id = await session.loadOrCreate();
    _adoptSealedTheme();
    // A locked seal has not been opened, so the in-memory mode is still the
    // default. Do not copy that default, and do not start a node from it.
    if (session.needsUnlock) {
      _nodeChoiceLive = false;
    } else if (!_nodeChoiceLive) {
      _installStoredNodeChoice();
      unawaited(_spawnStoredNode());
    }
    _syncJoinRoster();
    // W56: a session from before W56 had a token and a wrap of the password
    // in the plain secure store. Delete them, do not migrate them; the
    // password is asked for and biometrics stay off until sealed again.
    if (session.legacyBiometrics) {
      try {
        await biometrics.dropLegacy();
      } catch (_) {}
      session.legacyBiometrics = false;
    }
    try {
      _bioReady = await biometrics.available;
    } catch (_) {
      _bioReady = false;
    }
    // W55/W56: nothing is read from the keyring at start. The remembered
    // password sits behind an OS biometric check, so reading it here would
    // raise that check (and a locked desktop keyring would prompt). The
    // session flag says one was sealed; it counts only where biometrics work.
    _bioStored = _bioReady && session.biometricsEnabled;
    if (widget.startUnlocked &&
        session.identity != null &&
        session.password != null) {
      await _enterWallet(session.password!);
      return;
    }
    if (!_v12Quiet) unawaited(_preloginSync());
    if (mounted) setState(() {});
  }

  /// Headers/tip from the local node before unlock. Spend keys stay sealed.
  Future<void> _preloginSync() async {
    Future<void> once() async {
      try {
        await runPreloginOnce(work: () => ledger.syncTip(proveChain: false));
      } catch (_) {}
      if (mounted && !unlocked) setState(() {});
    }

    await once();
    _preloginTick?.cancel();
    _preloginTick = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || unlocked) {
        _preloginTick?.cancel();
        return;
      }
      if (_preloginBusy) return;
      _preloginBusy = true;
      unawaited(
        once().whenComplete(() {
          _preloginBusy = false;
        }),
      );
    });
  }

  void _syncJoinRoster() {
    final seen = <String>{};
    final extras = <Vortice>[];
    for (final v in [...session.deployedVortices, ...vortices]) {
      if (isPinnedProgram(v.id) ||
          isReservedProgram(v.id) ||
          v.id.isEmpty ||
          seen.contains(v.id))
        continue;
      // The new chain downloads no vortice: it shows one only while its code is the code this
      // wallet ships (R167; R09 section 2.7).
      if (widget.newChain && !qrVorticeStillShipped(v.id, v.bundle, shipped: kQrWalletVortices)) continue;
      seen.add(v.id);
      extras.add(v);
    }
    vortices = [reserveVortice, ...extras];
    final chips = vortices.where(vorticeChipVisible).length + 1;
    if (vortexTab >= chips) vortexTab = 0;
  }

  /// The new chain's vortice key (R167): added only when it names code this wallet ships, by
  /// its SHA-384 hash. Nothing is downloaded and no host is asked.
  void _addQrVortice(String key) {
    final QrShippedVortice v;
    try {
      v = qrVorticeAdmit(key, shipped: kQrWalletVortices);
    } on QrError catch (e) {
      _snack.currentState?.showSnackBar(SnackBar(content: SheText(qrLaunchpadFaultLine(e.reason))));
      return;
    }
    final next = deployVortice(vortices, Vortice(id: v.program, name: v.name, bundle: v.codeHash));
    if (next.length == vortices.length) return;
    session.deployedVortices = next.where((x) => !isPinnedProgram(x.id) && x.id.isNotEmpty).toList();
    setState(() {
      vortices = next;
      vortexTab = next.where(vorticeChipVisible).length - 1;
      vorticeKeyCtrl.clear();
    });
    unawaited(session.persist());
  }

  bool _qrKeyWhole(String text) {
    try {
      qrVorticeKeyDecode(text);
      return true;
    } on QrError {
      return false;
    }
  }

  Future<void> _deployFromKey(String raw) async {
    final key = raw.trim();
    if (widget.newChain) {
      _addQrVortice(key);
      return;
    }
    final parsed = parseVorticeKey(key);
    if (parsed == null) return;
    if (vortices.any((v) => v.id == parsed.id)) return;
    if (_vorticeBusy) return;
    _vorticeBusy = true;
    try {
      final origin = parsed.origin ?? '';
      var consent = session.publicNodeConsent;
      var warned = session.remoteWarningAck;
      if (widget.downloadVortice == null &&
          origin.isNotEmpty &&
          remoteWarningNeeded(origin) &&
          !warned) {
        if (!mounted) return;
        // The app state sits above MaterialApp. The navigator context can show the dialog.
        final dialogContext = _nav.currentContext;
        if (dialogContext == null || !dialogContext.mounted) return;
        final once = await _confirmPublicIp(dialogContext);
        if (!once) {
          _snack.currentState?.showSnackBar(
            SnackBar(content: SheText(widget.newChain ? 'Public node not accepted.' : kPublicNodeEverySendCopy)),
          );
          return;
        }
        session.remoteWarningAck = true;
        warned = true;
        if (await vorticeOriginIsPublic(origin)) consent = true;
      }
      final Vortice? got;
      try {
        got = widget.downloadVortice != null
            ? await widget.downloadVortice!(key)
            : await downloadVorticeFromOrigin(
                key,
                publicConsent: consent,
                remoteWarningSeen: warned,
                identifiers: ledger.guardIdentifiers(),
                published: ledger.guardPublished(),
              );
      } on StateError catch (e) {
        if (mounted) {
          _snack.currentState?.showSnackBar(SnackBar(content: SheText(e.message)));
        }
        return;
      }
      if (!mounted) return;
      if (got == null) {
        _snack.currentState?.showSnackBar(
          const SnackBar(content: SheText('Could not fetch that vortice.')),
        );
        return;
      }
      final next = deployVortice(vortices, got);
      if (next.length == vortices.length) return;
      session.deployedVortices = next
          .where((v) => !isPinnedProgram(v.id) && v.id.isNotEmpty)
          .toList();
      if (!mounted) return;
      setState(() {
        vortices = next;
        vortexTab = next.where(vorticeChipVisible).length - 1;
        vorticeKeyCtrl.clear();
      });
      await session.persist();
    } finally {
      _vorticeBusy = false;
    }
  }

  Future<void> _removeVortice(BuildContext context, Vortice v) async {
    if (v.id == reserveProgram ||
        isPinnedProgram(v.id) ||
        isReservedProgram(v.id) ||
        v.id == '_add') {
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const SheText('Remove vortice'),
        content: ForeignText(
          widget.newChain
              ? 'Remove ${v.name} from this wallet? Its vortice key adds it again. The Reserve stays.'
              : 'Remove ${v.name} from this wallet? The programme stays at the vort1 origin. The Reserve stays.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('vortice-remove-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const SheText('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final next = removeVortice(vortices, v.id);
    session.deployedVortices = next
        .where((x) => !isPinnedProgram(x.id) && x.id.isNotEmpty)
        .toList();
    if (!mounted) return;
    setState(() {
      vortices = next;
      vortexTab = 0;
    });
    await session.persist();
  }

  /// Drop the lock field's focus before the gate leaves the tree. A focused
  /// field still depends on the gate's inherited widgets, and debug mode
  /// asserts when that gate is replaced in the same frame.
  void _dropLockFocus() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  Future<void> _lockWork(Future<void> Function() work) async {
    if (_lockBusy) return;
    setState(() {
      _lockBusy = true;
      _lockError = null;
    });
    try {
      await work();
    } finally {
      _lockBusy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _setPassword(String pw, String confirm) => _lockWork(() => _setPasswordNow(pw, confirm));

  Future<void> _setPasswordNow(String pw, String confirm) async {
    _dropLockFocus();
    final watchOnly = await viewOnlyStoreForWindow(session.store.path);
    if (!mounted) return;
    if (watchOnly) {
      setState(() => _lockError = kViewOnlyGuiRefusal);
      return;
    }
    final err = walletPasswordError(pw, confirm: confirm);
    if (err != null) {
      setState(() {
        _lockError = err == 'mismatch'
            ? 'Passwords do not match.'
            : err == 'too_short'
            ? 'Use at least $kMinWalletPasswordLen characters.'
            : 'Enter a password that encrypts shewall.bin.';
      });
      return;
    }
    try {
      await session.setPassword(pw, confirm: confirm);
    } catch (e) {
      // The session set no password (the file was not saved): this stays
      // the Set password screen.
      setState(() => _lockError = sessionSaveMetOther(e)
          ? '$kSessionOtherText No password was set. Close the program and open it again to unlock the wallet that is there.'
          : 'Could not save the wallet file. No password was set. Try again.');
      return;
    }
    await _enterWallet(pw);
  }

  /// The show/hide eye of a password field.
  Widget _passwordEye(Key key, bool shown, VoidCallback onTap) => IconButton(
        key: key,
        tooltip: shown ? 'Hide password' : 'Show password',
        icon: Icon(shown ? Icons.visibility_off : Icons.visibility),
        onPressed: onTap,
      );

  Future<void> _unlock(String pw) => _lockWork(() => _unlockWith(pw));

  Future<void> _unlockWith(String pw) async {
    _dropLockFocus();
    final watchOnly = await viewOnlyStoreForWindow(session.store.path);
    if (!mounted) return;
    if (watchOnly) {
      setState(() => _lockError = kViewOnlyGuiRefusal);
      return;
    }
    if (session.needsPasswordSet) {
      await _setPasswordNow(pw, confirmCtrl.text);
      return;
    }
    if (pw.isEmpty) {
      setState(() => _lockError = 'Enter your wallet password.');
      return;
    }
    try {
      id = await session.unlock(pw);
    } catch (e) {
      final msg = e is FormatException ? e.message : '';
      if (msg.startsWith('shewall_reset_required')) {
        setState(
          () => _lockError =
              'This shewall is from a prior book. Reset the wallet for $kBookMagic.',
        );
        return;
      }
      // W53: "Wrong password." only when the password did not open the file.
      if (msg == kErrSessionUnreadable) {
        setState(() => _lockError = kSessionUnreadableText);
        return;
      }
      if (sessionFileFaultText(msg) case final said?) {
        setState(() => _lockError = said);
        return;
      }
      setState(() => _lockError = sessionRefusedBesidePart(e) ? kSessionPasswordOrDamagedText : (msg == 'wrong_password' ? 'Wrong password.' : shownFailure(e)));
      return;
    }
    await _enterWallet(pw);
  }

  // Whether what the lock screen is busy with ([_lockWork]) is an import.
  bool _importing = false;

  // One at a time, and nothing else of the lock screen meanwhile: two imports at once would leave open one wallet and
  // on disk the other.
  Future<void> _importShewall() => _lockWork(() async {
        setState(() => _importing = true);
        try {
          await _importShewallNow();
        } finally {
          _importing = false;
        }
      });

  Future<void> _importShewallNow() async {
    final pw = unlockCtrl.text;
    if (pw.isEmpty) {
      setState(
        () => _lockError = 'Enter the password that encrypts this shewall.bin.',
      );
      return;
    }
    // A wallet already stored here is never replaced, locked or unlocked.
    // No confirm-and-replace: an import would lose every key made since that
    // backup (WH-R12-2, CA-R12-2). The lock gate shows _lockError; an unlocked
    // shell shows the same sentence on the snack bar.
    if (session.hasStoredWallet) {
      const msg = 'A wallet is already stored here. Unlock it, or import into a new wallet folder.';
      setState(() => _lockError = msg);
      _snack.currentState?.showSnackBar(const SnackBar(content: SheText(msg)));
      return;
    }
    final int? birth;
    try {
      birth = parseBirthHeight(_birthHeightCtrl.text);
    } on FormatException catch (e) {
      setState(() => _lockError = e.message);
      return;
    }
    var metOther = false;
    try {
      final src = widget.importSrc?.call() ?? await pickShewallImportFile();
      if (src == null) {
        setState(() => _lockError = 'No shewall.bin selected.');
        return;
      }
      // Taken only once the import has gone through: a failed import leaves nothing behind.
      Map<String, dynamic>? flux;
      final imported = await importEncryptedShewall(
        src: src,
        password: pw,
        ledger: ledger,
        onVortices: (v) => session.deployedVortices = v,
        onFlux: (j) => flux = j,
      );
      session.identity = imported;
      // Stealth, dests, txs and notes land in the sealed session before the
      // wallet is entered, so a reopen before follow still has the keys (WH-R12-1).
      session.rememberedDests = ledger.exportedDests();
      session.rememberedStealth = ledger.exportStealthDests();
      session.rememberedDestCount = ledger.destCount;
      session.rememberedDestIndex = ledger.destIndex;
      session.rememberedSealedHeight = ledger.savedRestoreTip;
      session.rememberedOpenedProofs = ledger.exportOpenedProofs();
      session.rememberedNotes = ledger.exportNotesForSession();
      session.rememberedLockDebitRows = ledger.exportLockDebitRows();
      session.rememberedMerges = ledger.exportMergesForSession();
      session.rememberedNotesCovered = ledger.notesCovered;
      session.rememberedBodyProof = ledger.bodyProofRequired;
      session.rememberedBodyLeaves = ledger.exportProvenLeaves();
      session.rememberedChainGenesis = ledger.chainGenesis;
      final answers = RestoreAnswers(birthHeight: birth, hasMined: _restoreHasMined);
      ledger.beginRestore(answers);
      session.rememberedBodyScanTo = ledger.bodyScanTo;
      session.rememberedRestore = true;
      session.rememberedBirthHeight = answers.birthHeight;
      session.rememberedHasMined = answers.hasMined;
      session.rememberedRestoreScanStart = ledger.restoreScanStart;
      session.rememberedTxs = [
        for (final t in ledger.transactions)
          if (t.kind != 'sample') t.toJson(),
      ];
      if (flux != null) session.applyFluxBackup(flux!);
      try {
        await session.setPassword(pw);
      } catch (e) {
        metOther = sessionSaveMetOther(e);
        // The import did not go through: what was taken from the backup is put down again.
        if (flux != null) session.applyFluxBackup(const {'v': 1});
        session.deployedVortices = const [];
        rethrow;
      }
      await _enterWallet(pw);
    } catch (_) {
      setState(
        () => _lockError = metOther ? '$kSessionOtherText Your backup file is as it was.' : 'Import failed. Check the file and password.',
      );
    }
  }

  Future<bool> _sealBiometricsOn(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('bio-seal'),
        title: const SheText('Seal biometrics with password'),
        content: ShearPasswordField(
          key: const Key('bio-seal-password'),
          controller: ctrl,
          label: 'Wallet password',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const SheText('Seal'),
          ),
        ],
      ),
    );
    if (ok != true) {
      ctrl.dispose();
      return false;
    }
    final pw = ctrl.text;
    ctrl.dispose();
    try {
      if (session.password != null && session.password != pw) {
        throw const FormatException('wrong_password');
      }
      if (session.needsUnlock || session.identity == null) {
        await session.unlock(pw);
      } else if (session.password != pw) {
        throw const FormatException('wrong_password');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: SheText('Wrong password. Biometrics stay off.')),
        );
      }
      return false;
    }
    // W56: stored only behind the OS biometric check; if the OS did not seal
    // it (check refused, no binding here), biometrics stay off.
    var sealed = false;
    try {
      sealed = await biometrics.rememberPassword(pw);
    } catch (_) {}
    if (!sealed) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: SheText('Biometrics did not seal the password. Biometrics stay off.')),
        );
      }
      return false;
    }
    session.biometricsEnabled = true;
    _bioStored = true;
    await session.persist();
    return true;
  }

  @visibleForTesting
  Future<void> unlockBiometricsNow() => _unlockBiometric();

  /// Same path as the lock-gate Set password / Unlock buttons. Argon2id cannot complete in FakeAsync.
  @visibleForTesting
  Future<void> setPasswordNow() =>
      _setPassword(unlockCtrl.text, confirmCtrl.text);

  @visibleForTesting
  Future<void> unlockNow() => _unlock(unlockCtrl.text);

  /// W50: the levy quote the Flow amount field runs, awaited.
  @visibleForTesting
  Future<void> refreshFlowFeeNow() => _refreshFlowFee();

  /// Same path as the Closure Change password button. Argon2id cannot complete in FakeAsync.
  @visibleForTesting
  Future<void> changePasswordNow() => _changePassword();

  /// Closure: reseal shewall.bin under a new password. The current password
  /// must match the one this session was opened with.
  Future<void> _changePassword() async {
    void fail(String msg) {
      if (mounted) setState(() => _pwChangeError = msg);
    }
    if (ledger.viewOnly || await viewOnlyStoreForWindow(session.store.path)) {
      fail(kViewOnlyGuiRefusal);
      return;
    }
    final current = session.password;
    if (current == null || _pwCurrentCtrl.text != current) {
      fail('Current password is wrong.');
      return;
    }
    final pw = _pwNewCtrl.text;
    final err = walletPasswordError(pw, confirm: _pwConfirmCtrl.text);
    if (err != null) {
      fail(err == 'mismatch'
          ? 'Passwords do not match.'
          : err == 'too_short'
          ? 'Use at least $kMinWalletPasswordLen characters.'
          : 'Enter a password that encrypts shewall.bin.');
      return;
    }
    try {
      await session.setPassword(pw, confirm: _pwConfirmCtrl.text);
    } catch (_) {
      fail('Could not seal the wallet.');
      return;
    }
    password = pw;
    var bioOff = false;
    if (session.biometricsEnabled && _bioReady && _bioStored) {
      var resealed = false;
      try {
        resealed = await biometrics.rememberPassword(pw);
      } catch (_) {}
      // W56: the old password must not stay behind biometrics.
      if (!resealed) {
        try {
          await biometrics.forget();
        } catch (_) {}
        session.biometricsEnabled = false;
        _bioStored = false;
        bioOff = true;
        await session.persist();
      }
    }
    _pwCurrentCtrl.clear();
    _pwNewCtrl.clear();
    _pwConfirmCtrl.clear();
    if (!mounted) return;
    setState(() => _pwChangeError = null);
    _snack.currentState?.showSnackBar(
      SnackBar(
        content: SheText(bioOff
            ? 'Password changed. shewall.bin is sealed with the new one. Biometric unlock is off.'
            : 'Password changed. shewall.bin is sealed with the new one.'),
      ),
    );
  }

  /// LAG-6: the GUI's own path for a new tip (the tip stream and the tip
  /// poll call it): [_onNodeTip], then its note follow, ledger copy and
  /// session save. Returns once the follow and the copy are done; the save
  /// it queues may still be landing.
  @visibleForTesting
  Future<void> onNodeTipNow(int height) async {
    _debugTipKick = null;
    await _onNodeTip(height);
    final kick = _debugTipKick;
    if (kick != null) await kick;
  }

  Future<void>? _debugTipKick;

  /// Same path as the lock-gate and Closure Import buttons.
  @visibleForTesting
  Future<void> importShewallNow() => _importShewall();

  /// Same path as the Closure Export button. Argon2id cannot complete in FakeAsync.
  @visibleForTesting
  Future<void> exportShewallNow() async {
    final ident = id ?? session.identity;
    final pw = session.password ?? password;
    void snack(String msg) =>
        _snack.currentState?.showSnackBar(SnackBar(content: SheText(msg)));
    if (ident == null || pw.isEmpty) {
      snack('Unlock with your password first.');
      return;
    }
    if (session.biometricsEnabled) {
      final ok = await biometrics.authenticate(reason: 'Export shewall.bin');
      if (!ok) {
        snack('Re-auth required to export.');
        return;
      }
    }
    try {
      _rememberLedger();
      final packed = await exportShewallOffUi(
        identity: ident,
        ledger: ledger,
        reserveSnapshot: session.rememberedReserve,
        vortices: session.deployedVortices,
        flux: session.fluxBackup(),
      );
      final sealed = await sealShewallBin(packed, pw);
      final path = await saveShewallBytes(
        sealed,
        dest: widget.exportDest?.call(),
        picker: widget.savePicker,
      );
      snack('Wrote encrypted $shewallName to $path');
    } catch (e) {
      snack(passwordKeyDiffers(e) ? 'The backup was not made: this device could not work out the password key safely. Nothing was written. Try again.' : 'Export failed: ${shownFailure(e)}');
    }
  }

  Future<void> _unlockBiometric() async {
    if (!_bioReady || !(_bioStored || session.biometricsEnabled)) return;
    // W56: the OS biometric check is what releases the password (Keystore /
    // Keychain). A failed or cancelled check releases nothing.
    String? stored;
    try {
      stored = await biometrics.recalledPassword(reason: 'Unlock Shear');
    } catch (_) {
      stored = null;
    }
    if (stored == null || stored.isEmpty) {
      setState(() => _lockError = 'Biometrics failed. Use your password.');
      return;
    }
    await _unlock(stored);
  }

  Future<void> _enterWallet(String pw) async {
    _preloginTick?.cancel();
    if (session.identity == null) return;
    // Unlock has applied the sealed choice. Start that node now, before any
    // later Apply can write the pre-unlock Connect bare default back.
    if (!_nodeChoiceLive) {
      _installStoredNodeChoice();
      unawaited(_spawnStoredNode());
    }
    // Write the scrubbed book before any credit follow re-reads session.json.
    // Otherwise the worker would put the stub height 20 back.
    if (session.bookCacheNeedsPersist) {
      await session.persist();
      session.bookCacheNeedsPersist = false;
    }
    id = session.identity;
    password = pw;
    _adoptSealedTheme();
    // A watch session left this ledger view-only. Unlock is the explicit
    // switch back to the sealed spend wallet, not a Flow rebuild.
    ledger.prepareFullWalletUnlock();
    final entering = id!;
    if (widget.newChain && widget.qrHash == null) {
      await prepareIdentityBind(entering);
      if (!mounted || !identical(id, entering)) return;
    }
    ledger.bindIdentity(entering);
    ledger.bindVaultDest(restFrame: id!.address, viewKey: id!.viewKey);
    ledger.restoreDests(session.rememberedDests);
    ledger.restoreStealthDests(session.rememberedStealth);
    ledger.restoreSealedTip(
      session.rememberedSealedHeight,
      genesis: session.rememberedChainGenesis,
    );
    ledger.restoreOpenedProofs(session.rememberedOpenedProofs);
    if (session.rememberedTxs.isNotEmpty) {
      await applyUserArchiveOffUi(ledger, {
        'dests': session.rememberedDests,
        'destCount': session.rememberedDestCount,
        'destIndex': session.rememberedDestIndex,
        'sealedHeight': session.rememberedSealedHeight,
        if (session.rememberedChainGenesis != null)
          'chainGenesis': session.rememberedChainGenesis,
        'txs': session.rememberedTxs,
      });
    }
    // After the archive. replaceFromBackup clears the painted sum, and the
    // saved notes put the accepted coins back without opening them again.
    if (session.rememberedNotes.isNotEmpty) {
      ledger.restoreSessionNotes(
        session.rememberedNotes,
        covered: session.rememberedNotesCovered,
        paymentCode: id!.paymentCode,
      );
      // The merges those notes are reserved by, after the notes they name.
      ledger.restoreSessionMerges(session.rememberedMerges);
      ledger.restoreSessionLockDebits(session.rememberedLockDebitRows);
    }
    // Design Q3: the tip at the first run with merge records, fixed from then on.
    noteLegacyMergeOnLogin(session, ledger);
    ledger.restoreBodyScan(
      required: session.rememberedBodyProof,
      scanTo: session.rememberedBodyScanTo,
      leaves: session.rememberedBodyLeaves,
    );
    if (session.rememberedRestore) {
      ledger.resumeSavedRestore(
        birthHeight: session.rememberedBirthHeight,
        hasMined: session.rememberedHasMined,
        scanStart: session.rememberedRestoreScanStart,
      );
    }
    // A fork point a follow saved and no ledger applied: the saved rows above
    // it lose their heights now, not at the next follow (WH F-N35).
    ledger.applyPendingForkPoint();
    ledger.noteFileHeldChainBook(session.heldChainBook);
    if (ledger.savedBookNeedsReread) {
      // No follow is out before the unlock's first: the drop is done here.
      unawaited(ledger.dropChainFiguresForReread());
      _rememberLedger();
      session.rememberedReserve = null;
      // The shell paints before this write. The follow waits for it.
      _rereadDisk = session.persistDurable();
    }
    if (session.rememberedReserve != null) {
      reserve.installRemembered(ledger, session.rememberedReserve!);
    }
    _ownNodeCtrl.text = session.ownNodeUrl;
    await _applyOwnNode();
    if (!mounted) return;
    if (_needsPublicChoice()) {
      setState(() {
        _lockError = null;
        unlocked = true;
        _awaitingPublicChoice = true;
        _verifying = false;
      });
      return;
    }
    _armRememberedConsent();
    await _openWalletBody();
  }

  /// Spendable paints before sync chrome. Public reads start only after the
  /// remembered choice, and a local node does not dial a public host.
  Future<void> _openWalletBody() async {
    await _applyOwnNode();
    if (!mounted) return;
    if (!_v12Quiet) {
      // _finishUnlockSync paints the shell before its credit await.
      if (!mounted || id == null) return;
      await _finishUnlockSync();
    }
    if (!mounted) return;
    if (!debugPopulationOrder.contains('shell')) {
      debugPopulationOrder.add('shell');
    }
    setState(() {
      _lockError = null;
      unlocked = true;
      _verifying = false;
      _chromeReady = _v12Quiet;
    });
    try {
      if (demoActionsAllowed(book: ledger.bookMagic)) {
        var pay = ledger.currentDest(id!.address);
        if (ledger.spendableNanos(pay) <= BigInt.zero) {
          final minted = ledger.confirmRound(
            address: id!.address,
            pot: kBlockPotUnits,
            height: 1,
          );
          ledger.settleTo(ShearLedger.continuumConfirmations);
          _ingestTx(id!, minted);
        }
      }
    } catch (_) {}
    // Do not build a CTF transcript for every sealed row on unlock — that
    // froze Shearview when history was hundreds of bundled blocks.
    if (mounted && !unlocked) setState(() => unlocked = true);
    _syncJoinRoster();
    _aimVpn();
    if (!_v12Quiet && id != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !unlocked || id == null) return;
        debugPopulationOrder.add('chrome');
        setState(() => _chromeReady = true);
        final ident = id!;
        unawaited(() async {
          // The chrome frame is already scheduled. Accrual and history start
          // after this callback returns so the main screen paints first.
          await Future<void>.delayed(Duration.zero);
          if (!mounted || !unlocked) return;
          _startAccrualTick(immediate: true, thinFirst: true);
          try {
            await ledger.syncHistory(ident.address);
          } catch (_) {}
          if (!mounted || id == null) return;
          await _syncVaults(ident);
        }());
      });
    }
    if (_v12Quiet && !widget.newChain) _startAccrualTick(immediate: true);
    if (demoActionsAllowed(book: ledger.bookMagic)) {
      unawaited(_playDemoLive());
    }
  }

  bool _sidecarIbd() => sidecar.running && !sidecar.honest;

  /// Full credit sync only once a running local node has caught the seeker.
  /// The wallet's sealed height is not that node's tip. Connect Bare is not a
  /// local IBD, so its poll can still collate.
  bool _fullCreditNow({required bool wantFull}) {
    if (sidecar.committed == ClosureSendMode.connectBare) return wantFull;
    if (!sidecar.running || !sidecar.honest) return false;
    return localNodeMatchesSeeker(
      nodeHeight: sidecar.reportedHeight,
      ibd: sidecar.reportedIbd,
      seekerTip: sidecar.seekerTip,
    );
  }

  Future<void> _followCredits(
    ShearIdentity ident, {
    required bool full,
    bool chain = true,
    bool spendableFirst = false,
    void Function()? onCoins,
  }) async {
    await _awaitRereadDisk();
    await ledger.followOffUiNanos(
      restFrame: ident.address,
      paymentCode: ident.paymentCode,
      full: full,
      chain: chain,
      spendableFirst: spendableFirst,
      sessionPath: session.store.path,
      sessionPassword: session.password,
      sessionKey: session.fileKeyForWorker,
      onCoins: onCoins,
    );
  }

  void _onOpenedCoins() {
    final who = id;
    if (!mounted || who == null) return;
    if (ledger.spendableOwnedNanos(who.address, paymentCode: who.paymentCode) <= BigInt.zero) {
      return;
    }
    _spendableAwaiting = false;
    _spendSyncing = false;
    if (ledger.sealedHeight > 0) _bookCollated = true;
    if (!_openedPersistOnce) {
      _openedPersistOnce = true;
      _rememberLedger();
      unawaited(session.persist());
    }
    setState(() {});
  }

  /// Apply's poll, off the gesture zone. Widget tests run that zone under
  /// fake async, and Isolate.run entered there does not return. This waits
  /// out an in-flight tick, then polls balances while the local node is in
  /// IBD. Queuing [_onNodeTip] instead would only run the short verify walk.
  Future<void> _followBalancesAfterApply(ShearIdentity ident) async {
    final waitUntil = DateTime.now().add(const Duration(seconds: 20));
    while (_creditBusy && mounted && DateTime.now().isBefore(waitUntil)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    if (!mounted || !unlocked || _creditBusy) return;
    _creditBusy = true;
    try {
      await _followCredits(ident, full: _fullCreditNow(wantFull: false));
    } catch (_) {
    } finally {
      _creditBusy = false;
      if (_creditAgain && mounted && unlocked) _armCreditFollow();
    }
  }

  Future<void> _finishUnlockSync() async {
    final ident = id;
    if (ident == null) return;
    if (_creditBusy) {
      _creditAgain = true;
      if (mounted) setState(() => _verifying = false);
      return;
    }
    // Paint a responding shell before the credit await. The await is the
    // worker isolate. Sync chrome and block info stay down until it returns.
    _creditBusy = true;
    debugPopulationOrder.add('spendable');
    // No saved figure until this session's read from the selected source returns.
    _spendableAwaiting = true;
    _spendSyncing = true;
    if (_usesFlyclientTip) unawaited(_runFlyclientSample());
    debugPopulationOrder.add('shell');
    if (mounted) {
      setState(() {
        _lockError = null;
        unlocked = true;
        _verifying = false;
        _chromeReady = false;
      });
    }
    await Future<void>.delayed(Duration.zero);
    try {
      if (id == null) return;
      await _followCredits(
        id!,
        full: false,
        chain: true,
        spendableFirst: true,
        onCoins: _onOpenedCoins,
      );
      _rememberLedger();
    } catch (_) {
      // A thrown credit read is not an empty book. Leave the figure on "…".
      ledger.noteSpendableReadFailed();
    } finally {
      _creditBusy = false;
      _spendableAwaiting = false;
      _spendSyncing = false;
      final who = id;
      if (who != null &&
          ledger.sealedHeight > 0 &&
          !ledger.spendableReadFailed) {
        _bookCollated = true;
      }
      if (mounted) setState(() => _verifying = false);
      if (_creditAgain && mounted && unlocked) _armCreditFollow();
    }
    if (mounted && unlocked) unawaited(session.persist());
    if (!_hostAndroid && mounted && unlocked) unawaited(_paintContinuity());
  }

  bool _continuityBusy = false;

  /// Desktop continuity card. Phone wallets do not fetch or show it.
  /// Runs outside the tip timeout so a slow stats read cannot hold a new coin.
  Future<void> _paintContinuity() async {
    if (_continuityBusy || !mounted || _hostAndroid || _v12Quiet)
      return;
    _continuityBusy = true;
    try {
      final changed = await ledger.readContinuityFigures();
      if (changed && mounted) _requestShellPaint();
    } finally {
      _continuityBusy = false;
    }
  }

  Future<void> _onNodeTip(int height) async {
    final ident = id;
    if (!mounted || !unlocked || ident == null || _v12Quiet) return;
    if (height > ledger.sealedHeight) {
      ledger.noteLiveHeight(height);
      _lastPaintSealed = ledger.sealedHeight;
      _tipNoteKicks = 0;
      _requestShellPaint();
      // The new fee has to join Pending in this same height step.
      final kick = _kickNotesForTip();
      _debugTipKick = kick;
      unawaited(kick);
      return;
    }
    if (_creditBusy) {
      _creditAgain = true;
      return;
    }
    _creditBusy = true;
    try {
      await _followCredits(ident, full: false, chain: false);
      _openLocalReadPrefix();
      _rememberLedger();
      if (!mounted) return;
      final spendUnits = ledger.spendableNanos(ident.address);
      final pendingN = ledger.pendingTxs(ident.address).length;
      _lastPaintSealed = ledger.sealedHeight;
      _lastPaintSpendable = spendUnits;
      _lastPaintPending = pendingN;
      _requestShellPaint();
    } catch (_) {
    } finally {
      _creditBusy = false;
      if (_creditAgain && mounted && unlocked) _armCreditFollow();
    }
  }

  /// Run node opens proofs of blocks already read while IBD is still true.
  /// The walk is [openWhileCatchingUpOffUi], so the tick can paint first.
  void _openLocalReadPrefix() {
    final sync = ledger.pool?.sync;
    if (sync == null || sync.readBlocks.isEmpty) return;
    if (sidecar.committed == ClosureSendMode.connectBare) {
      unawaited(_openBareProofs());
      return;
    }
    if (sidecar.committed != ClosureSendMode.localNode &&
        sidecar.committed != ClosureSendMode.localNodeFull) {
      return;
    }
    sidecar.holdReadBlocks(
      sync.readBlocks,
      dest: sync.proofDest,
      readHeights: sync.readHeights,
      liveTip: ledger.pool?.liveTip ?? sync.sampledTip,
    );
    unawaited(_openSidecarProofs());
  }

  /// Connect Bare opens the new block off the UI isolate. The bar can paint
  /// the height while [verifySealedNote] runs.
  Future<void> _openBareProofs() async {
    await Future<void>.delayed(Duration.zero);
    if (_proofBusy) {
      _proofAgain = true;
      return;
    }
    _proofBusy = true;
    try {
      do {
        _proofAgain = false;
        final sync = ledger.pool?.sync;
        if (sync == null || sync.readBlocks.isEmpty) return;
        await sync.openConnectBareOffUi(
          blocks: sync.readBlocks,
          readHeights: sync.readHeights,
          liveTip: sync.sampledTip,
          dest: sync.proofDest,
        );
        _requestShellPaint();
      } while (_proofAgain && mounted);
    } catch (_) {
    } finally {
      _proofBusy = false;
    }
  }

  /// One proof walk at a time. A newer status line runs after this one, not
  /// piled on the UI isolate.
  Future<void> _openSidecarProofs() async {
    await Future<void>.delayed(Duration.zero);
    if (_proofBusy) {
      _proofAgain = true;
      return;
    }
    _proofBusy = true;
    try {
      do {
        _proofAgain = false;
        if (!sidecar.hasHeldBlocks) return;
        await sidecar.openWhileCatchingUpOffUi();
        _requestShellPaint();
      } while (_proofAgain && mounted && sidecar.hasHeldBlocks);
    } catch (_) {
    } finally {
      _proofBusy = false;
    }
  }

  void _startAccrualTick({bool immediate = false, bool thinFirst = false}) {
    _accrualTick?.cancel();
    final watchGen = ++_tipWatchGen;
    // Android has no local node. A loopback /events watch never connects and
    // is not the public book the fee wallet spends from.
    if (!_hostAndroid && !_v12Quiet) {
      unawaited(
        listenNodeTips(
          base: kLocalNodeRpc,
          cancelled: () => watchGen != _tipWatchGen || !mounted,
          onTip: (height) {
            unawaited(_onNodeTip(height));
          },
        ),
      );
    }
    // Owner GO by card (24 Nov 2026): Android and Connect bare hold the same
    // tip stream to the public node the user already consented to, and poll
    // about once a second only while it is down.
    _tipWatch?.close();
    _tipWatch = null;
    if (_usesFlyclientTip) {
      final pool = ledger.pool;
      final base = creditFollowReadBase(pool);
      if (pool != null && base.isNotEmpty) {
        unawaited(
          (_tipWatch = TipWatch(
            base: base,
            cancelled: () => watchGen != _tipWatchGen || !mounted,
            warned: pool.remoteWarningSeen,
            allowPublic: () => pool.publicConsent,
            readTip: () async {
              final json = await pool.stats().timeout(const Duration(seconds: 2));
              return (json['height'] as num?)?.toInt() ?? 0;
            },
            onTip: (height) {
              unawaited(_onNodeTip(height));
            },
          )).run(),
        );
      }
    }
    if (_v12Quiet) {
      _accrualTick = Timer.periodic(kWalletHotPoll, (_) {
        if (!mounted || !unlocked) return;
        setState(() {});
      });
      return;
    }
    Future<void> tick() async {
      if (!mounted || !unlocked) return;
      final ident = id;
      if (ident == null) return;
      // A frame runs before this poll's tip read and credit follow.
      if (mounted) setState(() {});
      await Future<void>.delayed(Duration.zero);
      if (!mounted || !unlocked || id == null) return;
      if (_usesFlyclientTip) unawaited(_runFlyclientSample());
      if (!_hostAndroid) unawaited(_paintContinuity());
      final now = DateTime.now();
      if (!immediate &&
          !walletShouldPoll(lastPoll: _lastPoll, now: now, hot: true)) {
        return;
      }
      immediate = false;
      _lastPoll = now;
      // Notes before the tip walk. A header read must not hold spendable.
      final notesDueFirst = notesCollateDue(
        openCollated: ledger.openCollated,
        readFailed: ledger.spendableReadFailed,
        notesLag: ledger.notesLagSpendable,
        notesBehindTip: ledger.notesBehindSealedTip,
      );
      var openedNotesThisTick = false;
      if (notesDueFirst && !_creditBusy) {
        openedNotesThisTick = true;
        thinFirst = false;
        _creditBusy = true;
        if (mounted) setState(() => _spendSyncing = true);
        try {
          await _followCredits(
            ident,
            full: false,
            spendableFirst: true,
            onCoins: _onOpenedCoins,
          );
          _rememberLedger();
          if (mounted) _requestShellPaint();
        } catch (_) {
          ledger.noteSpendableReadFailed();
        } finally {
          _creditBusy = false;
          _spendableAwaiting = false;
          if (_spendSyncing && mounted) setState(() => _spendSyncing = false);
          if (_creditAgain && mounted && unlocked) _armCreditFollow();
        }
      }
      if (!mounted || !unlocked || id == null) return;
      var tipMoved = false;
      await runTipAccrualTick(
        busy: _tipBusy,
        setBusy: (v) => _tipBusy = v,
        timeout: const Duration(seconds: 3),
        work: () async {
          final before = ledger.sealedHeight;
          try {
            await ledger
                .syncTip(proveChain: false)
                .timeout(const Duration(seconds: 4));
          } catch (_) {}
          tipMoved = ledger.sealedHeight != before;
          if (tipMoved && mounted) {
            _lastPaintSealed = ledger.sealedHeight;
            sidecar.seekerTip = ledger.pool?.liveTip ?? ledger.displayHeight;
            _requestShellPaint();
          }
          if (tipMoved || now.difference(_lastVault) >= kWalletVaultGap) {
            _lastVault = DateTime.now();
            _syncJoinRoster();
            await _syncVaults(ident);
          }
        },
      );
      // A signed relock goes on when a new block may have confirmed its coins.
      if (tipMoved && id != null) unawaited(_reserveRelockResume(id!));
      // The notes pull already ran at the height it saw. A tip that moved
      // during that read cleared the stamp, so this same tick pulls once more.
      // A quiet tip does not start a second follow.
      if (!mounted || !unlocked || id == null) return;
      if (openedNotesThisTick && !tipMoved) return;
      final thin = pendingReceiveThinPoll([
        ...ledger.pendingTxs(ident.address),
        ...ledger.ownerHistory(ident.address),
      ]);
      // History stays behind the desktop sidecar. The notes open does not.
      // A missed unlock read is retried on every platform, including Android.
      final notesDue = notesCollateDue(
        openCollated: ledger.openCollated,
        readFailed: ledger.spendableReadFailed,
        notesLag: ledger.notesLagSpendable,
        notesBehindTip: ledger.notesBehindSealedTip,
      );
      final full = thinFirst
          ? false
          : shouldFullSyncCredits(
              hasPendingReceive: thin,
              historyBehindTip: ledger.historyBehindTip,
              openCollatePending: notesDue,
              tipMovedWithoutLanding:
                  tipMoved && ledger.tipAdvancedWithoutLanding,
            );
      thinFirst = false;
      if (_creditBusy) {
        _creditAgain = true;
        return;
      }
      _creditBusy = true;
      if ((notesDue || full) && mounted) setState(() => _spendSyncing = true);
      try {
        await _followCredits(
          ident,
          full: _fullCreditNow(wantFull: full),
          spendableFirst: notesDue,
          onCoins: _onOpenedCoins,
        );
        _rememberLedger();
        final persistAt = DateTime.now();
        if (persistAt.difference(_lastPersist) >= const Duration(seconds: 15)) {
          _lastPersist = persistAt;
          unawaited(session.persist());
        }
        final spendUnits = ledger.spendableNanos(ident.address);
        final pendingN = ledger.pendingTxs(ident.address).length;
        final owedNanos = ledger.owedTowardPiNanos(
          ident.address,
          paymentCode: ident.paymentCode,
        );
        final dirty =
            ledger.sealedHeight != _lastPaintSealed ||
            spendUnits != _lastPaintSpendable ||
            pendingN != _lastPaintPending ||
            tipMoved ||
            owedNanos == null || owedNanos > BigInt.zero;
        sidecar.seekerTip = ledger.pool?.liveTip ?? ledger.displayHeight;
        _openLocalReadPrefix();
        if (sidecar.takeOverIfMatched()) {
          if (mounted) {
            _requestShellPaint();
            if (sidecar.localSyncNoticeDue(caughtTip: true))
              _showLocalNodeSynced();
          }
        }
        if (dirty && mounted) {
          _lastPaintSealed = ledger.sealedHeight;
          _lastPaintSpendable = spendUnits;
          _lastPaintPending = pendingN;
          _requestShellPaint();
        }
      } finally {
        _creditBusy = false;
        if (_spendSyncing && mounted) setState(() => _spendSyncing = false);
        if (_creditAgain && mounted && unlocked) _armCreditFollow();
      }
    }

    if (immediate) unawaited(tick());
    _accrualTick = Timer.periodic(kWalletHotPoll, (_) {
      unawaited(tick());
    });
  }

  /// Vortex opens the Reserve send. Read this wallet's own dest balances the
  /// moment the tab is chosen. SHE may have been paid in by someone else;
  /// a mining payout is not required. Same path on every platform.
  Future<void>? _vortexWarm;

  Future<void> _warmVortexBalance() async {
    final ident = id;
    if (!mounted ||
        ident == null ||
        !unlocked ||
        _v12Quiet ||
        ledger.pool == null) {
      return;
    }
    if (_vortexWarm != null) return;
    final run = () async {
      try {
        await _followCredits(ident, full: false);
        _rememberLedger();
      } catch (_) {}
      try {
        final pressure = await ledger.pool!.mempoolPressure();
        _mempoolDepth = (pressure['depth'] as num?)?.toInt() ?? _mempoolDepth;
      } catch (_) {}
      if (mounted) setState(() {});
    }();
    _vortexWarm = run;
    try {
      await run;
    } finally {
      if (identical(_vortexWarm, run)) _vortexWarm = null;
    }
  }

  /// Wallet pull is gone. A found block seals the miner pay; this wallet does not pull a pool balance.
  Future<void> _pollPull(ShearIdentity ident) async {
    assert(ident.paymentCode.isNotEmpty || ident.paymentCode.isEmpty);
    return;
  }

  @visibleForTesting
  Future<void> pollPullNow() async {
    final ident = id;
    if (ident == null || !unlocked) return;
    await _pollPull(ident);
  }

  Future<void> _playDemoLive() async {
    if (!demoActionsAllowed(book: ledger.bookMagic)) throw StateError('demo_book');
    final ident = id;
    if (ident == null) return;
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted || !unlocked) return;
    try {
      if (ledger.viewOnly) return;
      ledger.bindIdentity(ident);
      final pay = ledger.currentDest(
        ident.address,
        paymentCode: ident.paymentCode,
      );
      if (ledger.pendingTxs(ident.address).isEmpty &&
          ledger.spendableNanos(pay) > BigInt.from(25000000000)) {
        final peer = createIdentity();
        final to = destForLogin(
          peer.address,
          height: 1,
          viewKey: peer.viewKey,
        )!;
        final tx = await ledger.send(
          from: pay,
          to: to,
          nanos: BigInt.from(25000000000),
          local: true,
        );
        _ingestTx(ident, tx);
        _focusedTxId = tx.id;
        if (mounted) setState(() {});
      }
    } catch (_) {}
    await Future<void>.delayed(const Duration(seconds: 5));
    if (!mounted || !unlocked) return;
    if (ledger.pendingTxs(ident.address).isNotEmpty) {
      _findBlock();
    }
  }


  void _findBlock() {
    if (!demoActionsAllowed(book: ledger.bookMagic)) throw StateError('demo_book');
    final ident = id;
    if (ident == null || ledger.viewOnly) return;
    ledger.bindIdentity(ident);
    // Demo: the found block is the next one above the tip this book knows
    // (W18: the demo no longer reads a history-written per-dest map).
    final top = ledger.bookTip > ledger.sealedHeight ? ledger.bookTip : ledger.sealedHeight;
    final minted = ledger.confirmRound(
      address: ident.address,
      pot: kBlockPotUnits,
      height: top + 1,
    );
    _ingestTx(ident, minted);
    _ingestHistory();
    if (mounted) setState(() {});
  }

  void _ingestTx(ShearIdentity ident, ShearTx tx) {
    _cliById[tx.id] = tx;
  }

  void _ingestHistory() {
    final ident = id;
    if (ident == null) return;
    for (final t in ledger.shearviewTxs(ident.address)) {
      _ingestTx(ident, t);
    }
  }

  /// The memo lines the transcripts in [_cliText] carry: a sender's text,
  /// never drawn as a figure of the wallet's (FUX25-1).
  List<String> get _cliForeign => [
        for (final t in _cliById.values)
          if ((t.memoPlain ?? '').isNotEmpty) ctfMemoLine(t.memoPlain!),
      ];

  String get _cliText {
    final ident = id;
    final focus = _focusedTxId;
    if (ident != null && focus != null && _cliById.containsKey(focus)) {
      return shearviewTranscript(ledger, ident, _cliById[focus]!);
    }
    if (ident == null || _cliById.isEmpty) {
      return 'READY.\nWaiting for CTF conclusions…\nSend or confirm a transfer, or open a tx from Shearview.';
    }
    return _cliById.values.map((t) => shearviewTranscript(ledger, ident, t)).join('\n');
  }

  String get _exe {
    if (widget.launchExecutable != null) return widget.launchExecutable!;
    try {
      return Platform.resolvedExecutable;
    } catch (_) {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: kWalletReleaseName,
      // The wallet paints no corner ribbon on any network (C-1248): the chain is named by the
      // plain label in the corner of the page, and the framework's own ribbon is off.
      debugShowCheckedModeBanner: false,
      navigatorKey: _nav,
      scaffoldMessengerKey: _snack,
      theme: shearLightTheme(),
      darkTheme: shearDarkTheme(),
      themeMode: _themeMode,
      themeAnimationDuration: Duration.zero,
      home: Builder(
        builder: (ctx) {
          if (!unlocked) return _lockGate(ctx);
          if (widget.newChain) {
            // The open wallet's own changes draw this subtree again, not the app around it.
            return ListenableBuilder(
              listenable: _qrPulse,
              builder: (c, _) => _buildPart('shell', () => _qrHome(c)),
            );
          }
          if (_awaitingPublicChoice) return _publicNodeChoice(ctx);
          return _buildPart('shell', () => _shell(ctx));
        },
      ),
    );
  }

  // The wallet on the new chain (PL-9 B, PL-11 B). After login it joins the chain of the node it
  // would follow (the testnet once its genesis is pinned), opens the wallet from the seed and the
  // state sealed in the wallet file, and shows the new shell. Until a node answers it says so,
  // with a place to name one.
  QrOpenWallet? _qr;

  /// The Privacy VPN vortice's billing: one biller for this wallet, made once from the plan in
  /// the wallet file, so no second tab or rebuild can pay a second time; and it pays only while
  /// this process holds the wallet file's Privacy VPN lock, so no second window can either.
  QrVpnBiller? _vpnBiller;

  QrVpnBiller _privacyVpnBiller() => _vpnBiller ??= QrVpnBiller(
        plan: session.privacyVpnPlan == null ? QrVpnPlan.fresh(math.Random.secure(), DateTime.now()) : QrVpnPlan.fromJson(session.privacyVpnPlan),
        claim: () async {
          if (!await session.claimPrivacyVpn()) return null;
          final kept = session.privacyVpnPlan;
          return kept == null ? QrVpnPlan.fresh(math.Random.secure(), DateTime.now()) : QrVpnPlan.fromJson(kept);
        },
        // On disk before it counts: the field changes only once the write landed.
        save: (plan) => session.savePrivacyVpnPlan(plan.toJson()),
        release: session.releasePrivacyVpn,
        onDisk: () async {
          final kept = await session.privacyVpnPlanOnDisk(); // the payer's figures, read now
          return kept == null ? null : QrVpnPlan.fromJson(kept);
        },
        pay: _payPrivacyVpn,
        spendable: () => _qr?.controller.spendable,
        levy: kQrSendLevy,
        now: widget.privacyVpnNow,
      );

  /// Runs that billing while the wallet is open, whatever tab is showing; made by [_aimVpn] once
  /// the wallet has the vortice, ended with the app's state.
  QrVpnDriver? _vpnDriver;

  QrVpnDriver _privacyVpnDriver() => _vpnDriver ??= QrVpnDriver(
        biller: _privacyVpnBiller(),
        link: widget.privacyVpnLink,
        chain: _privacyVpnTxAt,
        lapsed: (tx) {
          final c = _qr?.controller;
          return c != null && (c.didNotGo(tx) || c.paymentOver(tx));
        },
        open: () => _qr?.controller.paymentOpen ?? true,
        holds: () {
          final c = _qr?.controller, now = c?.paymentHoldNow;
          return c == null || now == null ? null : (now: now, over: (hold, more) => c.paymentHoldOver(hold, more: more), fate: c.openingFate, paid: c.openingPaid);
        },
        saveCode: (code) async {
          session.privacyVpnCode = code;
          await session.persist();
        },
      );

  /// Whether this wallet has the Privacy VPN: added, and with the code this build ships ([_syncJoinRoster]).
  bool get _vpnAdded =>
      session.identity != null &&
      [...session.deployedVortices, ...vortices]
          .any((v) => v.id == kQrPrivacyVpnProgram && qrVorticeStillShipped(v.id, v.bundle, shipped: kQrWalletVortices));

  /// Whether a top-up the wallet was closed before it could hand in may still go ([qrVpnStillPays]).
  bool _privacyVpnStillPays(String tx) {
    final kept = session.privacyVpnPlan, plan = _vpnBiller?.plan ?? (kept == null ? null : QrVpnPlan.fromJson(kept));
    return plan != null && qrVpnStillPays(plan: plan, added: _vpnAdded, code: session.privacyVpnCode, tx: tx);
  }

  /// The billing follows the open wallet: whether it has the vortice, and its pairing code.
  /// Called when the wallet opens and on every build of the shell; it does nothing unless one of
  /// the two changed.
  void _aimVpn() {
    if (!widget.newChain || !unlocked) return;
    final added = _vpnAdded;
    if (!added && _vpnDriver == null) return;
    _privacyVpnDriver().aim(added: added, code: session.privacyVpnCode);
  }

  /// The block of the wallet's own chain that holds the transaction named [tx], and the tip read;
  /// null while the wallet is not at the tip.
  ({int tip, int? block})? _privacyVpnTxAt(String tx) {
    final c = _qr?.controller;
    if (c == null || c.phase != QrWalletPhase.atTip) return null;
    final ledger = c.sync.ledger;
    final want = qrHexBytes(tx);
    for (final l in ledger.landings.reversed) {
      if (l.digest != null && qrSameBytes(l.digest, want)) return (tip: ledger.height, block: l.height);
    }
    return (tip: ledger.height, block: null);
  }

  /// One top-up to the Privacy VPN node: a send from Spendable with the default levy. The payee
  /// note's opening goes to [beforeHandIn] once the send is proved and before it is handed in; what that
  /// answers is asked last of all (qrVpnPay).
  Future<void> _payPrivacyVpn(String payCode, BigInt amount, Future<void Function()?> Function(QrVpnOpening opening) beforeHandIn) async {
    final w = _qr;
    if (w == null) throw QrError('qr_send_not_at_tip');
    await qrVpnPay(
      controller: w.controller,
      book: w.network.book,
      prove: widget.qrProve ?? qrProve,
      payCode: payCode,
      amount: amount,
      beforeHandIn: beforeHandIn,
    );
  }
  bool _qrJoining = false;
  String? _qrJoinNote;

  // Whether a node was found, and the wallet is being opened on its chain.
  bool _qrOpening = false;
  final TextEditingController _qrNodeCtrl = TextEditingController();
  String? _qrChoice;
  bool _qrUserPicked = false;
  String? _qrSharesNote;
  String? _v13PayCached;
  String? _v13ClaimCached;

  /// The dropdown value: the user's pick, else the public node.
  String _qrShownChoice() {
    if (_qrUserPicked && _qrChoice != null) return _qrChoice!;
    return qrPublicNodeChoices().first;
  }

  /// The network a join probes with: its book and wallet port (a regtest chain's start comes later).
  QrNetwork get _qrProbe =>
      qrDefaultNetwork(regtestGenesisTimeMs: BigInt.zero);

  /// This machine's node (none on a phone: no node runs there), the named nodes.
  List<QrNodeAddress> _qrNodeList(QrNetwork net) => qrWalletNodes(
        net,
        ownMachine: !_hostAndroid,
        named: session.qrNodes,
        // On a public network (mainnet or the testnet) the wallet also asks Shear's public
        // Sentinel, so it follows the chain from first launch with no node typed in.
        seeds: qrIsPublicNetwork(net.name)
            ? [for (final host in qrPublicSentinelHosts) QrNodeAddress(host, qrPublicSentinelPort)]
            : const [],
      );

  Future<QrWalletSource> _qrConnect(QrNetwork net, QrNodeAddress a) async =>
      widget.qrConnect != null ? widget.qrConnect!(a) : QrWalletSession(await QrWalletLinkTransport.dial(a.host, a.port, book: net.book, handshake: qrPublicPickTimeout));

  /// Keeps the open wallet following while it is minimised (C-1175).
  late final FollowKeeper _followKeeper = FollowKeeper(phone: _hostAndroid);

  Future<void> _qrJoin() async {
    final ident = id;
    if (_qrJoining || _qr != null || ident == null) return;
    setState(() {
      _qrJoining = true;
      _qrOpening = false;
      _qrJoinNote = null;
    });
    try {
      await _qrJoinAs(ident);
    } catch (_) {
      // Once the wallet is open nothing here is a failed opening.
      if (_qr != null) rethrow;
      _qrJoining = false;
      if (mounted) setState(() => _qrJoinNote = kQrNotOpenedText);
    }
  }

  Future<void> _qrJoinAs(ShearIdentity ident) async {
    final probe = _qrProbe;
    final nodes = _qrNodeList(probe);
    final net = nodes.isEmpty ? null : await qrJoinNetwork(nodes, (a) => _qrConnect(probe, a));
    if (!mounted) return;
    if (net == null) {
      setState(() {
        _qrJoining = false;
        _qrJoinNote = nodes.isEmpty ? 'Connect to the Shear network.' : 'No node answers.';
      });
      return;
    }
    Future<void> keep(QrStateText state) async {
      session.qrStateText = state;
      await session.persist();
    }

    setState(() => _qrOpening = true);
    // Everything a saved wallet is checked for is done off the UI isolate; with a test's stand-in for the hash,
    // in place.
    final w = await (widget.qrHash == null ? qrOpenWalletOffUi : qrOpenWalletInPlace)(
      seed: ident.seedBytes,
      network: net,
      saved: session.qrStateText,
      nodes: () => _qrNodeList(net),
      connect: (a) => _qrConnect(net, a),
      save: (state) => keep(QrStateText.of(state)),
      saveText: keep,
      restored: session.rememberedRestore,
      hash: widget.qrHash ?? shearV3Native,
      // The app's own hash runs off the UI isolate; a test's stand-in is called in place.
      hashOff: widget.qrHash == null ? qrHashOffUi : null,
      // The wallet's keys are tried on each block's notes off the UI isolate too.
      openOff: widget.qrHash == null ? qrOpenNotesOffUi : null,
      // A frame can be drawn between two blocks of a range being read.
      breath: () => Future<void>.delayed(Duration.zero),
      nowMs: widget.qrNowMs,
      hold: true,
      // The app's own connect dials over the internet (P4): the internet's wait, not a test's.
      pickTimeout: widget.qrConnect == null ? qrPublicPickTimeout : null,
      prove: widget.qrProve ?? qrProve,
      outbox: session.qrOutbox,
      payable: _privacyVpnStillPays,
    );
    // Closed, or another wallet, while this one was opened.
    if (!mounted || !identical(id, ident)) {
      w.controller.dispose();
      _qrJoining = false;
      return;
    }
    // A wallet that had to read its chain again keeps the shares its file held where they can
    // be read ([qrStartLedger]); the box at the pool is still read again from its start, so
    // one that could not be read comes back (a share is taken once, by its commitment).
    if (w.startedAgain != null && w.startedAgain != 'qr_state_genesis') session.fluxPickup = null;
    w.controller.addListener(_onQrWallet);
    setState(() {
      _qr = w;
      _qrJoining = false;
    });
    w.controller.start();
    unawaited(_followKeeper.hold());
    _openPickup(w);
  }

  /// Moves at each change the open wallet tells of; the new chain's home is drawn again on it.
  /// More than one change before a frame is still one draw: the builder is marked once.
  final ValueNotifier<int> _qrPulse = ValueNotifier(0);

  /// Moves each second while Flux is live ([_aimPickup]); only the Flux page is drawn again on it.
  final ValueNotifier<int> _fluxPulse = ValueNotifier(0);

  void _onQrWallet() {
    _vpnDriver?.settle();
    if (mounted) _qrPulse.value += 1;
  }

  /// The open wallet picks its shares up from the pool by itself (Owner ruling C-1174).
  QrSharePickup? _qrPickup;

  /// And claims them by itself, once the user has said the wallet mined (Owner ruling C-1205).
  QrAutoClaim? _qrAutoClaim;

  void _openPickup(QrOpenWallet w) {
    _qrAutoClaim = QrAutoClaim(
      controller: w.controller,
      levy: kQrSendLevy,
      claim: () => w.controller.claim(fee: kQrSendLevy, book: w.network.book, prove: widget.qrProve ?? qrProve),
    );
    // The yes given on the first screen. It is kept; a no there does not undo an earlier yes,
    // which is switched off in Flux or Closure.
    if (_restoreHasMined && !session.fluxMined) {
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_setMined(true)));
    } else if (session.fluxMined && !session.fluxPoolAck) {
      // A wallet that mined, on a device that has not said yes to a pool (a restore from a
      // backup, C-1243): asked once now. A no turns the switch off, so it never says the
      // wallet asks a pool while it does not.
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_askPoolForMined()));
    }
    try {
      _qrPickup = QrSharePickup(
        keys: w.keys,
        import: w.controller.importMinedShares,
        // The shares and the place after them in one save: the place is the session's from the moment the state
        // with those shares is, and never before.
        importPage: (text, name, cursor) => w.controller.importMinedShares(text, withSave: () => session.fluxPickup = {'name': name, ...cursor.toJson()}),
        loadCursor: (name) => session.fluxPickup?['name'] == name ? QrPickupCursor.fromJson(session.fluxPickup) : null,
        saveCursor: (name, cursor) async {
          session.fluxPickup = {'name': name, ...cursor.toJson()};
          await session.persist();
        },
        fetch: widget.qrPickupFetch ?? qrPickupFetch,
      );
    } catch (_) {
      // No pickup key can be made on this device: the section's two buttons stay off.
      _qrPickup = null;
    }
    _aimPickup();
  }

  /// What the pickup asks follows the worker tag, the pool and the user's yes. Called on every
  /// build of the shell; it does nothing unless one of the three changed.
  void _aimPickup() {
    // No pool is asked for shares and nothing is claimed by itself unless the user said the
    // wallet mined, and accepted that a pool is a host off this device.
    final mined = session.fluxMined && session.fluxPoolAck;
    _qrPickup?.aim(
      workerTag: _fluxTag,
      poolAddress: qrEffectivePool(session.poolAddress, publicNetwork: _qrOnPublic),
      consent: mined,
    );
    _qrAutoClaim?.set(mined);
    // While the user looks at Flux with the answer yes, Flux is drawn again every second and the
    // pool is asked more often (Owner order C-1208c); anywhere else, the usual pace.
    final live = mined && widget.newChain && tab == kV13Tabs.indexOf(kMinerStatsTabLabel);
    _qrPickup?.pace(live ? kQrPickupEveryOnFlux : kQrPickupEvery);
    if (live && _fluxLive == null) {
      _fluxLive = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        _qrAutoClaim?.look();
        _fluxPulse.value += 1;
      });
    } else if (!live && _fluxLive != null) {
      _fluxLive!.cancel();
      _fluxLive = null;
    }
  }

  Timer? _fluxLive;

  /// The user's answer to "Has this wallet mined?". A yes asks the pool's own question first,
  /// once ([_askFluxPoolConsent]): the pool is a host off this device.
  Future<void> _askPoolForMined() async {
    final ctx = _nav.currentContext;
    if (ctx == null || !ctx.mounted || !session.fluxMined || session.fluxPoolAck) return;
    if (await _askFluxPoolConsent()) return;
    session.fluxMined = false;
    if (mounted) setState(() {});
    await _persistQuiet();
  }

  Future<void> _setMined(bool on) async {
    if (on && !await _askFluxPoolConsent()) return;
    session.fluxMined = on;
    if (mounted) setState(() {});
    await _persistQuiet();
  }

  Widget _minedSwitch(String key) => SwitchListTile(
        key: Key(key),
        contentPadding: EdgeInsets.zero,
        title: const SheText(kQrMinedPrompt),
        subtitle: const SheText(kQrMinedAbout),
        value: session.fluxMined,
        onChanged: (on) => unawaited(_setMined(on)),
      );

  Future<void> _qrAddNode() async {
    final shown = _qrShownChoice();
    final text = shown == kQrOwnNode ? _qrNodeCtrl.text.trim() : shown;
    final chosen = qrParseNode(text);
    if (chosen == null) {
      setState(() => _qrJoinNote = 'A node is host:port, for example node.example:${_qrProbe.walletPort}.');
      return;
    }
    session.qrNodes = [text, ...session.qrNodes.where((n) => n != text)];
    // The open wallet waits no longer for the node it was dialling.
    _qr?.controller.dialAnew(chosen);
    _qrNodeCtrl.clear();
    await _persistQuiet();
    if (_qr == null) await _qrJoin();
    if (mounted) setState(() {});
  }

  Widget _qrHome(BuildContext context) {
    final w = _qr;
    if (w != null) return _shell(context);
    if (_qrJoinNote == null && !_qrJoining) WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_qrJoin()));
    if (_qrJoining || _qrJoinNote == null) return ShearCoinLoader(key: const Key('qr-joining'), progress: null, title: _qrOpening ? 'Opening your wallet...' : 'Looking for a node...');
    return Scaffold(
      body: SafeArea(
        child: ListView(
          key: const Key('qr-join'),
          padding: const EdgeInsets.all(16),
          children: [
            SheText(_qrJoinNote!, key: const Key('qr-join-note')),
            const SizedBox(height: 12),
            ..._qrNodeRows(context),
            const SizedBox(height: 12),
            FilledButton(key: const Key('qr-join-again'), onPressed: () => unawaited(_qrJoin()), child: const SheText('Try again')),
          ],
        ),
      ),
    );
  }

  List<Widget> _qrNodeRows(BuildContext context) => [
        const SheText('Nodes', style: TextStyle(fontWeight: FontWeight.w700)),
        // In the open wallet the reason a node was not added is said here (the join screen says it above).
        if (_qr != null && _qrJoinNote != null) SheText(_qrJoinNote!, key: const Key('qr-node-note')),
        for (final n in session.qrNodes)
          Row(
            children: [
              Expanded(child: SheText(n)),
              IconButton(
                key: Key('qr-node-remove-$n'),
                tooltip: 'Remove',
                icon: const Icon(Icons.close),
                onPressed: () async {
                  session.qrNodes = session.qrNodes.where((x) => x != n).toList();
                  await _persistQuiet();
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        QrAddNodeFields(
          selection: _qrShownChoice(),
          ownNode: _qrNodeCtrl,
          onSelection: (value) => setState(() {
            _qrUserPicked = true;
            _qrChoice = value;
          }),
          onAdd: () => unawaited(_qrAddNode()),
        ),
      ];

  /// Unlock with biometrics. The password remains the shewall.bin key.
  /// Android seals it in the Keystore and asks with BiometricPrompt.
  Widget _biometricsSwitch(BuildContext context) => SwitchListTile(
        key: const Key('settings-biometrics'),
        contentPadding: EdgeInsets.zero,
        title: const SheText('Unlock with biometrics'),
        subtitle: SheText(
          _bioReady
              ? 'Password still encrypts shewall.bin. Biometrics only unlock this device.'
              : 'Not on this device: it cannot keep the password behind a biometric check.',
        ),
        value: session.biometricsEnabled && _bioReady && _bioStored,
        onChanged: !_bioReady
            ? null
            : (on) async {
                if (on) {
                  final sealed = await _sealBiometricsOn(context);
                  if (!sealed) {
                    session.biometricsEnabled = false;
                    if (mounted) setState(() {});
                    return;
                  }
                } else {
                  session.biometricsEnabled = false;
                  _bioStored = false;
                  await biometrics.forget();
                  await session.persist();
                }
                if (mounted) setState(() {});
              },
      );

  /// The wallet's own settings in the new shell's Closure: nodes, theme, biometrics, password.
  List<Widget> _qrSettings(BuildContext context) => [
        ..._qrNodeRows(context),
        const SizedBox(height: 16),
        SwitchListTile(
          key: const Key('qr-dark-mode'),
          contentPadding: EdgeInsets.zero,
          title: const SheText('Dark mode'),
          value: _themeMode == ThemeMode.dark,
          onChanged: (_) => _toggleTheme(),
        ),
        _biometricsSwitch(context),
        const SizedBox(height: 16),
        const SheText('Password', style: TextStyle(fontWeight: FontWeight.w700)),
        ShearPasswordField(key: const Key('qr-password-current'), controller: _pwCurrentCtrl, label: 'Current password'),
        ShearPasswordField(key: const Key('qr-password-new'), controller: _pwNewCtrl, label: 'New password'),
        ShearPasswordField(key: const Key('qr-password-confirm'), controller: _pwConfirmCtrl, label: 'Confirm new password'),
        if (_pwChangeError != null)
          SheText(_pwChangeError!, key: const Key('qr-password-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
        const SizedBox(height: 8),
        FilledButton(key: const Key('qr-password-change'), onPressed: () => unawaited(_changePassword()), child: const SheText('Change password')),
      ];

  Widget _publicNodeChoice(BuildContext context) {
    if (_localNodePending) {
      final running = sidecar.running;
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  SheText(
                    running ? 'Syncing the local node' : 'Local node',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  SheText(sidecar.progress, key: const Key('local-node-progress')),
                  if (!running) ...[
                    const SizedBox(height: 12),
                    const SheText(
                      'Spendable stays hidden until this node is synced. '
                      '$kLocalNodeIpCopy',
                    ),
                  ],
                  if (running && !sidecar.honest) ...[
                    const SizedBox(height: 12),
                    const SheText(
                      'Spendable appears when this node is synced. '
                      '$kLocalNodeIpCopy',
                      key: Key('local-node-sync-wait'),
                    ),
                  ],
                  const SizedBox(height: 16),
                  TextButton(
                    key: const Key('local-node-choose-other'),
                    onPressed: _backFromLocalChoice,
                    child: const SheText('Choose another way'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                const SheText(
                  'How should Continuum reach the book?',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                const SheText(
                  kPublicNodeEverySendCopy,
                  key: Key('public-node-choice-copy'),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('public-node-choice-accept'),
                  onPressed: _acceptPublicFromChoice,
                  child: const SheText(kUnprivateConfirmLabel),
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const Key('public-node-choice-own'),
                  controller: _ownNodeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Own node',
                    helperText:
                        'host:port or https://host:port. http is only for this machine, a private IP, or a .local name.',
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const Key('public-node-choice-own-save'),
                    onPressed: _saveOwnNode,
                    child: const SheText('Use this node'),
                  ),
                ),
                if (!_hostAndroid) ...[
                  const SizedBox(height: 8),
                  const SheText(
                    'Start local node',
                    key: Key('public-node-choice-local'),
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SheText(kLocalNodeIpCopy, key: Key('local-node-ip-copy')),
                  const SheText(
                    'Choose the existing P2P node, or the existing solo node.',
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: const Key('public-node-choice-p2p'),
                    onPressed: () =>
                        _chooseExistingLocalMode(ClosureSendMode.localNode),
                    child: const SheText('P2P node'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: const Key('public-node-choice-solo'),
                    onPressed: () =>
                        _chooseExistingLocalMode(ClosureSendMode.localNodeFull),
                    child: const SheText('Solo node'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _toggleTheme() {
    setState(() {
      _themeMode = _themeMode == ThemeMode.dark
          ? ThemeMode.light
          : ThemeMode.dark;
    });
    final dark = _themeMode == ThemeMode.dark;
    // The prefs file is written locked or not; the sealed copy only once the seal is open.
    unawaited(_themePrefs.writeDark(dark).catchError((Object _) {}));
    session.darkMode = dark;
    unawaited(session.persist());
  }

  /// A wallet that kept its theme only in its seal, from before the prefs file: once the seal
  /// is open, its choice is applied and saved to the file. The file, once there, is the choice.
  void _adoptSealedTheme() {
    if (session.needsUnlock || _themePrefs.readDark() != null) return;
    final dark = session.darkMode;
    if (mounted) {
      setState(() => _themeMode = dark ? ThemeMode.dark : ThemeMode.light);
    } else {
      _themeMode = dark ? ThemeMode.dark : ThemeMode.light;
    }
    if (session.identity != null) unawaited(_themePrefs.writeDark(dark).catchError((Object _) {}));
  }

  Widget _brandMark({double size = 40}) {
    return Image.asset(
      kShearLogoAsset,
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
    );
  }

  Widget _brandWordmark({double height = 22}) {
    return Image.asset(
      shearWordmarkAsset(
        _themeMode == ThemeMode.dark ? Brightness.dark : Brightness.light,
      ),
      height: height,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
    );
  }

  /// One circular mark + SHEAR letters (no second logo).
  Widget _brandLockup({required double mark, required double wordHeight}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _brandMark(size: mark),
        SizedBox(width: mark * 0.18),
        _brandWordmark(height: wordHeight),
      ],
    );
  }

  Widget _lockGate(BuildContext context) {
    if (_lockError == kViewOnlyGuiRefusal) {
      final theme = Theme.of(context);
      return Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SheText(
                kViewOnlyGuiRefusal,
                key: const Key('view-only-gui-refusal'),
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final first = session.needsPasswordSet;
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _brandLockup(mark: 88, wordHeight: 52),
                  ),
                  const SizedBox(height: 12),
                  SheText(
                    _qrOnTestnet ? 'shear testnet' : 'shear',
                    style: TextStyle(color: theme.colorScheme.onSurface),
                  ),
                  const SizedBox(height: 8),
                  if (first) ...[
                    SheText(
                      'SET A PASSWORD, ANON.',
                      key: const Key('lock-heading'),
                      style: TextStyle(color: theme.colorScheme.onSurface, fontSize: 18, fontWeight: FontWeight.w700),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    SheText(
                      'Back up shewall.bin. Keep the password apart from it.',
                      key: const Key('lock-backup-reminder'),
                      style: TextStyle(color: shearMutedOf(context), fontSize: 13),
                      textAlign: TextAlign.center,
                    ),
                  ] else
                    SheText(
                      'Enter the password that encrypts shewall.bin.',
                      style: TextStyle(color: theme.colorScheme.onSurface),
                      textAlign: TextAlign.center,
                    ),
                  // The prompt never touches the field's floating label.
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('lock-password'),
                    controller: unlockCtrl,
                    obscureText: !_showLockPw,
                    decoration: InputDecoration(
                      labelText: first ? 'New password' : 'Password',
                      suffixIcon: _passwordEye(
                        const Key('lock-password-eye'),
                        _showLockPw,
                        () => setState(() => _showLockPw = !_showLockPw),
                      ),
                    ),
                    onSubmitted: (_) {
                      if (first) {
                        _setPassword(unlockCtrl.text, confirmCtrl.text);
                      } else {
                        _unlock(unlockCtrl.text);
                      }
                    },
                  ),
                  if (first) ...[
                    TextField(
                      key: const Key('lock-confirm'),
                      controller: confirmCtrl,
                      obscureText: !_showConfirmPw,
                      decoration: InputDecoration(
                        labelText: 'Confirm password',
                        suffixIcon: _passwordEye(
                          const Key('lock-confirm-eye'),
                          _showConfirmPw,
                          () => setState(() => _showConfirmPw = !_showConfirmPw),
                        ),
                      ),
                      onSubmitted: (_) =>
                          _setPassword(unlockCtrl.text, confirmCtrl.text),
                    ),
                  ],
                  TextField(
                    key: const Key('restore-birth-height'),
                    controller: _birthHeightCtrl,
                    decoration: const InputDecoration(labelText: kRestoreBirthPrompt),
                  ),
                  CheckboxListTile(
                    key: const Key('restore-has-mined'),
                    contentPadding: EdgeInsets.zero,
                    value: _restoreHasMined,
                    onChanged: (v) => setState(() => _restoreHasMined = v ?? false),
                    title: SheText(widget.newChain ? kQrMinedPrompt : kRestoreMinedPrompt),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  if (_lockError != null) ...[
                    const SizedBox(height: 8),
                    SheText(
                      _lockError!,
                      key: const Key('lock-error'),
                      style: TextStyle(color: theme.colorScheme.error),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _lockBusy
                        ? null
                        : () {
                            if (first) {
                              _setPassword(unlockCtrl.text, confirmCtrl.text);
                            } else {
                              _unlock(unlockCtrl.text);
                            }
                          },
                    child: SheText(_lockBusy && !_importing
                        ? (first ? 'Setting the password...' : 'Checking...')
                        : (first ? 'Set password' : 'Unlock')),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: _lockBusy ? null : _importShewall,
                    child: const SheText('Import shewall.bin'),
                  ),
                  if (!first &&
                      _bioReady &&
                      (_bioStored || session.biometricsEnabled)) ...[
                    const SizedBox(height: 8),
                    OutlinedButton(
                      key: const Key('unlock-biometrics'),
                      onPressed: _lockBusy ? null : _unlockBiometric,
                      child: const SheText('Unlock with biometrics'),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _toggleTheme,
                    child: SheText(
                      _themeMode == ThemeMode.dark ? 'Light mode' : 'Dark mode',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _rereadFromChain() async {
    final ident = id;
    if (ident == null || !unlocked) return;
    // WH12-5: the drop runs first (after an in-place follow in flight), then
    // the emptied book goes to disk, then the full follow reads it from
    // block 1. Any other follow waits for that write, as at login.
    await ledger.rereadFromChain(
      save: () async {
        _rememberLedger();
        session.rememberedReserve = null;
        final disk = _rereadDisk = session.persistDurable();
        await disk;
        if (mounted) setState(() {});
      },
      follow: () => _followCredits(ident, full: true, chain: true),
    );
    _rememberLedger();
    session.rememberedReserve = null;
    await session.persistDurable();
    if (mounted) setState(() {});
  }

  void _rememberLedger() {
    final rev = ledger.sessionNoteRev;
    if (rev != _copiedSessionRev) {
      session.rememberedNotes = ledger.exportNotesForSession();
      _copiedSessionRev = rev;
    }
    session.rememberedDests = ledger.exportedDests();
    session.rememberedStealth = ledger.exportStealthDests();
    session.rememberedDestCount = ledger.destCount;
    session.rememberedDestIndex = ledger.destIndex;
    session.rememberedSealedHeight = ledger.savedRestoreTip;
    session.rememberedOpenedProofs = ledger.exportOpenedProofs();
    session.rememberedLockDebitRows = ledger.exportLockDebitRows();
    session.rememberedMerges = ledger.exportMergesForSession();
    session.rememberedNotesCovered = ledger.notesCovered;
    session.rememberedBodyProof = ledger.bodyProofRequired;
    session.rememberedBodyScanTo = ledger.bodyScanTo;
    if (ledger.restoreAnswers != null) {
      session.rememberedRestore = true;
      session.rememberedBirthHeight = ledger.restoreAnswers!.birthHeight;
      session.rememberedHasMined = ledger.restoreAnswers!.hasMined;
      if (ledger.hasRestoreScanStart) {
        session.rememberedRestoreScanStart = ledger.restoreScanStart;
      }
    }
    session.rememberedBodyLeaves = ledger.exportProvenLeaves();
    session.rememberedChainGenesis = ledger.chainGenesis;
    session.rememberedTxs = [
      for (final t in ledger.transactions)
        if (t.kind != 'sample') t.toJson(),
    ];
    final ident = id;
    final dest = ident == null ? null : _reserveDestOf(ident);
    if (dest != null) {
      final p = reserve.portal(dest);
      session.rememberedReserve = {
        'dest': dest,
        'staked': p.staked,
        'idle': p.idle,
        'joined': p.joined,
        'vote': p.vote,
        'voteEpoch': p.voteEpoch,
        'voteFees': p.voteFees,
      'voteSeqByLock': p.voteSeqExport(),
        // W4: the period the chain plan has due, or null; never an amount.
        // Y8: left out while the chain is unread (null means none due).
        if (vaultClaimRead(ledger, seed: hexToBytes(ident!.seedHex), dest: dest) case final read when read.known)
          'claimDue': read.plan?.period,
      };
    }
  }

  int get _continuumVaultNanos {
    if (ledger.blankFork || ledger.vaultSealBanner.isNotEmpty) return 0;
    return reserve.totalLockedNanos > 0
        ? reserve.totalLockedNanos
        : (ledger.vaultLockedNanos ?? 0);
  }

  int get _continuumExtraMintedNanos => reserve.mintBankNanos > 0
      ? reserve.mintBankNanos
      : (ledger.extraMintedNanos ?? 0);

  /// Android has no node. Desktop uses this only while Connect bare is the
  /// committed path. p2P Node and Full Node keep their own tip word.
  bool get _usesFlyclientTip =>
      !_v12Quiet &&
      (_hostAndroid || sidecar.committed == ClosureSendMode.connectBare);

  /// SYNCING while this wallet's coins are still opening. CONNECTED with the
  /// sealed height once that collation has finished. A quiet phone with no
  /// live tip stays "not connected". A book this device already saved keeps
  /// that word until a sample actually returns: the note re-read is not a
  /// new connection. Connect bare uses the Flyclient sample for that word.
  /// The note scan still paints spendable on its own.
  String _linkWord() {
    if (widget.newChain) return qrLinkWord(_qr?.controller.phase);
    if (_usesFlyclientTip) {
      final quietBook =
          (ledger.restoredBook || ledger.chainRereadActive) && // job31-quiet
          ledger.sealedHeight > 0 &&
          !_flyOk &&
          !_flyFailed;
      return connectBareLinkWord(
        sampling:
            !quietBook &&
            (_flySampling || (_spendSyncing && !_flyOk && !_flyFailed)),
        sampleOk: _flyOk,
        sampleFailed: _flyFailed && !_flyOk,
        sampleTip: _flyTip,
        noteTip: ledger.sealedHeight,
        sampleGenesis: _flyGenesis,
        noteGenesis: ledger.chainGenesis,
      );
    }
    if (_spendSyncing) return 'SYNCING';
    if (_bookCollated && ledger.sealedHeight > 0 && !_tipHud.ibd)
      return 'CONNECTED';
    if (_tipHud.live && !_tipHud.ibd) return 'CONNECTED';
    return 'not connected';
  }

  bool get _flyDisagree =>
      _flyOk &&
      flyclientTipDisagrees(
        sampleTip: _flyTip,
        noteTip: ledger.sealedHeight,
        sampleGenesis: _flyGenesis,
        noteGenesis: ledger.chainGenesis,
      );

  /// The new chain's live height (P2-3): the one the open wallet read at the node's tip, and
  /// null off the tip. The old chain's ledger never syncs on the new chain.
  int? get _qrLiveHeight {
    final c = _qr?.controller;
    return c != null && c.phase == QrWalletPhase.atTip ? c.sync.ledger.height : null;
  }

  String _barHeightText() {
    if (widget.newChain) {
      final read = _qrLiveHeight;
      if (_hostAndroid) return read == null ? 'height —' : 'height $read';
      return read == null ? 'block height: not read' : 'block height: height $read';
    }
    if (!_usesFlyclientTip) {
      if (_hostAndroid) {
        final sealed = ledger.sealedHeight;
        return sealed > 0 ? 'height $sealed' : 'height —';
      }
      return _tipHud.label;
    }
    if (_flyDisagree && _flyTip > 0) {
      return _hostAndroid
          ? 'height $_flyTip'
          : 'block height: tip disagree · $_flyTip';
    }
    if (_flyFailed) {
      if (_hostAndroid) {
        final sealed = ledger.sealedHeight;
        // A failed sample must not blank a height this device already saved.
        if (ledger.restoredBook && sealed > 0) return 'height $sealed';
        return 'height —';
      }
      return 'block height: sample failed';
    }
    if (_flyOk && _flyTip > 0) {
      return _hostAndroid ? 'height $_flyTip' : 'block height: height $_flyTip';
    }
    if (_hostAndroid) {
      final sealed = ledger.sealedHeight;
      return sealed > 0 ? 'height $sealed' : 'height —';
    }
    return _tipHud.label;
  }

  // A new-chain height is shown only at the tip, so it is never amber.
  bool get _heightAmber =>
      !widget.newChain &&
      (_usesFlyclientTip ? (_flyDisagree || _flyFailed || !_flyOk) : _tipHud.amber);

  /// Header sample beside the note scan. It never reads a dest balance.
  Future<void> _runFlyclientSample() async {
    if (_flyBusy || !mounted || !_usesFlyclientTip) return;
    final sync = ledger.pool?.sync;
    if (sync == null) return;
    _flyBusy = true;
    if (!_flyOk && !_flyFailed && mounted) {
      setState(() => _flySampling = true);
    }
    try {
      await sync.sampleFlyclient();
      if (!mounted) return;
      // A live genesis that is not the cached stub drops height 20 and seeks
      // that book's tip, including height 1.
      final liveGenesis = sync.flyclientGenesis ?? '';
      if (sync.flyclientOk && liveGenesis.isNotEmpty) {
        ledger.bindChainGenesis(liveGenesis);
      }
      final disagree =
          sync.flyclientOk &&
          flyclientTipDisagrees(
            sampleTip: sync.flyclientTip,
            noteTip: ledger.sealedHeight,
            sampleGenesis: sync.flyclientGenesis,
            noteGenesis: ledger.chainGenesis,
          );
      setState(() {
        _flySampling = false;
        _flyOk = sync.flyclientOk;
        _flyFailed = !sync.flyclientOk;
        _flyTip = sync.flyclientTip;
        _flyGenesis = sync.flyclientGenesis;
      });
      if (sync.flyclientOk && !disagree && sync.flyclientTip > 0) {
        final beforeTip = ledger.sealedHeight;
        if (sync.flyclientTip > ledger.sealedHeight) {
          ledger.noteLiveHeight(sync.flyclientTip);
        }
        if (ledger.sealedHeight > beforeTip) {
          _tipNoteKicks = 0;
          unawaited(_kickNotesForTip());
        }
        if (sync.flyclientTip > sidecar.seekerTip) {
          sidecar.seekerTip = sync.flyclientTip;
        }
        sidecar.adoptBookPin(
          genesis: sync.flyclientGenesis,
          magic: ledger.bookMagic,
          trustedTip: sync.flyclientTip,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _flySampling = false;
          _flyFailed = true;
          _flyOk = false;
        });
      }
    } finally {
      _flyBusy = false;
    }
  }

  /// Android keeps the logo, the link, and the sealed height. The mode chip
  /// and version stay on the wider desktop bar. Neither bar has a settings
  /// control: dark mode and every other setting are in Closure.
  PreferredSizeWidget _topBar(BuildContext context) {
    if (_hostAndroid) {
      final heightLabel = _barHeightText();
      final link = _linkWord();
      // W46 (FUX P3-3): a saved height is not a live one. The bar shows a
      // height only once a node answered in this process, as Closure does.
      final showHeight = _heightLive;
      final banner = Theme.of(context).appBarTheme.backgroundColor;
      return AppBar(
        key: const Key('android-top-banner'),
        automaticallyImplyLeading: false,
        backgroundColor: banner,
        foregroundColor: Theme.of(context).appBarTheme.foregroundColor,
        toolbarHeight: 56,
        titleSpacing: 8,
        title: Row(
          children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: _brandLockup(mark: 28, wordHeight: 16),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SheText(
                link,
                key: const Key('wallet-connected'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (showHeight)
              SheText(
                heightLabel,
                key: const Key('wallet-block-height'),
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: TextStyle(
                  fontSize: 13,
                  color: _heightAmber
                      ? const Color(0xFFE6A817)
                      : Theme.of(context).colorScheme.onSurface,
                ),
              ),
          ],
        ),
      );
    }
    return AppBar(
      automaticallyImplyLeading: false,
      toolbarHeight: 64,
      titleSpacing: 12,
      // C-1277: the last item of the bar (the FULL NODE badge, or the height) keeps the card
      // padding from the window's right edge; it never sits on the edge.
      actionsPadding: const EdgeInsets.only(right: 16),
      title: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          children: [
            _brandLockup(mark: 44, wordHeight: 32),
            const SizedBox(width: 10),
            SheText('$kWalletVersion  ${_barSymbol()}'),
            const SizedBox(width: 10),
            SheText(
              _linkWord(),
              key: const Key('wallet-connected'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
      actions: [
        // The toolbar lays actions out in an unbounded Row, so the FittedBox
        // needs its own width bound to scale down on a narrow window instead
        // of overflowing the bar.
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.55,
          ),
          child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            children: [
              if (_chromeReady)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SheText(
                    closureChipLabel(sidecar.committed),
                    key: Key(closureChipKey(sidecar.committed)),
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: sidecar.committed == ClosureSendMode.connectBare
                          ? const Color(0xFF5EEAD4)
                          : sidecar.committed == ClosureSendMode.localNode
                          ? const Color(0xFF00E5FF)
                          : const Color(0xFF39FF14),
                    ),
                  ),
                ),
              if (_verifying)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SheText('Verifying…', key: Key('unlock-verifying')),
                ),
              // V1 (CA P2-2, FUX P2-1): one rule for every height line on
              // every platform: the desktop bar, the Android bar and Closure
              // show a height only once it is live (_heightLive, W46).
              if (_heightLive)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InkWell(
                    onTap: demoActionsAllowed(book: ledger.bookMagic) ? _findBlock : null,
                    child: SheText(
                      _barHeightText(),
                      key: const Key('wallet-block-height'),
                      style: TextStyle(
                        fontSize: 12,
                        color: _heightAmber
                            ? const Color(0xFFE6A817)
                            : Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          ),
        ),
      ],
    );
  }

  /// C-705 frame probe: the time one part of a shell build takes, on
  /// [debugFollowStepSink] as `gui.build.<part>`. Unset in the product (one
  /// null check, no clock read, nothing reordered).
  T _buildPart<T>(String part, T Function() f) {
    final sink = debugFollowStepSink;
    if (sink == null) return f();
    final t0 = DateTime.now().microsecondsSinceEpoch;
    final out = f();
    sink('gui.build.$part', DateTime.now().microsecondsSinceEpoch - t0, const <String, Object?>{});
    return out;
  }

  /// C-705 probe, for lines that stay as written: a start stamp, 0 when the
  /// sink is unset (no clock read).
  int _partT0() => debugFollowStepSink == null ? 0 : DateTime.now().microsecondsSinceEpoch;

  /// Reports `gui.build.<part>` since [t0] and returns the next start stamp.
  int _partEnd(String part, int t0) {
    final sink = debugFollowStepSink;
    if (sink == null) return 0;
    final now = DateTime.now().microsecondsSinceEpoch;
    sink('gui.build.$part', now - t0, const <String, Object?>{});
    return DateTime.now().microsecondsSinceEpoch;
  }

  /// The wallet is on the public testnet: the open wallet's network, or before one is open the
  /// network a join would use.
  bool get _qrOnTestnet => (_qr?.network.name ?? _qrProbe.name) == qrPublicNetworkName('testnet');

  /// The wallet is on a public network (mainnet or the testnet), by the same rule.
  bool get _qrOnPublic => qrIsPublicNetwork(_qr?.network.name ?? _qrProbe.name);

  String _qrCornerLabel() => qrCornerLabel(_qr?.network.name);

  String _qrFollowLine() {
    final c = _qr?.controller;
    if (c == null) return 'Looking for a node.';
    final height = c.sync.ledger.height;
    // Asked in every state, also before the first dial of a wallet opened again.
    if (c.askPublicCheck) return c.publicCheckQuestion;
    // Said in every state: until the owner acts, this wallet is in no file.
    if (c.saveFault == kQrSaveMetOther) return qrSaveFaultNote(c).trim();
    switch (c.phase) {
      case QrWalletPhase.atTip:
        return 'Checked to block $height, the tip of ${c.node?.ownMachine == true ? 'the node on this machine' : 'the node followed'}.${qrSaveFaultNote(c)}';
      case QrWalletPhase.noNode:
        return c.lastFault == null ? 'No node answers.' : 'No node answers (${c.lastFault}).';
      case QrWalletPhase.syncing:
        return qrSyncingLine(c);
      case QrWalletPhase.starting:
        return 'Looking for a node.';
    }
  }

  bool _v13ShowQr = false;

  /// The wallet's she1 pay code in a box to copy from, then its QR, folded away until asked for.
  /// The code comes from the wallet's keys, so it is shown as soon as the wallet is open.
  List<Widget> _v13PaymentCode(BuildContext context) {
    final w = _qr;
    if (w == null) {
      return const [SheText('Checking the chain.', key: Key('qr-receive-loading'))];
    }
    String? code;
    try {
      code = _v13PayCached ??= qrEncodePayCode(qrMainPayCode(w.keys, addressIndex: 0));
    } catch (_) {
      code = null;
    }
    if (code == null) {
      return const [SheText('The pay code is not available on this device.', key: Key('qr-pay-code'))];
    }
    final shown = code;
    final theme = Theme.of(context);
    return [
      const SheText('Give this pay code to whoever pays you. Each payment to it is a new private note.'),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          border: Border.all(color: theme.colorScheme.outline),
          borderRadius: BorderRadius.circular(8),
        ),
        child: SelectableText(
          shown,
          key: const Key('qr-pay-code-box'),
          maxLines: 3,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
        ),
      ),
      const SizedBox(height: 4),
      SelectableText('Pay code ${qrPayCodeFingerprint(shown)}', key: const Key('qr-pay-code')),
      const SizedBox(height: 8),
      // Copy and the QR toggle side by side, under the code they act on.
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          QrPayCodeCopyButton(code: shown),
          OutlinedButton(
            key: const Key('qr-pay-code-qr-toggle'),
            onPressed: () => setState(() => _v13ShowQr = !_v13ShowQr),
            child: SheText(_v13ShowQr ? 'Hide QR code' : 'Show QR code'),
          ),
        ],
      ),
      AnimatedSize(
        key: const Key('qr-pay-code-qr-fold'),
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeInOut,
        alignment: Alignment.topCenter,
        child: !_v13ShowQr
            ? const SizedBox(width: double.infinity)
            : Padding(
                padding: const EdgeInsets.only(top: 8),
                // C-1273: the pay code as a loop of small QR codes a phone camera reads off a screen.
                child: Center(
                  child: ReceiveQrAnimated(
                    key: const Key('qr-pay-code-qr'),
                    code: shown,
                  ),
                ),
              ),
      ),
    ];
  }

  List<Widget> _v13ClaimTag() {
    final w = _qr;
    // The claim tag comes from the wallet's keys, so it is shown as soon as the wallet is open.
    if (w == null) {
      return const [SheText('Checking the chain.', key: Key('qr-mining-loading'))];
    }
    final tag = _v13ClaimCached ??= qrEncodeClaimTag(qrClaimKeyTag(qrClaimKeySecret(w.keys.sk)));
    return [
      const SheText('Give this claim tag to ShearK or a pool. Mined shares are claimed to this wallet with it.'),
      SelectableText(tag, key: const Key('qr-claim-tag-text')),
      const SizedBox(height: 8),
      QrClaimTagCopyButton(tag: tag),
    ];
  }

  Future<void> _qrPickShares() async {
    final w = _qr;
    if (w == null) return;
    try {
      final picked = await FilePicker.platform.pickFiles(withData: true);
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.single;
      final bytes = file.bytes;
      final text = bytes != null
          ? utf8.decode(bytes)
          : file.path == null
              ? null
              : await File(file.path!).readAsString();
      if (text == null) {
        _qrSharesNote = 'The mined shares file could not be read';
      } else {
        try {
          await w.controller.importMinedShares(text);
          _qrSharesNote = 'Mined shares imported';
        } on QrError {
          rethrow;
        } catch (_) {
          // They were read and are the wallet's; what failed is the save.
          _qrSharesNote = kQrSharesUnsavedText;
        }
      }
    } on QrError {
      _qrSharesNote = 'That file is not this wallet\'s mined shares';
    } catch (_) {
      _qrSharesNote = 'The mined shares file could not be read';
    }
    if (mounted) setState(() {});
  }

  String _barSymbol() {
    final symbols = widget.newChain ? kV13Symbols : kSymbols;
    final i = tab < 0 ? 0 : (tab >= symbols.length ? symbols.length - 1 : tab);
    return symbols[i];
  }

  /// My miner stats on the new chain: the pool's row for this wallet's worker tag (C-1159).
  Widget _v13MinerStats() => QrMinerStats(
        workerTag: _statsTag,
        poolAddress: qrEffectivePool(session.poolAddress, publicNetwork: _qrOnPublic),
        remoteConsent: session.fluxPoolAck,
        askRemoteConsent: _askFluxPoolConsent,
        fetch: widget.qrMinerStatsFetch ?? qrMinerStatsFetch,
      );

  Widget _minerStats(ShearIdentity ident, {bool shrinkWrap = false}) => MinerStatsTab(
        ledger: ledger,
        ident: ident,
        certificateHex: _miningCertHex(ledger, ident),
        remoteConsent: session.remoteWarningAck,
        askRemoteConsent: _askFluxRemoteConsent,
        poolAddress: session.poolAddress,
        shrinkWrap: shrinkWrap,
      );

  /// The worker tag Flux asks the pool under (C-1237): the one the user set, else the open
  /// wallet's own, made from its seed, so a new install or a restore has it with nothing to do.
  String get _fluxTag => qrEffectiveWorkerTag(set: session.fluxWorkerTag, own: _ownFluxTag);

  /// The tag the miner stats ask a pool under. A wallet that never mined and set no tag sends
  /// no tag to a pool: its own tag is there for every wallet, and the yes to a public node is
  /// not a yes to a pool.
  String get _statsTag => session.fluxMined || session.fluxWorkerTag.isNotEmpty ? _fluxTag : '';

  /// The unlocked wallet's own tag on its network, worked out once for that wallet and network
  /// (not on every frame: the hash reads the seed). Empty while no wallet is unlocked.
  String get _ownFluxTag {
    final ident = id;
    if (ident == null) return '';
    final network = _qr?.network.name ?? _qrProbe.name;
    if (!identical(_ownTagOf, ident) || _ownTagNetwork != network) {
      final seed = ident.seedBytes;
      try {
        _ownTag = qrSeedWorkerTag(seed, network: network);
      } finally {
        seed.fillRange(0, seed.length, 0);
      }
      _ownTagOf = ident;
      _ownTagNetwork = network;
    }
    return _ownTag;
  }

  ShearIdentity? _ownTagOf;
  String _ownTagNetwork = '';
  String _ownTag = '';

  /// A new worker tag: 24 random characters from the system's secure source. No wallet key, pay
  /// code or claim tag goes into it.
  Future<void> _newWorkerTag() => _setWorkerTag(v13RandomWorkerTag(math.Random.secure()));

  /// The tag the user set (a miner's existing tag, pasted); empty goes back to the wallet's own.
  /// The session says when it could not be saved; the section shows that.
  Future<void> _setWorkerTag(String tag) async {
    final before = session.fluxWorkerTag;
    session.fluxWorkerTag = tag;
    try {
      await session.persist();
    } catch (_) {
      session.fluxWorkerTag = before;
      rethrow;
    } finally {
      if (mounted) setState(() {});
    }
  }

  /// Cypher sits inside Flow (C-1106). Its symbol stays on the section.
  List<Widget> _flowSections(ShearIdentity ident) {
    final w = _qr;
    return [
      const SizedBox(height: 28),
      const SheText('Cypher  |ψ⟩', style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      QrPrivateCodesSection(
        keys: w?.keys,
        codes: w?.controller.sync.ledger.codes,
        tipHeight: w != null && w.controller.phase == QrWalletPhase.atTip ? w.controller.sync.ledger.height : null,
        onChanged: (codes) {
          if (w == null) return;
          unawaited(w.controller.codesChanged());
        },
      ),
    ];
  }

  /// Flux, its own tab on the new chain (Owner ruling C-1174): Claimable, Claim, Import mined
  /// shares, the claim tag, the worker tag, My miner stats.
  Widget _v13Flux(BuildContext context, ShearIdentity ident) => _card(_fluxSections(ident));

  List<Widget> _fluxSections(ShearIdentity ident) {
    final w = _qr;
    return [
      const SheText('Flux  Φ', style: TextStyle(fontWeight: FontWeight.w700)),
      const SheText('Claimable'),
      SheText(
        w == null ? kQrSpendableNoNode : qrClaimableFigure(w.controller),
        key: const Key('qr-claimable-flux'),
      ),
      const SizedBox(height: 8),
      if (w == null) ...[
        const Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(key: Key('qr-flux-claim'), onPressed: null, child: SheText('Claim')),
        ),
        const SheText(kQrClaimNotKnown, key: Key('qr-flux-claim-status')),
      ] else
        QrClaimPanel(controller: w.controller, book: w.network.book, prove: widget.qrProve ?? qrProve, phone: _hostAndroid, own: session.fluxMined && session.fluxPoolAck),
      const SizedBox(height: 4),
      SheText(kQrClaimRemark, key: const Key('flux-claim-remark'), style: TextStyle(color: shearMutedOf(context), fontSize: 12)),
      _minedSwitch('qr-flux-mined'),
      if (session.fluxMined && session.fluxPoolAck) const SheText(kQrMinedOnLine, key: Key('qr-flux-mined-on')),
      const SizedBox(height: 8),
      const SheText('Shares your miner wrote to a file can be brought in by hand.'),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: const Key('qr-import-shares'),
          onPressed: w == null ? null : () => unawaited(_qrPickShares()),
          child: const SheText('Import mined shares'),
        ),
      ),
      if (_qrSharesNote != null) SheText(_qrSharesNote!, key: const Key('qr-shares-note')),
      const SizedBox(height: 12),
      ..._v13ClaimTag(),
      const SizedBox(height: 16),
      QrPickupSection(pickup: _qrPickup),
      const SizedBox(height: 16),
      QrWorkerTagSection(
        tag: _fluxTag,
        ownTag: _ownFluxTag,
        onSet: _setWorkerTag,
        onNew: _newWorkerTag,
        onOwn: () => _setWorkerTag(''),
      ),
      const SizedBox(height: 8),
      widget.newChain ? _v13MinerStats() : _minerStats(ident, shrinkWrap: true),
    ];
  }

  Widget _shell(BuildContext context) {
    _aimPickup();
    _aimVpn();
    final ident = id;
    if (ident == null) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final barTabs = widget.newChain ? kV13Tabs : kTabs;
    final barSymbols = widget.newChain ? kV13Symbols : kSymbols;
    final barExplains = widget.newChain ? kV13Explains : kExplains;
    final pages = <Widget Function()>[
      () => _showBookLoading ? _bookLoading() : _continuum(context, ident),
      () => _flow(context, ident),
      if (widget.newChain)
        () => ListenableBuilder(
              listenable: _fluxPulse,
              builder: (c, _) => _v13Flux(c, ident),
            ),
      () => _vortex(context, ident),
      if (!widget.newChain)
        () => MinerStatsTab(
              ledger: ledger,
              ident: ident,
              certificateHex: _miningCertHex(ledger, ident),
              remoteConsent: session.remoteWarningAck,
              askRemoteConsent: _askFluxRemoteConsent,
              poolAddress: session.poolAddress,
            ),
      () => _shearview(context, ident),
      () => _closure(context, ident),
    ];
    final shown = tab.clamp(0, pages.length - 1).toInt();
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: _buildPart('topBar', () => _topBar(context)),
      body: Stack(
        children: [
          Positioned.fill(
            child: Image.asset(
              mistyHarbourAssetFor(Theme.of(context).brightness, MediaQuery.sizeOf(context)),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              excludeFromSemantics: true,
            ),
          ),
          Column(
            children: [
              if (!kIsWeb &&
                  Platform.isMacOS &&
                  isEphemeralMacosLaunchPath(_exe))
                MaterialBanner(
                  backgroundColor: Theme.of(
                    context,
                  ).bannerTheme.backgroundColor,
                  content: SheText(
                    macosMoveBody,
                    style: Theme.of(context).bannerTheme.contentTextStyle,
                  ),
                  actions: const [SizedBox.shrink()],
                ),
              if (widget.newChain)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SheText(_qrCornerLabel(), key: const Key('qr-corner'), style: Theme.of(context).textTheme.labelSmall),
                  ),
                ),
              Expanded(child: _buildPart('tab.${barTabs[shown]}', pages[shown])),
            ],
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: shown,
        onDestinationSelected: (i) {
          setState(() => tab = i);
          if (barTabs[i] == 'Vortex') unawaited(_warmVortexBalance());
        },
        destinations: [
          for (var i = 0; i < barTabs.length; i++)
            NavigationDestination(
              icon: Tooltip(
                message: barExplains[i],
                waitDuration: const Duration(milliseconds: 400),
                child: SheText(
                  barSymbols[i],
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              label: barTabs[i],
            ),
        ],
      ),
    );
  }

  /// Same walk the new-block path runs. Tests call this; the tip path calls it too.
  @visibleForTesting
  Future<void> populateHeldBlocksNow() => _openBareProofs();

  /// The indicator future returns immediately. Tip and credit sync keep running
  /// and publish on the shared paint timer.
  Future<void> _pullRefreshTipAndBalance() {
    final ident = id;
    if (ident == null || _v12Quiet || _pullBusy) {
      return Future<void>.value();
    }
    _pullBusy = true;
    unawaited(_finishPullRefresh(ident));
    return Future<void>.value();
  }

  Future<void> _finishPullRefresh(ShearIdentity ident) async {
    try {
      await _followCredits(
        ident,
        full: _fullCreditNow(wantFull: true),
      ).timeout(const Duration(seconds: 20));
      _rememberLedger();
      _requestShellPaint();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: SheText('Couldn’t refresh tip and balance.')),
        );
      }
    } finally {
      _pullBusy = false;
    }
  }

  Widget _card(List<Widget> kids) {
    return Builder(
      builder: (context) {
        final list = ListView(
          key: PageStorageKey<String>('tab-$tab'),
          controller: _tabScroll[tab],
          primary: false,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [_panel(context, kids)],
        );
        return _pullable(list);
      },
    );
  }

  Widget _pullable(Widget list) {
    final phone = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    if (!phone) return list;
    return RefreshIndicator(
      key: const Key('wallet-pull-refresh'),
      onRefresh: _pullRefreshTipAndBalance,
      child: list,
    );
  }

  /// [_card] with a long list of rows under its head: the same card and the same scroll, and
  /// only the rows on screen are built. The theme's card has no shadow and no margin, so the
  /// colour and the corners behind the rows are the whole of it ([_panel], shear_theme.dart).
  Widget _rowsCard(List<Widget> head, int count, Widget Function(int n) row) {
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        // What [_panel]'s card gives its children: ink to draw on, and the text colour.
        Widget onCard(Widget child) => Material(
              type: MaterialType.transparency,
              child: DefaultTextStyle.merge(style: TextStyle(color: theme.colorScheme.onSurface), child: child),
            );
        return _pullable(CustomScrollView(
          key: PageStorageKey<String>('tab-$tab'),
          controller: _tabScroll[tab],
          primary: false,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: DecoratedSliver(
                decoration: BoxDecoration(color: theme.cardColor, borderRadius: BorderRadius.circular(12)),
                sliver: SliverPadding(
                  padding: const EdgeInsets.all(16),
                  sliver: SliverList.builder(
                    itemCount: count + 1,
                    itemBuilder: (context, i) => onCard(
                      i == 0 ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: head) : row(i - 1),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ));
      },
    );
  }

  Future<void> _scanReceiveQr(BuildContext context) async {
    String? raw;
    try {
      if (widget.scanQr != null) {
        raw = await widget.scanQr!();
      } else {
        raw = await Navigator.of(context).push<String>(
          MaterialPageRoute(
            builder: (_) => ReceiveQrScanPage(pickImage: widget.pickQrImage),
          ),
        );
      }
    } on MissingPluginException {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: SheText('Scan failed — could not open image picker.'),
          ),
        );
      }
      return;
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SheText(
              scanQrUsesLiveCamera()
                  ? 'Camera failed: ${flowSendAdvisoryOf(e)}'
                  : 'Scan failed — could not open image picker.',
            ),
          ),
        );
      }
      return;
    }
    if (raw == null || raw.isEmpty) return;
    if (isUnpayableSsa1(raw)) {
      var shown = raw.trim();
      if (shown.startsWith('shear:')) shown = shown.substring(6).trim();
      if (shown.startsWith('shear1:')) shown = shown.substring(7).trim();
      flowTo.text = shown;
      _noteFlowTo(shown);
      if (mounted) setState(() {});
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: SheText(kErrShortSsa1)));
      }
      return;
    }
    final got = parseReceiveQr(raw);
    if (got == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: SheText('Not a Shear receive QR.')),
        );
      }
      return;
    }
    flowTo.text = got;
    _noteFlowTo(got);
    if (mounted) setState(() {});
  }

  String _flowPhaseLabel(SendProgress p) => flowPhaseLabel(p);

  void _watchFlowProgress(SendProgress progress) {
    progress.onChange = () {
      if (!mounted) return;
      setState(() => _flowProgressText = _flowPhaseLabel(progress));
    };
  }

  /// X14: why the last levy quote failed (not the gate's wait), shown on the line.
  String? _flowFeeFault;

  Future<void> _refreshFlowFee() async {
    final ident = id;
    final gen = ++_flowQuoteGen;
    // The typed amount is read straight into units.
    final typed = parseSheDecimalToNanos(flowAmt.text.trim());
    final amt = typed == null ? BigInt.zero : BigInt.parse(typed);
    final memo = flowMemo.text.trim().isNotEmpty;
    if (ident == null || amt <= BigInt.zero) {
      if (mounted && gen == _flowQuoteGen) {
        setState(() {
          _flowFeeQuote = null;
          _flowRecipientShe = null;
          _flowFeeFault = null;
        });
      }
      return;
    }
    final int units;
    final String? shown;
    try {
      units = await ledger.quoteSendLevyUnits(
        restFrame: ident.address,
        paymentCode: ident.paymentCode,
        nanos: amt,
        memo: memo,
      );
      shown = await ledger.quoteConfirmRecipientShe(
        restFrame: ident.address,
        paymentCode: ident.paymentCode,
        nanos: amt,
        memo: memo,
      );
    } catch (e) {
      // W6/W12: before a read reaches the tip nothing is planned, so no levy
      // quote exists; the line shows none (never a painted figure). The line
      // drops the last amount's quote on any fault, so no stale fee stays up.
      // W50/X14 (FUX P3-7, P3-9): only the gate's refusal is that wait; any
      // other fault is named on the line (scrubbed), never left as a quote
      // in progress and never thrown into the field's unawaited future.
      final gate = e is StateError && ledger.spendGateRefusal(amt) != null;
      if (mounted && gen == _flowQuoteGen) {
        setState(() {
          _flowFeeQuote = null;
          _flowRecipientShe = null;
          _flowFeeFault = gate ? null : shownFailure(e is StateError ? e.message : e);
        });
      }
      return;
    }
    if (!mounted || gen != _flowQuoteGen) return;
    setState(() {
      _flowFeeQuote = formatSheFromNanos(units);
      _flowRecipientShe = shown;
      _flowFeeFault = null;
    });
  }

  /// Send all (owner card 26 Nov): the line names what a send of all of
  /// Spendable pays after the fee, and a tap puts that exact amount in the
  /// field. It is planned again whenever the Spendable figure or the memo
  /// changes (a block, a send, a hold).
  Widget _sendAll(ShearIdentity ident) {
    final basis = '${ledger.spendableFigureNanos} ${flowMemo.text.trim().isNotEmpty}';
    if (basis != _sendAllBasis) {
      _sendAllBasis = basis;
      unawaited(Future<void>.microtask(() => _refreshSendAll(ident)));
    }
    final pay = _sendAllNanos;
    if (pay == null || ledger.viewOnly) return const SizedBox.shrink();
    return TextButton(
      key: const Key('flow-send-all'),
      onPressed: _flowSending
          ? null
          : () {
              setState(() => flowAmt.text = sheText(pay));
              unawaited(_refreshFlowFee());
            },
      child: SheText(sendAllLine(pay)),
    );
  }

  Future<void> _refreshSendAll(ShearIdentity ident) async {
    final gen = ++_sendAllGen;
    final was = _sendAllNanos;
    BigInt? pay;
    try {
      pay = (await ledger.sendAllQuote(
        ident.address,
        paymentCode: ident.paymentCode,
        memo: flowMemo.text.trim().isNotEmpty,
      ))?.payNanos;
    } catch (_) {
      // Not planned (the figure is not ready): no send-all line.
    }
    if (!mounted || gen != _sendAllGen) return;
    // A field still holding the last send-all amount takes the new one.
    final follow = was != null && was != pay && flowAmt.text.trim() == sheText(was);
    setState(() {
      _sendAllNanos = pay;
      if (follow) flowAmt.text = pay == null ? '' : sheText(pay);
    });
    if (follow) unawaited(_refreshFlowFee());
  }

  void _noteFlowTo(String raw) {
    final d = raw.trim();
    final warn = d.isNotEmpty && ledger.warnSpentDestPaste(d)
        ? 'This dest was already used in this wallet.'
        : null;
    if (warn != _spentDestWarn) {
      _spentDestWarn = warn;
    }
  }

  bool _flowReceiveSaving = false;
  bool _flowReceiveFailed = false;

  /// The receive dest is shown only once its key is in the session on disk
  /// (WH F-N40). Any failed write, a locked session included, shows none.
  Future<void> _makeReceiveDest(ShearIdentity ident) async {
    if (_flowReceiveSaving) return;
    _flowReceiveSaving = true;
    try {
      final d = await ledger.allocateReceiveDestDurable(ident.address, paymentCode: ident.paymentCode);
      if (mounted) {
        setState(() {
          _flowReceiveDest = d;
          _flowReceiveFailed = false;
        });
      }
    } catch (_) {
      // Not on disk: nothing is painted (CA R10-4, WH F-N46). The user retries
      // with New dest; a repaint does not start another write.
      if (mounted) setState(() => _flowReceiveFailed = true);
    } finally {
      _flowReceiveSaving = false;
    }
  }

  String _offerReceiveDest(ShearIdentity ident) {
    if (ledger.viewOnly) return 'Watch-only. This wallet cannot send.';
    final have = _flowReceiveDest;
    if (have != null) return have;
    if (_flowReceiveFailed) return 'Could not save a new dest. Tap New dest to try again.';
    unawaited(_makeReceiveDest(ident));
    return 'Saving a new dest…';
  }

  Future<void> _openSocial(String url) async {
    final uri = socialUri(url);
    if (uri == null) return;
    final opener = widget.openUrl;
    if (opener != null) {
      await opener(uri);
      return;
    }
    // External browser only: in-app tabs share cookies and send a referrer.
    await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    );
  }

  Widget _socialIcon(BuildContext context, String name, String url) {
    final IconData icon;
    switch (name) {
      case 'Discord':
        icon = Icons.forum;
        break;
      case 'Telegram':
        icon = Icons.send;
        break;
      default:
        icon = Icons.close;
    }
    return IconButton(
      tooltip: name,
      onPressed: () => _openSocial(url),
      icon: name == 'X'
          ? const SheText(
              'X',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            )
          : Icon(icon),
    );
  }

  Widget _neonText(String text, Color glow, {Key? key}) {
    return SheText(
      text,
      key: key,
      style: TextStyle(
        fontWeight: FontWeight.w800,
        color: glow,
        shadows: [
          Shadow(color: glow, blurRadius: 10),
          Shadow(color: glow.withOpacity(0.55), blurRadius: 18),
        ],
      ),
    );
  }

  String _shearviewTitle(String address, ShearTx t) {
    // W54: no count while the verified tip is below the saved one.
    final shown = ledger.shownConfirmations(t.height ?? 0);
    return shearviewListTitle(
      t,
      confs: shown ?? 0,
      outgoing: ledger.isOutgoingTx(address, t),
      depthPending: ledger.headerDepthPending,
      depthUnknown: shown == null,
    );
  }

  String _shearviewSubtitle(ShearTx t) {
    return shearviewListSubtitle(
      t,
      tipMs: ledger.tipTimestampMs,
      tipHeight: ledger.displayHeight,
      confs: ledger.confirmationsOf(t.height ?? 0),
    );
  }

  /// A row's subtitle. A row with a memo carries the sender's text in place
  /// of any figure of the wallet's ([shearviewSnippet]), so it is drawn as
  /// ForeignText.
  Widget _shearviewSubtitleLine(ShearTx t) {
    final line = t.kind == 'receive' && t.memo && openedMemos.contains(t.id) && t.memoPlain != null
        ? '${_shearviewSubtitle(t)}  memo: ${t.memoPlain}'
        : _shearviewSubtitle(t);
    return (t.memoPlain?.trim() ?? '').isEmpty ? SheText(line) : ForeignText(line);
  }

  List<Widget> _shearviewMemoAdvice(ShearIdentity ident, List<ShearTx> hist) {
    final unread = hist.where((t) {
      if (t.kind != 'receive') return false;
      if (!t.memo || t.memoPlain == null || t.memoPlain!.isEmpty) return false;
      if (ledger.isOutgoingTx(ident.address, t)) return false;
      return !openedMemos.contains(t.id);
    }).toList();
    if (unread.isEmpty) return const [];
    return [
      InkWell(
        key: const Key('shearview-new-memo'),
        onTap: () {
          if (!_newMemoExpanded) setState(() => _newMemoExpanded = true);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SheText(
              'you have a new memo',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: shearAccentOf(context),
              ),
            ),
            if (_newMemoExpanded) ...[
              const SizedBox(height: 6),
              for (final t in unread)
                ForeignText(t.memoPlain!, key: Key('shearview-memo-body-${t.id}')),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: const Key('shearview-memo-dismiss'),
                  onPressed: () {
                    setState(() {
                      for (final t in unread) {
                        openedMemos.add(t.id);
                      }
                      _newMemoExpanded = false;
                    });
                  },
                  child: const SheText('Dismiss'),
                ),
              ),
            ],
          ],
        ),
      ),
    ];
  }

  Widget _glowBanner(
    BuildContext context, {
    required Key key,
    required String text,
    bool bareFigures = false,
  }) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fill = dark ? const Color(0xFFE8F1F8) : const Color(0xFF0A1628);
    final glow = dark ? const Color(0xFF0088A8) : const Color(0xFF4FD8E8);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: SheText(
        text,
        key: key,
        bareFigures: bareFigures,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
          color: glow,
          shadows: [
            Shadow(color: glow, blurRadius: 10),
            Shadow(color: glow.withOpacity(0.5), blurRadius: 18),
          ],
        ),
      ),
    );
  }

  Widget _panel(BuildContext context, List<Widget> kids, {Key? key}) {
    final theme = Theme.of(context);
    return Card(
      key: key,
      color: theme.cardColor,
      surfaceTintColor: Colors.transparent,
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: theme.colorScheme.onSurface),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: kids,
            ),
          ),
        ),
      ),
    );
  }

  TableRow _continuumStatRow(
    BuildContext context,
    String label,
    String value, {
    Key? key,
  }) {
    final style = TextStyle(color: shearMutedOf(context), fontSize: 13);
    return TableRow(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 0),
          child: SheText(label, key: key, style: style),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 0),
          child: SheText(value, style: style, textAlign: TextAlign.right),
        ),
      ],
    );
  }

  /// Connect bare with no consent, or an own node that did not resolve.
  /// The figure is replaced. skipPoolSync widget tests keep the in-memory book.
  bool get _spendSourceBlocked {
    if (_v12Quiet) return false;
    if (sidecar.committed != ClosureSendMode.connectBare) return false;
    if (ownNodeSkipsPublicConsent(session.ownNodeUrl)) {
      return _ownNodeError != null || ledger.pool?.usesOwnNode != true;
    }
    return !session.publicNodeConsent;
  }

  /// Syncing until a read from the selected source succeeds. A blocked source
  /// names itself instead of painting 0 or a saved book.
  String _spendableFigureText(bool spendReady, BigInt spend) =>
      spendableFigureText(
        sourceBlocked: _spendSourceBlocked,
        ready: spendReady,
        spendNanos: spend,
      );

  /// One spinner. No step list. The bar stays so the shell is still responding.
  Widget _bookLoading() {
    final verify = ledger.headerVerifyLine;
    final stall = ledger.headerStallLine;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(key: Key('continuum-loading')),
          const SizedBox(height: 16),
          const SheText('Loading', key: Key('continuum-loading-label')),
          if (verify != null) ...[
            const SizedBox(height: 8),
            SheText(
              verify,
              key: const Key('header-verify-progress'),
              style: const TextStyle(fontSize: 13),
            ),
          ],
          if (stall != null) ...[
            const SizedBox(height: 8),
            SheText(
              stall,
              key: const Key('header-stall'),
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }

  Widget _continuum(BuildContext context, ShearIdentity ident) {
    // C-705 probe: each read is timed by [_partT0]/[_partEnd] around the
    // unchanged line (source-text tests pin these lines as written).
    var tPart = _partT0();
    final spend = ledger.spendableOwnedNanos(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    tPart = _partEnd('read.spendable', tPart);
    final spendReady =
        !_spendableAwaiting &&
        !_spendSourceBlocked &&
        ledger.spendableFigureReady(
          ident.address,
          paymentCode: ident.paymentCode,
        );
    tPart = _partEnd('read.figureReady', tPart);
    final spendText = ledger.viewOnly
        ? 'Watch-only'
        // A wallet with no usable source is not syncing, reread or not.
        : ledger.chainRereadActive && !_spendSourceBlocked
            ? kSpendableSyncing // job31-paint
            : _spendableFigureText(spendReady, spend);
    // WH17-2: the two lines are summed in exact units and cut from them.
    // CA-R22-1: no figure when a part had no known units.
    tPart = _partT0();
    final unconfirmed = ledger.unconfirmedIncomingSum(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    tPart = _partEnd('read.unconfirmed', tPart);
    final changePendingNanos = ledger.unminedChangeNanos(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    tPart = _partEnd('read.unminedChange', tPart);
    final anchoring = ledger.anchoringIncomingSum(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    tPart = _partEnd('read.anchoring', tPart);
    final pending = ledger.pendingTxs(ident.address);
    tPart = _partEnd('read.pendingTxs', tPart);
    final reserveDest = _reserveDestOf(ident);
    final inReserveNanos = reserveDest == null
        ? 0
        : reserve.portal(reserveDest).nanos;
    tPart = _partEnd('read.reservePortal', tPart);
    final path1 = ledger.path1Observation();
    _partEnd('read.path1', tPart);
    final fluxSec = (path1.targetIntervalMs / 1000).round();
    final observed = observedIntervalLabel(ledger.sealedMeanBlockMs);
    final integral = integralQCirculationLabel(ledger.circulatingNanos);
    final avgReward = avgBlockRewardLabel(
      potEmittedNanos: ledger.potEmittedNanos,
      hashBonusEmittedNanos: ledger.hashBonusEmittedNanos,
      height: ledger.emittedAtHeight ?? 0,
    );
    final resistance = resistanceBitsLabel(ledger.networkWorkBits);
    final tRows = _partT0();
    final pendingPane = <Widget>[
      SheText(
        'Pending',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      SheText(
        'Each pending transfer stays on this list. Tap a row to open it in Shearview. One vortex point turns yellow per confirmation; at ${ShearLedger.spendableConfirmations} confs a coin coming in shows Anchoring with the blocks left, and its row drops when the coin is Spendable. Hash rewards sit inside a found block, not as their own rows.',
        style: TextStyle(color: shearMutedOf(context), fontSize: 12),
      ),
      for (final t in pending)
        InkWell(
          key: ValueKey('pending-row-${t.id}'),
          onTap: () => _openPendingInShearview(t),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                ConfirmVortex(
                  key: Key('confirm-pie-${t.id}'),
                  filled: ledger.confirmationCountHidden(t.height ?? 0)
                      ? 0
                      : ledger.confirmationsOf(t.height ?? 0),
                  size: 28,
                  need: ShearLedger.continuumConfirmations,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (ledger.anchoringBlocksLeft(t.height ?? 0) case final left? when !ledger.isOutgoingTx(ident.address, t))
                        SheText(
                          anchoringRowText(t.units, left),
                          key: ValueKey('anchoring-row-${t.id}'),
                          style: const TextStyle(fontSize: 13),
                        )
                      else
                        SheText(
                          '${continuumPendingRemark(t, outgoing: ledger.isOutgoingTx(ident.address, t))}  ${sheTextOrUnknown(t.units)} SHE',
                          style: const TextStyle(fontSize: 13),
                        ),
                      SheText(
                        ledger.confirmationCountHidden(t.height ?? 0)
                            ? '${t.from} → ${t.to}'
                            : '${ledger.confirmationsOf(t.height ?? 0).clamp(0, ShearLedger.continuumConfirmations)}/${ShearLedger.continuumConfirmations} conf  ${t.from} → ${t.to}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: shearMutedOf(context),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
    _partEnd('rows.pending', tRows);
    final v13 = widget.newChain && _qr != null;
    final spendPane = <Widget>[
      if (v13) ...[
        SheText(
          qrSpendableFigure(_qr!.controller),
          key: const Key('qr-spendable'),
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: shearAccentOf(context),
          ),
        ),
        SheText(
          'Spendable',
          style: TextStyle(color: shearMutedOf(context)),
        ),
        if (qrAnchoringLine(_qr!.controller) case final line?) ...[
          SheText(line, key: const Key('qr-anchoring'), style: TextStyle(color: shearMutedOf(context), fontSize: 13)),
          SheText(kQrAnchoringHelp, key: const Key('qr-anchoring-help'), style: TextStyle(color: shearMutedOf(context), fontSize: 12)),
        ],
        if (qrPendingLine(_qr!.controller) case final line?)
          SheText(line, key: const Key('qr-pending'), style: TextStyle(color: shearMutedOf(context), fontSize: 13)),
        // A payment in waiting for its block (C-1275): its own line, part of no figure.
        QrIncomingWaitingLine(incoming: _qr!.controller.incomingWaiting),
        // Owner orders of 21 Dec 2026: what waits to be Spendable in an aligned table, each block
        // with its ring of confirmations and the exact blocks left (qr_waiting_table.dart).
        QrWaitingTable(controller: _qr!.controller),
        // The change of a transaction being sent or waiting for its block: no figure, the chain's
        // Pending takes it over in the round its block is read (qr_pending_change.dart).
        QrPendingChangeLine(handed: _qr!.controller.handedTxs),
        // Coins the wallet merges by itself: why Spendable went down with nothing sent.
        if (qrSelfMergeLine(_qr!.controller) case final line?)
          SheText(line, key: const Key('qr-self-merge'), style: TextStyle(color: shearMutedOf(context), fontSize: 13)),
        // Coins the wallet merges for a send or a lock the user asked for, what stopped that, or
        // that it has gone: the same line the Send form and Vortex show.
        if (qrCoinGoalLine(_qr!.controller) case final line?)
          SheText(line, key: const Key('qr-goal-merge'), style: TextStyle(color: shearMutedOf(context), fontSize: 13)),
        // What was not finished when the wallet was closed: it was not sent.
        QrUnfinishedLine(controller: _qr!.controller),
        SheText(_qrFollowLine(), key: const Key('qr-follow')),
        // Asked before the older blocks are read from a public node (Owner, 25 Dec 2026).
        if (_qr!.controller.askPublicCheck)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const Key('qr-ask-public-check'),
              onPressed: () => unawaited(_qr!.controller.allowPublicCheck()),
              child: const SheText(kQrAskPublicCheckButton),
            ),
          ),
      ] else if (widget.newChain) ...[
        // No node has answered yet: there is no figure, and nothing of the old chain's ledger is
        // shown in its place (Owner order, 21 Dec 2026).
        SheText(
          _qrJoinNote != null ? kQrSpendableNoNode : kQrSpendableSyncing,
          key: const Key('qr-spendable'),
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: shearAccentOf(context),
          ),
        ),
        SheText(
          'Spendable',
          style: TextStyle(color: shearMutedOf(context)),
        ),
      ] else ...[
        SheText(
          spendText,
          key: const Key('continuum-spendable'),
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: shearAccentOf(context),
          ),
        ),
        SheText(
          ledger.viewOnly ? 'Cannot send' : 'Spendable',
          style: TextStyle(color: shearMutedOf(context)),
        ),
      ],
      // The rows of the old chain's ledger, never on the new chain.
      if (!widget.newChain) ...[
        if (ledger.chainRereadActive && !_spendSourceBlocked)
          SheText(kChainRereadLine, key: const Key('chain-reread-line')),
        if (ledger.viewOnly)
          const SheText(kViewOnlySpendsNotice, key: Key('view-only-spends')),
        if (ledger.viewOnly && ledger.viewAudit != null)
          SheText(
            'Received visible  ${formatSheFromNanos(ledger.viewAudit!.receivedNanos.toInt())} SHE',
            key: const Key('view-audit-received'),
          ),
        if (!spendReady && ledger.spendableReadError.isNotEmpty)
          SheText(
            ledger.spendableReadError,
            key: const Key('continuum-spendable-error'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 13),
          ),
        // C-856: where the coins were read from, when that is not the whole
        // chain. A notice, not a failed read: it shows beside a ready figure too.
        if (ledger.coverageNotice.isNotEmpty)
          SheText(
            ledger.coverageNotice,
            key: const Key('continuum-coverage-notice'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 13),
          ),
        if (ledger.headerVerifyLine != null)
          SheText(
            ledger.headerVerifyLine!,
            key: const Key('header-verify-progress'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 13),
          ),
        if (ledger.headerStallLine != null)
          SheText(
            ledger.headerStallLine!,
            key: const Key('header-stall'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 13),
          ),
        // W24 (WH P3-1): no figure from the saved book before a read; the same
        // gate as Spendable.
        if (spendReady && unconfirmed.units > BigInt.zero)
          SheText(
            'Unconfirmed  ${formatSheSum(unconfirmed)} SHE',
            key: const Key('continuum-unconfirmed'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 13),
          ),
        // 9 confirmations, no anchor yet (owner card, 6 Dec 2026): the coins
        // here are on no other line, and the help says why they wait.
        if (spendReady && anchoring.units > BigInt.zero) ...[
          SheText(
            'Anchoring  ${formatSheSum(anchoring)} SHE',
            key: const Key('continuum-anchoring'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 13),
          ),
          SheText(
            kAnchoringHelp,
            key: const Key('continuum-anchoring-help'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 12),
          ),
        ],
        // Own change not yet mined: Pending, never Spendable, until it has a height. The old chain's
        // row; the new chain has its own line above (QrPendingChangeLine).
        if (spendReady && changePendingNanos > BigInt.zero)
          SheText(
            'Pending  ${formatSheNanos(changePendingNanos)} SHE',
            key: const Key('continuum-pending-change'),
            style: TextStyle(color: shearMutedOf(context), fontSize: 13),
          ),
        if (fundsNotCorrectlyShown(
          spendableNanos: spend,
          circulatingNanos: ledger.circulatingNanos,
        ))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SheText(
              kFundsNotCorrectlyShown,
              key: const Key('continuum-funds-not-shown'),
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ),
        if (inReserveNanos > 0) ...[
          const SizedBox(height: 8),
          TextButton(
            key: const Key('continuum-in-reserve'),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              alignment: Alignment.centerLeft,
            ),
            onPressed: () => setState(() => tab = kTabs.indexOf('Vortex')),
            child: SheText(
              'In Reserve  ${formatSheFromNanos(inReserveNanos)} SHE  ·  The Reserve',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          SheText(
            'Locked in The Reserve (Vortex). Not Continuum spendable.',
            style: TextStyle(color: shearMutedOf(context), fontSize: 12),
          ),
        ],
      ],
      if (!widget.newChain && spendReady && spend == 0 && pending.isEmpty) ...[
        const SizedBox(height: 8),
        SheText(
          'Sync a local node at 127.0.0.1:18332. Tip, blocks, and lands come from the node network. If that feed is missing, those fields stay empty. Pool HUD is not the chain. Spendable is coins with ${ShearLedger.spendableConfirmations} confirmations once an anchor holds them, up to 7 blocks later. Unconfirmed is coins still arriving. This book starts empty until your first landing.',
          key: const Key('continuum-empty-honesty'),
          style: TextStyle(color: shearMutedOf(context), fontSize: 12),
        ),
      ],
      // Owner ruling 21 Nov: Spendable first, then Pending, then the payment code.
      if (pending.isNotEmpty) ...[
        const SizedBox(height: 12),
        ...pendingPane,
      ],
      const SizedBox(height: 12),
      if (widget.newChain)
        ..._v13PaymentCode(context)
      else ...[
      SheText(
        'Receive ID',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      const SizedBox(height: 6),
      SelectableText(
        ident.paymentCodeFull,
        key: const Key('receive-she1-full'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('copy-id'),
        onPressed: () =>
            Clipboard.setData(ClipboardData(text: ident.paymentCodeFull)),
        child: const SheText('Copy ID'),
      ),
      const SizedBox(height: 12),
      SheText(
        'Receive QR',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      const SizedBox(height: 6),
      OutlinedButton(
        key: const Key('show-qr'),
        onPressed: () => setState(() => _showReceiveQr = !_showReceiveQr),
        child: SheText(_showReceiveQr ? 'Hide QR code' : 'Show QR code'),
      ),
      if (_showReceiveQr) ...[
        const SizedBox(height: 6),
        Center(
          child: ColoredBox(
            color: Colors.white,
            child: CustomPaint(
              key: const Key('receive-qr'),
              size: const Size(320, 320),
              painter: QrPainter(
                data: encodeReceiveQr(ident.paymentCodeFull),
                version: QrVersions.auto,
                gapless: true,
              ),
            ),
          ),
        ),
      ],
      const SizedBox(height: 12),
      SheText(
        'ssa1 dest — mining mailbox',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      const SizedBox(height: 6),
      // R01a D2: the mining login is the wallet's dedicated one-time mining
      // dest, never the home dest; ShearK sends its certificate (--mine-base)
      // until the chain has registered it.
      SelectableText(
        _buildPart('read.miningDest', () => ledger.miningDest(ident.address, paymentCode: ident.paymentCode)) ?? '',
        key: const Key('continuum-ssa1'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('copy-dest'),
        onPressed: () {
          final shown = ledger.miningDest(
                ident.address,
                paymentCode: ident.paymentCode,
              ) ??
              '';
          Clipboard.setData(ClipboardData(text: shown));
        },
        child: const SheText('Copy dest'),
      ),
      // N5: Copy certificate and Copy stats key are on the miner stats tab.
      const SizedBox(height: 6),
      SheText(
        'Copy dest copies the mailbox shown above. Stable mining login for ShearK / stratum. Copy once — you do not need to continually update your miner dest.',
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withOpacity(0.7),
        ),
      ),
      // ShearK refuses to run on phones (exit 86, Raskul's phone-mining
      // ruling): the phone wallet says so where the mining login is.
      if (_hostAndroid) ...[
        const SizedBox(height: 6),
        SheText(
          kPhoneMiningLine,
          key: const Key('continuum-phone-mining'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface.withOpacity(0.7),
          ),
        ),
      ],
      ],
    ];
    final statsPane = <Widget>[
      SheText(
        // r46e ME46e-1: no fixed pot figure here. The pot steps down each
        // epoch to a floor; the rows below show the figures the chain gives.
        'Block continuity',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      const SizedBox(height: 8),
      // C-1277: on the new chain every row is the open wallet's own live figure, or it is
      // left out (qr_continuity_rows.dart): the old chain's book never reads a block of it.
      if (widget.newChain)
        Table(
          columnWidths: const {0: FlexColumnWidth(1.3), 1: FlexColumnWidth(1)},
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          children: [
            for (final r in qrContinuityRowsOf(_qr?.controller))
              _continuumStatRow(context, r.label, r.value!, key: Key(r.key)),
          ],
        )
      else
      Table(
        columnWidths: const {0: FlexColumnWidth(1.3), 1: FlexColumnWidth(1)},
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          _continuumStatRow(context, 'Height', '${ledger.displayHeight}'),
          if (ledger.networkHashrate != null)
            _continuumStatRow(
              context,
              'Network rho',
              '${ledger.networkHashrate} R/s',
            ),
          _continuumStatRow(
            context,
            'Closure quantum',
            '${sheText(path1.quantumUnits)} SHE',
          ),
          _continuumStatRow(
            context,
            'Target flux',
            '${sheText(path1.quantumUnits)} SHE / $fluxSec s',
          ),
          if (observed.isNotEmpty)
            _continuumStatRow(context, 'Observed interval', observed),
          if (integral != '—')
            _continuumStatRow(
              context,
              'Integral Q',
              integral,
              key: const Key('continuum-integral-q'),
            ),
          _continuumStatRow(
            context,
            'Hash bonus',
            continuumHashBonusLabel(
              emittedNanos: _buildPart('read.hashBonus', () => ledger
                  .confirmedHashBonusNanos(
                    ident.address,
                    paymentCode: ident.paymentCode,
                  ))
                  .toInt(),
            ),
            key: const Key('continuum-hash-bonus'),
          ),
          if (avgReward != '—')
            _continuumStatRow(
              context,
              'Avg block reward',
              avgReward,
              key: const Key('continuum-avg-block-reward'),
            ),
          _continuumStatRow(
            context,
            'Reserve',
            '${formatSheFromNanos(_continuumVaultNanos)} SHE',
            key: const Key('continuum-vault'),
          ),
          _continuumStatRow(
            context,
            'Extra minted',
            '${formatSheFromNanos(_continuumExtraMintedNanos)} SHE',
            key: const Key('continuum-extra-minted'),
          ),
          if (resistance.isNotEmpty)
            _continuumStatRow(context, 'Resistance', resistance),
        ],
      ),
      if (spendableExceedsCirculating(
        spendableNanos: spend,
        circulatingNanos: ledger.circulatingNanos,
      ))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: SheText(
            kFundsNotCorrectlyShown,
            key: const Key('continuum-supply-banner'),
            style: TextStyle(
              color: Theme.of(context).colorScheme.error,
              fontSize: 13,
            ),
          ),
        ),
      const SizedBox(height: 12),
      Row(
        children: [
          _socialIcon(context, 'Discord', kDiscordUrl),
          _socialIcon(context, 'Telegram', kTelegramUrl),
          _socialIcon(context, 'X', kXUrl),
        ],
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= kContinuumSplitWidth;
        return ListView(
          controller: _tabScroll[0],
          primary: false,
          padding: const EdgeInsets.all(16),
          children: [
            if (ledger.blankFork || ledger.vaultSealBanner.isNotEmpty) ...[
              SheText(
                ledger.vaultSealBanner.isNotEmpty
                    ? ledger.vaultSealBanner
                    : 'This tip diverged before the Reserve vault seal. This fork has no Reserve vault.',
                key: const Key('continuum-vault-seal-banner'),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (wide && !_hostAndroid)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 2,
                      child: _panel(
                        context,
                        spendPane,
                        key: const Key('continuum-spend'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 1,
                      child: _panel(
                        context,
                        statsPane,
                        key: const Key('continuum-stats'),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              _panel(context, spendPane, key: const Key('continuum-spend')),
              if (!_hostAndroid) ...[
                const SizedBox(height: 12),
                _panel(context, statsPane, key: const Key('continuum-stats')),
              ],
            ],
          ],
        );
      },
    );
  }

  void _openPendingInShearview(ShearTx t) {
    setState(() {
      shearviewQuery.text = t.id;
      _focusedTxId = t.id;
      tab = kTabs.indexOf('Shearview');
      _shearviewRaw = false;
    });
  }

  /// Shearview rows for the current search, plus a pending row the search
  /// names when that transfer is not yet in the sealed landing list.
  List<ShearTx> _shearviewRows(String address) {
    final query = shearviewQuery.text;
    final hist = ledger.shearviewSearch(address, query);
    final have = hist.map((t) => t.id).toSet();
    final extra = ledger
        .pendingTxs(address)
        .where((t) => !have.contains(t.id) && shearviewMatches(t, query));
    return [...extra, ...hist];
  }

  /// History | Advanced / raw switch at the top of Shearview.
  Widget _shearviewModes(BuildContext context) {
    Widget mode(String label, bool raw, String key) => TextButton(
      key: Key(key),
      onPressed: _shearviewRaw == raw
          ? null
          : () => setState(() => _shearviewRaw = raw),
      child: SheText(
        label,
        style: TextStyle(
          fontWeight: _shearviewRaw == raw ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
    );
    return Wrap(
      children: [
        mode('History', false, 'shearview-mode-history'),
        mode('Advanced / raw', true, 'shearview-mode-raw'),
      ],
    );
  }

  Widget _shearview(BuildContext context, ShearIdentity ident) {
    if (_shearviewRaw) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: _shearviewModes(context),
          ),
          Expanded(child: _resistance(context)),
        ],
      );
    }
    if (widget.newChain) return _v13Shearview(context);
    final hist = _shearviewRows(ident.address);
    return _card([
      const SheText(
        'Shearview  S_{μν}',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      _shearviewModes(context),
      SheText(
        'Your transactions: height, from/to, date, amount, snippet. Tap a row for its Advanced / raw Tx detail. A block pot share is the parent. Hash bonuses paid in that block are children under it. The two amounts add.',
        style: TextStyle(color: shearMutedOf(context)),
      ),
      Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          TextButton(
            key: const Key('shearview-clear'),
            onPressed: () {
              shearviewQuery.clear();
              setState(() {});
            },
            child: const SheText('Clear'),
          ),
          Expanded(
            child: TextField(
              key: const Key('shearview-search'),
              controller: shearviewQuery,
              decoration: const InputDecoration(
                labelText: 'Search id, dest, kind, amount, height, memo',
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ],
      ),
      ..._shearviewMemoAdvice(ident, hist),
      if (hist.isEmpty)
        SheText(
          'No landings yet. A found block seals hash bonus and your pot share (after the pool fee) to this dest in that block. Spendable once an anchor holds them, after ${ShearLedger.spendableConfirmations} confirmations, up to 7 blocks later. Tap a row for its Advanced / raw Tx detail.',
          key: const Key('shearview-empty'),
          style: TextStyle(color: shearMutedOf(context)),
        ),
      for (final row in shearviewTree(hist))
        Padding(
          padding: EdgeInsets.only(left: row.child ? 28 : 0),
          child: ListTile(
            // dart format off
            key: Key(row.child ? 'shearview-hash-${row.tx.id}' : 'shearview-row-${row.tx.id}'),
            // dart format on
            dense: true,
            isThreeLine: !row.child,
            selected: row.tx.id == _focusedTxId,
            title: SheText(
              row.child
                  ? 'h=${row.tx.height ?? 0}  hashbonus  ${sheTextOrUnknown(row.tx.units)} SHE'
                  : _shearviewTitle(ident.address, row.tx),
            ),
            subtitle: row.child ? null : _shearviewSubtitleLine(row.tx),
            onTap: () async {
              final t = row.tx;
              if (row.child) {
                setState(() => _focusedTxId = t.id);
                return;
              }
              if (t.memo && t.memoPlain == null && t.memoCt != null) {
                final plain = await memoOpenOffUi(t.to, t.memoCt);
                ledger.applyMemoPlain(t.id, plain);
              }
              if (!mounted) return;
              setState(() {
                if (t.memo) {
                  openedMemos.add(t.id);
                  lastMemoPlain =
                      t.memoPlain ??
                      ledger
                          .ownerHistory(ident.address)
                          .cast<ShearTx?>()
                          .firstWhere((x) => x!.id == t.id, orElse: () => t)
                          ?.memoPlain;
                }
                _ingestTx(ident, t);
                _focusedTxId = t.id;
                _shearviewRaw = true;
              });
            },
          ),
        ),
    ]);
  }

  /// The new chain's Shearview History rows, newest first: built from what the ledger read from
  /// blocks, once for each block read or state gone back to (qr_history.dart).
  ///
  /// None while the chain is read again for the private codes and the wallet is not at the tip:
  /// until a node is reached the ledger still holds the rows of the old file, which may lack a
  /// landing, and during the reading it holds a part. The line in place of the list says why.
  List<QrHistoryRow> _v13HistoryRows() {
    final w = _qr;
    if (w == null) return const [];
    if (w.controller.readingAgain && w.controller.phase != QrWalletPhase.atTip) return const [];
    final sync = w.controller.sync;
    return _qrHistory.rows(sync.ledger, timeAt: sync.timeMsAt, waiting: _v13Waiting());
  }

  /// What the wallet handed in and a node took, not yet in a block (C-1269): the controller's
  /// own record of each hand-in, wallet memory that is not saved.
  List<QrHandedTx> _v13Waiting() => _qr?.controller.waitingTxs ?? const [];

  /// Payments in that wait for their block in the followed node's open mempool (C-1275): the
  /// controller's own memory, not saved, part of no figure.
  List<QrIncomingRow> _v13IncomingRows() => incomingWaitingRows(_qr?.controller.incomingWaiting ?? const []);

  /// Shearview on the new chain: the same History layout, fed from the new chain's ledger. A
  /// tap opens the row's Advanced / raw Tx detail.
  Widget _v13Shearview(BuildContext context) {
    final tip = _qr?.controller.sync.ledger.height ?? 0;
    final rows = _v13HistoryRows().where((r) => qrHistoryMatches(r, shearviewQuery.text)).toList();
    final incoming = _v13IncomingRows().where((r) => qrIncomingMatches(r, shearviewQuery.text)).toList();
    // Payments in waiting for their block (C-1275), on top: wallet memory, no figure.
    Widget waitingRow(int n) {
      final row = incoming[n];
      return ListTile(
        key: Key('shearview-incoming-row-$n'),
        dense: true,
        isThreeLine: true,
        selected: row.id == _qrFocusedRowId,
        title: SheText(qrIncomingTitle(row)),
        // A memo is the sender's text: drawn as ForeignText, never as a figure of the wallet's.
        subtitle: row.memo.isEmpty ? SheText(qrIncomingSubtitle(row)) : ForeignText(qrIncomingSubtitle(row)),
        onTap: () => setState(() {
          _qrFocusedRowId = row.id;
          _shearviewRaw = true;
        }),
      );
    }

    Widget landedRow(int n) {
      final row = rows[n];
      return ListTile(
        key: Key('shearview-history-row-$n'),
        dense: true,
        isThreeLine: true,
        selected: row.id == _qrFocusedRowId,
        title: SheText(qrHistoryTitle(row, tip: tip)),
        // A memo is the sender's text: drawn as ForeignText, never as a figure of the wallet's.
        subtitle: row.memo.isEmpty ? SheText(qrHistorySubtitle(row)) : ForeignText(qrHistorySubtitle(row)),
        onTap: () => setState(() {
          _qrFocusedRowId = row.id;
          _shearviewRaw = true;
        }),
      );
    }

    return _rowsCard([
      const SheText(
        'Shearview  S_{μν}',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      _shearviewModes(context),
      SheText(
        'Your transactions: height, from/to, date, amount, snippet. Tap a row for its Advanced / raw Tx detail.',
        style: TextStyle(color: shearMutedOf(context)),
      ),
      Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          TextButton(
            key: const Key('shearview-clear'),
            onPressed: () {
              shearviewQuery.clear();
              setState(() {});
            },
            child: const SheText('Clear'),
          ),
          Expanded(
            child: TextField(
              key: const Key('shearview-search'),
              controller: shearviewQuery,
              decoration: const InputDecoration(
                labelText: 'Search id, kind, amount, height, memo',
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ],
      ),
      if (rows.isEmpty && incoming.isEmpty)
        SheText(
          // While the chain is read again the list is empty because it is not read yet.
          _qr?.controller.readingAgain == true && _qr!.controller.phase != QrWalletPhase.atTip
              // The question itself, with its button, is on the home page.
              ? (_qr!.controller.askPublicCheck ? 'The older blocks are not checked yet: see the home page.' : _qrFollowLine())
              : 'No landings yet. A found block seals hash bonus and your pot share (after the pool fee) to this dest in that block. Spendable once an anchor holds them, after ${ShearLedger.spendableConfirmations} confirmations, up to 7 blocks later. Tap a row for its Advanced / raw Tx detail.',
          key: const Key('shearview-empty'),
          style: TextStyle(color: shearMutedOf(context)),
        ),
    ], incoming.length + rows.length, (n) => n < incoming.length ? waitingRow(n) : landedRow(n - incoming.length));
  }

  /// A pay code read from a QR code for the new chain's Send form, or null.
  Future<String?> _qrScanPayCode(BuildContext context) async {
    try {
      if (widget.scanQr != null) return await widget.scanQr!();
      return await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => ReceiveQrScanPage(pickImage: widget.pickQrImage)));
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: SheText('The QR code could not be read.')));
      }
      return null;
    }
  }

  /// Send & Receive on the new chain: the pay code to be paid at, and the Send form (C-1141).
  Widget _v13Flow(BuildContext context, ShearIdentity ident) {
    final w = _qr;
    return _card([
      const SheText('Send & Receive  J^μ', style: TextStyle(fontWeight: FontWeight.w700)),
      ..._v13PaymentCode(context),
      const SizedBox(height: 16),
      if (w != null)
        QrSendPanel(
          key: const Key('qr-send-panel'),
          controller: w.controller,
          book: w.network.book,
          prove: widget.qrProve ?? qrProve,
          scan: () => _qrScanPayCode(context),
          phone: _hostAndroid,
        ),
      ..._flowSections(ident),
    ]);
  }

  Widget _flow(BuildContext context, ShearIdentity ident) {
    if (widget.newChain) return _v13Flow(context, ident);
    return _card([
      SheText(
        widget.newChain ? 'Send & Receive  J^μ' : 'Flow  J^μ',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      if (widget.newChain) ...[
        ..._v13PaymentCode(context),
        const SizedBox(height: 12),
      ],
      SheText(
        'Pay she1, ssa1, or shear1. The book only records an ssa1 dest. Coins settle on destCommit after ${ShearLedger.spendableConfirmations} confirmations, and are spendable once an anchor holds them.',
      ),
      SelectableText(
        _buildPart('flow.receiveDest', () => _offerReceiveDest(ident)),
        key: const Key('flow-receive-dest'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('flow-new-dest'),
        onPressed: () => unawaited(_makeReceiveDest(ident)),
        child: const SheText('New dest'),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: flowTo,
        decoration: const InputDecoration(
          labelText: 'To (she1, ssa1, or shear1)',
        ),
        onChanged: (v) => setState(() => _noteFlowTo(v)),
      ),
      if (isUnpayableSsa1(flowTo.text)) ...[
        const SizedBox(height: 8),
        const SheText(kErrShortSsa1, key: Key('flow-short-ssa1')),
      ],
      if (_spentDestWarn != null) ...[
        const SizedBox(height: 8),
        SheText(_spentDestWarn!, key: const Key('spent-dest-warn')),
      ],
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('scan-qr'),
        onPressed: () => _scanReceiveQr(context),
        child: const SheText('Scan receive QR'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('flow-paste'),
        onPressed: () async {
          final data = await Clipboard.getData('text/plain');
          final raw = data?.text ?? '';
          if (isUnpayableSsa1(raw)) {
            var shown = raw.trim();
            if (shown.startsWith('shear:')) shown = shown.substring(6).trim();
            if (shown.startsWith('shear1:')) shown = shown.substring(7).trim();
            setState(() {
              flowTo.text = shown;
              _noteFlowTo(shown);
            });
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: SheText(kErrShortSsa1)));
            }
            return;
          }
          final next = applyReceiveQrTo(flowTo.text, raw);
          if (next == flowTo.text) {
            final copy = receiveQrFailCopy(raw);
            if (copy != null && context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: SheText(copy)));
            }
            return;
          }
          setState(() {
            flowTo.text = next;
            _noteFlowTo(next);
          });
        },
        child: const SheText('Paste receive code'),
      ),
      const SizedBox(height: 20),
      TextField(
        key: const Key('flow-amount'),
        controller: flowAmt,
        decoration: const InputDecoration(labelText: 'Amount SHE'),
        keyboardType: TextInputType.number,
        onChanged: (_) => _refreshFlowFee(),
      ),
      _buildPart('flow.sendAll', () => _sendAll(ident)),
      TextField(
        key: const Key('flow-memo'),
        controller: flowMemo,
        decoration: const InputDecoration(
          labelText: 'Memo (optional)',
          helperText: 'Up to $memoMaxBytes bytes. Every memo is sent at the same size.',
        ),
        // A memo travels in one fixed slot, so a longer one cannot be typed.
        inputFormatters: [
          TextInputFormatter.withFunction(
            (before, after) => utf8.encode(after.text).length <= memoMaxBytes ? after : before,
          ),
        ],
        onChanged: (_) => _refreshFlowFee(),
      ),
      SheText(
        flowFeeLine(_flowFeeQuote, fault: _flowFeeFault),
        key: const Key('flow-send-fee'),
      ),
      flowRecipientAmountLine(_flowRecipientShe),
      if (ledger.viewOnly) const ViewOnlyBanner(),
      if (_flowProgressText != null)
        SheText(_flowProgressText!, key: const Key('flow-send-progress')),
      FilledButton(
        key: const Key('flow-send'),
        onPressed: ledger.viewOnly || _flowSending || isUnpayableSsa1(flowTo.text)
            ? null
            : () async {
                if (!claimSingleSubmit(held: _flowSending)) return;
                if (sidecar.sendBlocked && !walletAtTip(_syncLabel)) {
                  setState(() {
                    _flowSendAdvisory = sidecar.sendBlockedCopy;
                    _flowSendOk = false;
                  });
                  return;
                }
                final nanosWire = parseSheDecimalToNanos(flowAmt.text.trim());
                final nanos = nanosWire == null ? BigInt.zero : BigInt.parse(nanosWire);
                if (flowAmt.text.trim().isNotEmpty && nanosWire == null) {
                  setState(() {
                    _flowSendAdvisory = kErrSendGeneric;
                    _flowSendOk = false;
                  });
                  return;
                }
                if (continuumPayable(flowTo.text)) {
                  final consent = await _flowPublicConsent(context);
                  if (!consent || !mounted) {
                    setState(() {
                      _flowSendAdvisory = kPublicIpWaitCopy;
                      _flowSendOk = false;
                    });
                    return;
                  }
                }
                final bare = sidecar.committed == ClosureSendMode.connectBare;
                final progress = SendProgress();
                _watchFlowProgress(progress);
                setState(() {
                  _flowSending = true;
                  _flowProgress = progress;
                  _flowProgressText = 'Selecting notes…';
                });
                try {
                  // Wallet-local only. Dismiss or Reject returns before the post.
                  final bool walletMayReplace;
                  if (session.rbfEverySend) {
                    walletMayReplace = true;
                  } else {
                    final choice = await askRbfForThisSend(context);
                    if (choice == null || !mounted) return;
                    walletMayReplace = choice;
                  }
                  final preview = await ledger.quoteSendSign(
                    restFrame: ident.address,
                    paymentCode: ident.paymentCode,
                    nanos: nanos,
                    to: flowTo.text,
                    walletMayReplace: walletMayReplace,
                  );
                  if (!mounted) return;
                  if (preview != null) {
                    final signed = await SendSignPage.open(context, preview);
                    if (!signed || !mounted) return;
                  }
                  final result = await submitContinuumSend(
                    ledger: ledger,
                    restFrame: ident.address,
                    paymentCode: ident.paymentCode,
                    startTo: _flowAcceptedTo,
                    enteredTo: flowTo.text,
                    nanos: nanos,
                    memo: flowMemo.text.trim().isEmpty
                        ? null
                        : flowMemo.text.trim(),
                    spendSeed: hexToBytes(ident.seedHex),
                    local: false,
                    allowPublicHttp: bare,
                    publicNode: _flowPostsToPublicNode(),
                    publicIpConsent:
                        _flowPostsToPublicNode() && _reserveUnprivateOk,
                    depth: _mempoolDepth,
                    progress: progress,
                  );
                  if (!mounted) return;
                  setState(() {
                    _flowSending = false;
                    _flowProgress = null;
                    _flowProgressText = null;
                    flowTo.text = result.to;
                    if (result.posted && result.tx != null) {
                      _flowAcceptedTo = result.to;
                      _ingestTx(ident, result.tx!);
                      _focusedTxId = result.tx!.id;
                      _flowSendAdvisory = 'sent';
                      _flowSendOk = true;
                    } else {
                      _flowSendAdvisory = result.remark.isEmpty
                          ? kErrSendGeneric
                          : result.remark;
                      _flowSendOk = false;
                    }
                  });
                } catch (e) {
                  if (!mounted) return;
                  setState(() {
                    _flowSending = false;
                    _flowProgress = null;
                    _flowProgressText = null;
                    _flowSendAdvisory = flowSendAdvisoryOf(e);
                    _flowSendOk = false;
                  });
                } finally {
                  if (mounted && _flowSending) {
                    setState(() {
                      _flowSending = false;
                      _flowProgress = null;
                      _flowProgressText = null;
                    });
                  }
                }
              },
        child: const SheText('Send'),
      ),
      if (_flowSending)
        TextButton(
          key: const Key('flow-send-cancel'),
          onPressed: () => _flowProgress?.cancel(),
          child: const SheText('Cancel'),
        ),
      OutlinedButton(
        key: const Key('flow-consolidate'),
        onPressed: _flowSending || ledger.viewOnly
            ? null
            : () async {
                if (!claimSingleSubmit(held: _flowSending)) return;
                final consent = await _flowPublicConsent(context);
                if (!consent || !mounted) {
                  setState(() {
                    _flowSendAdvisory = kPublicIpWaitCopy;
                    _flowSendOk = false;
                  });
                  return;
                }
                final who = id;
                if (who == null) return;
                final progress = SendProgress();
                _watchFlowProgress(progress);
                setState(() {
                  _flowSending = true;
                  _flowProgress = progress;
                  _flowProgressText = 'Selecting notes…';
                  _flowSendAdvisory = null;
                });
                try {
                  final busy = ledger.mergeBusy;
                  final rounds = await ledger.consolidateSpendableNotes(
                    restFrame: who.address,
                    paymentCode: who.paymentCode,
                    spendSeed: hexToBytes(who.seedHex),
                    progress: progress,
                    allowPublicHttp:
                        sidecar.committed == ClosureSendMode.connectBare,
                    publicNode: _flowPostsToPublicNode(),
                    publicIpConsent:
                        _flowPostsToPublicNode() && _reserveUnprivateOk,
                  );
                  if (!mounted) return;
                  final shown = consolidateOutcome(rounds: rounds, busy: busy, held: ledger.mergeSkippedHeld);
                  setState(() {
                    _flowSendAdvisory = shown.text;
                    _flowSendOk = shown.ok;
                  });
                } catch (e) {
                  if (!mounted) return;
                  setState(() {
                    _flowSendAdvisory = consolidateFailText(e, progress);
                    _flowSendOk = false;
                  });
                } finally {
                  if (mounted) {
                    setState(() {
                      _flowSending = false;
                      _flowProgress = null;
                      _flowProgressText = null;
                    });
                  }
                }
              },
        child: const SheText('Consolidate now'),
      ),
      if (_flowSendAdvisory != null) ...[
        const SizedBox(height: 8),
        _neonText(
          _flowSendAdvisory!,
          _flowSendOk ? const Color(0xFF00FF41) : const Color(0xFFFF3B3B),
          key: const Key('flow-send-advisory'),
        ),
      ],
      const SizedBox(height: 8),
      Builder(
        builder: (_) {
          // The levy does not depend on an amount, so an empty box shows it
          // too. It is the levy a one-coin send posts (C-708: its 3+1 body as
          // the chain weighs it), not the floor, which no send pays. Text the
          // parser refuses shows no figure, as the fee line does.
          final raw = flowAmt.text.trim();
          final typed = raw.isEmpty ? '0' : parseSheDecimalToNanos(raw);
          if (typed == null) {
            return const SheText(
              'Flow levy … Hash bonuses stay on the found block.',
              key: Key('flow-levy'),
            );
          }
          final L = estimateSendLevyUnits(inputs: 1);
          return SheText(
            'Flow levy ${formatSheFromNanos(L)} SHE. Hash bonuses stay on the found block.',
            key: const Key('flow-levy'),
          );
        },
      ),
      SheText(
        'Receive: she1 (silent pay), ssa1 dest, or shear1 identity. Chain dests are ssa1 only. Spendable is node-verified notes once an anchor holds them, after ${ShearLedger.spendableConfirmations} confirmations. Memo plaintext opens only with the stealth shared secret.',
      ),
      if (widget.newChain) ..._flowSections(ident),
    ]);
  }

  Widget _resistance(BuildContext context) {
    if (sidecar.showResistanceConsole) _pinNodeConsole();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? kCliDarkBg : kCliLightBg;
    final fg = dark ? kCliDarkFg : kCliLightFg;
    final ident = id;
    ShearTx? focused;
    if (ident != null && _focusedTxId != null) {
      for (final t in ledger.shearviewTxs(ident.address)) {
        if (t.id == _focusedTxId) {
          focused = t;
          break;
        }
      }
    }
    var header = focused == null
        ? ''
        : shearviewRawHeader(ledger, focused);
    if (widget.newChain) {
      final rows = _v13HistoryRows().where((r) => r.id == _qrFocusedRowId);
      header = rows.isEmpty ? '' : qrHistoryRawHeader(rows.first, tip: _qr?.controller.sync.ledger.height ?? 0);
      final waitingIn = _v13IncomingRows().where((r) => r.id == _qrFocusedRowId);
      if (rows.isEmpty && waitingIn.isNotEmpty) header = qrIncomingRawHeader(waitingIn.first);
    }
    return ColoredBox(
      key: const Key('resistance-cli'),
      color: bg,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: SheText(
                    'Advanced / raw  —  Tx detail',
                    style: TextStyle(
                      color: fg,
                      fontFamily: 'Courier',
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  key: const Key('resistance-start'),
                  onPressed: () => _resistanceStart(context),
                  child: SheText(
                    'Start',
                    style: TextStyle(color: fg, fontFamily: 'Courier'),
                  ),
                ),
                TextButton(
                  key: const Key('resistance-stop'),
                  onPressed: () => _resistanceStop(context),
                  child: SheText(
                    'Stop',
                    style: TextStyle(color: fg, fontFamily: 'Courier'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SheText(
              sidecar.progress.isEmpty
                  ? 'Start continues from the saved tip. Stop saves the current tip.'
                  : sidecar.progress,
              key: const Key('resistance-sync-height'),
              style: TextStyle(
                color: fg,
                fontFamily: 'Courier',
                fontSize: 12,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 8),
            if (header.isNotEmpty) ...[
              SelectableSheText(
                header,
                key: const Key('resistance-tx-header'),
                style: TextStyle(
                  color: fg,
                  fontFamily: 'Courier',
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 8),
            ],
            Expanded(
              flex: sidecar.showResistanceConsole ? 2 : 1,
              child: Container(
                color: bg,
                alignment: Alignment.topLeft,
                child: SingleChildScrollView(
                  controller: _rawScroll,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (header.isEmpty)
                        SelectableSheText(
                          _cliText,
                          foreign: _cliForeign,
                          style: TextStyle(
                            color: fg,
                            fontFamily: 'Courier',
                            fontSize: 12,
                            height: 1.35,
                          ),
                        )
                      else if (!widget.newChain) ...[
                        TextButton(
                          key: const Key('ctf-transcript-toggle'),
                          onPressed: () => setState(
                            () => _showCtfTranscript = !_showCtfTranscript,
                          ),
                          child: SheText(
                            _showCtfTranscript
                                ? 'Hide CTF transcript'
                                : 'CTF transcript',
                            style: TextStyle(
                              color: fg,
                              fontFamily: 'Courier',
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (_showCtfTranscript)
                          SelectableSheText(
                            _cliText,
                            foreign: _cliForeign,
                            style: TextStyle(
                              color: fg,
                              fontFamily: 'Courier',
                              fontSize: 12,
                              height: 1.35,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (sidecar.showResistanceConsole)
              Column(
                key: const Key('resistance-node-console'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SheText(
                    'Node output',
                    key: const Key('resistance-node-console-title'),
                    style: TextStyle(
                      color: fg,
                      fontFamily: 'Courier',
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(
                    key: const Key('resistance-node-console-scroll'),
                    height: 12 * 1.2 * 9,
                    child: SingleChildScrollView(
                      controller: _nodeConsoleScroll,
                      child: sidecar.log.isEmpty
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SheText(
                                  'Waiting for node output…',
                                  key: const Key(
                                    'resistance-node-console-empty',
                                  ),
                                  style: const TextStyle(
                                    fontFamily: 'Courier',
                                    fontSize: 12,
                                    height: 1.2,
                                  ),
                                ),
                                if (sidecar.progress.isNotEmpty)
                                  SheText(
                                    sidecar.progress,
                                    style: TextStyle(
                                      color: fg,
                                      fontFamily: 'Courier',
                                      fontSize: 12,
                                      height: 1.2,
                                    ),
                                  ),
                              ],
                            )
                          : SelectableText(
                              (sidecar.log.length > 80
                                      ? sidecar.log.sublist(
                                          sidecar.log.length - 80,
                                        )
                                      : sidecar.log)
                                  .join('\n'),
                              key: const Key('resistance-node-console-log'),
                              style: TextStyle(
                                color: fg,
                                fontFamily: 'Courier',
                                fontSize: 12,
                                height: 1.2,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  // C-705: asked at every Continuum build; the ledger keeps the derivation.
  String? _reserveDestOf(ShearIdentity ident) =>
      ledger.vaultDestOf(ident.address, ledger.viewSecret ?? ident.viewKey);

  /// P2-F (FUX r9, combined-1120 round 11): a Reserve stake claim is due when
  /// the chain plan names one, the same plan the CLI `reserve claim` posts
  /// from ([vaultClaimPlan]: a mined lock whose period has started and is not
  /// claimed yet, or a posted claim not mined yet). No node or pool answer
  /// carries a claimable figure, so the gate never reads one.
  VaultClaimPlan? _reserveClaimPlan(ShearIdentity ident, String dest) =>
      vaultClaimPlan(ledger, seed: hexToBytes(ident.seedHex), dest: dest);

  /// Lock rows this wallet already holds, so a thin vault map can replay
  /// this portal's principal instead of painting staked=0.
  List<Map<String, dynamic>> _reserveLockRows(String dest) =>
      reserveLockRowsOf(ledger, dest);

  String _txFeeAdvice(int amountNanos, {required String oneFeeTo, int? depth}) {
    final L = amountNanos == 0
        ? estimateSendLevyUnits(inputs: 1, outputs: 1, memo: false, depth: depth ?? _mempoolDepth)
        : builtLockFeeNanos();
    return 'Tx fee ${formatSheFromNanos(L)} SHE from Continuum spendable (mempool L now). One fee to $oneFeeTo.';
  }

  Future<int> _mempoolDepthNow() async {
    if (ledger.pool == null || _v12Quiet) return _mempoolDepth;
    try {
      final p = await ledger.pool!.mempoolPressure();
      _mempoolDepth = (p['depth'] as num?)?.toInt() ?? _mempoolDepth;
    } catch (_) {}
    return _mempoolDepth;
  }

  void _sayViewOnly(BuildContext context) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: SheText(kErrViewOnly)),
    );
  }

  Future<void> _reserveSend(BuildContext context, ShearIdentity ident, {int? lockSets}) async {
    if (ledger.viewOnly) {
      _sayViewOnly(context);
      return;
    }
    final dest = _reserveDestOf(ident);
    if (dest == null) return;
    // A lock is exactly one π leaf (ruling 25 Oct): the amount is fixed.
    final nanos = BigInt.from(kPiSheNanos);
    if (!unprivateAmountPermittedNanos(nanos)) return;
    final sets = lockSets ?? _reserveLockSetsAsked();
    if (sets < 1) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: SheText('Enter a whole multiple of π.')),
        );
      }
      return;
    }
    final depth = await _mempoolDepthNow();
    const lockNanos = kPiSheNanos;
    final lockL = builtLockFeeNanos();
    final need = nanos + BigInt.from(lockL) + BigInt.one;
    final painted = ledger.spendableOwnedNanos(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    if (painted < need) {
      final remark = lockFundingShortfall(
        LockFundingPlan(
          sources: const [],
          from: null,
          consolidate: false,
          haveNanos: painted,
          needNanos: need,
        ),
      );
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: SheText(remark)));
      }
      return;
    }
    final have = ledger.spendableOwnedNanos(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    final cap = reserveLockSetsCap(spendableNanos: have, depth: depth);
    final over = reserveLockSetsRemark(sets: sets, cap: cap);
    if (over != null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: SheText(over)));
      }
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('reserve-sign'),
        title: const SheText('Sign Reserve deposit'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SheText(
              sets == 1
                  ? 'Lock $kPiExactText SHE (one π) into The Reserve.\n'
                    'This spends Continuum and locks the coins in your portal until the epoch ends.'
                  : 'Lock $sets locks of $kPiExactText SHE into The Reserve.\n'
                    'Each lock is one π. This spends Continuum and locks the coins until the epoch ends.',
            ),
            const SizedBox(height: 8),
            SheText(
              _txFeeAdvice(
                lockNanos,
                oneFeeTo: 'add funds to the vault',
                depth: depth,
              ),
              key: const Key('reserve-lock-sign-levy'),
            ),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('reserve-sign-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('reserve-sign-accept'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const SheText('Sign'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    for (final count in reserveLockBatches(sets)) {
      for (var i = 0; i < count; i++) {
        final posted = await _reserveLockPosted(
          context,
          ident,
          dest: dest,
          nanos: nanos,
          levyUnits: builtLockFeeNanos(),
        );
        if (!posted || !mounted) return;
      }
    }
  }

  /// Lock full funds at epoch end (owner P1, 11 Dec): the matured vault
  /// leaves are withdrawn, then locked again from those withdrawn coins only
  /// (reserve_relock.dart). Spendable never funds these locks; the
  /// ordinary Lock ([_reserveSend]) is the one that spends Continuum.
  Future<void> _reserveEpochRelock(BuildContext context, ShearIdentity ident) async {
    if (ledger.viewOnly) {
      _sayViewOnly(context);
      return;
    }
    final dest = _reserveDestOf(ident);
    if (dest == null) return;
    void say(String text) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: SheText(text)));
    }
    // A relock already signed goes on; it is never signed twice.
    if (_relockRecordNow() != null) {
      await _reserveRelockResume(ident, context: context);
      return;
    }
    final matured = relockMaturedLeaves(ledger.pickableNotes, reserve.currentEpoch);
    if (matured < 1) {
      say(kRelockNoneMatured);
      return;
    }
    final lockFee = builtLockFeeNanos();
    // The sign figure counts π per leaf; an arrival stub only adds to it.
    final plan = planRelock(
      matured: matured,
      proceeds: List<BigInt>.filled(matured, BigInt.from(kPiSheNanos)),
      levyPerLock: lockFee,
    );
    if (plan.locks < 1) {
      say(relockNoCoverCopy(matured));
      return;
    }
    // Owner ruling (12 Dec): the withdraw fee is paid from Spendable. A book
    // that cannot pay the first withdraw's fee signs and keeps no relock.
    final firstWithdraw = relockFirstWithdrawNanos(ledger.pickableNotes, reserve.currentEpoch);
    bool feePayable() {
      try {
        if (withdrawFeePayableNow(ledger, firstWithdraw)) return true;
        say(kReserveWithdrawFeeShort);
      } on StateError catch (err) {
        say(shownFailure(err.message));
      }
      return false;
    }
    if (!feePayable()) return;
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('reserve-relock-sign'),
        title: const SheText(kRelockSignTitle),
        content: SheText(
          relockSignCopy(
            matured: matured,
            locks: plan.locks,
            withdrawFee: formatSheFromNanos(postedKindFee('withdraw', nanos: kPiSheNanos)),
            lockFee: formatSheFromNanos(lockFee),
          ),
          key: const Key('reserve-relock-sign-copy'),
        ),
        actions: [
          TextButton(
            key: const Key('reserve-relock-sign-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('reserve-relock-sign-accept'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const SheText('Sign'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final local = ledger.pool == null || _v12Quiet;
    final consent = await _ensurePublicIpConsent(context, local: local);
    if (!consent || !mounted) return;
    // Spendable may have moved while the dialog was open: asked again.
    if (!feePayable()) return;
    // The intent is on disk before anything posts.
    if (!_saveRelock(RelockRecord(epoch: reserve.currentEpoch, matured: matured))) {
      say(kRelockNotSaved);
      return;
    }
    await _reserveRelockResume(ident, context: context);
  }

  /// The one matured-withdraw post of the app: the Withdraw control and the
  /// relock's first step both post through it.
  Future<List<({ShearTx tx, Map<String, int> settled})>> _postMaturedWithdrawsOf(
    ShearIdentity ident, {
    required String dest,
    required String payout,
    required int nowMs,
    required bool local,
  }) async {
    final posted = await postMaturedWithdraws(
      ledger,
      reserve: reserve,
      dest: dest,
      payout: payout,
      nowMs: nowMs,
      spendSeed: hexToBytes(ident.seedHex),
      local: local,
      restFrame: ident.address,
      paymentCode: ident.paymentCode,
      publicIpConsent: _reservePostConsent(local: local),
    );
    return posted;
  }

  String get _relockDir => votePlanFolder(votePlanAppRoot(session.store.parent.path));

  RelockRecord? _relockRecordNow() {
    if (!_relockLoaded) {
      _relockLoaded = true;
      try {
        _relockRecord = loadRelockRecord(_relockDir);
      } catch (_) {}
    }
    return _relockRecord;
  }

  bool _saveRelock(RelockRecord record) {
    _relockRecord = record;
    _relockLoaded = true;
    try {
      saveRelockRecord(_relockDir, record);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _clearRelock() {
    _relockRecord = null;
    _relockLoaded = true;
    try {
      clearRelockRecord(_relockDir);
    } catch (_) {}
  }

  RelockView _relockView(RelockRecord record) => relockViewOf(
        record,
        ledger.notes,
        usable: ledger.usableNote,
        maturedNow: relockMaturedLeaves(ledger.pickableNotes, reserve.currentEpoch),
      );

  /// The next step of a signed relock. With no [context] (a new block) it
  /// asks nothing and posts only on a consent already given.
  Future<void> _reserveRelockResume(ShearIdentity ident, {BuildContext? context}) async {
    final auto = context == null;
    if (_relockBusy || ledger.viewOnly) return;
    final record = _relockRecordNow();
    if (record == null) return;
    final dest = _reserveDestOf(ident);
    if (dest == null || dest.isEmpty) return;
    final local = ledger.pool == null || _v12Quiet;
    if (auto && !_reservePostConsent(local: local)) return;
    void say(String text) {
      final ctx = context ?? _nav.currentContext;
      if (ctx == null || !ctx.mounted) return;
      ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: SheText(text)));
    }
    _relockBusy = true;
    try {
      var view = _relockView(record);
      if (view.next == RelockStep.withdraw) {
        final posted = await _postMaturedWithdrawsOf(
          ident,
          dest: dest,
          payout: ledger.currentDest(ident.address, paymentCode: ident.paymentCode),
          nowMs: DateTime.now().millisecondsSinceEpoch,
          local: local,
        );
        if (posted.isEmpty) {
          if (!auto) {
            say(reservePostWaitCopy(
              remark: ledger.reserveRemark,
              waitMs: ledger.reserveWaitMs,
              action: 'Withdraw',
            ));
          }
          return;
        }
        for (final one in posted) {
          record.notePayout(
            ledger.notes,
            one.tx.id,
            principal: one.settled['principal'] ?? 0,
            payout: one.settled['payout'] ?? 0,
          );
        }
        _saveRelock(record);
        say('Withdraw submitted — tx ${posted.last.tx.id}. $kRelockLockLater');
        return;
      }
      // Each lock takes only the relock's own coins; the change of one may
      // fund the next once it is confirmed.
      var tries = record.matured;
      while (view.next == RelockStep.lock && tries > 0 && mounted) {
        tries -= 1;
        final result = await postRelockLock(
          ledger,
          reserve: reserve,
          record: record,
          view: view,
          restFrame: ident.address,
          paymentCode: ident.paymentCode,
          dest: dest,
          depth: _mempoolDepth,
          spendSeed: hexToBytes(ident.seedHex),
          local: local,
          publicIpConsent: _reservePostConsent(local: local),
        );
        if (!result.posted) {
          if (!auto) say(result.remark.isEmpty ? kRelockLockLater : result.remark);
          return;
        }
        _saveRelock(record);
        say(kReserveLockSent);
        view = _relockView(record);
      }
      if (view.next == RelockStep.done) {
        _clearRelock();
        say(relockDoneCopy(view));
      } else if (!auto && view.next == RelockStep.wait) {
        say(relockPendingCopy(view));
      }
    } catch (e) {
      if (!auto) say(shownFailure(e is StateError ? e.message : e));
    } finally {
      _relockBusy = false;
      if (mounted) setState(() {});
    }
  }

  int _reserveLockSetsAsked() {
    final raw = _reserveLockSetsCtrl.text.trim().toLowerCase().replaceAll('x', '');
    final n = int.tryParse(raw);
    if (n == null || n < 1) return 0;
    return n;
  }

  Future<void> _fillReserveLockMax(ShearIdentity ident) async {
    final depth = await _mempoolDepthNow();
    final have = ledger.spendableOwnedNanos(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    final cap = reserveLockSetsCap(spendableNanos: have, depth: depth);
    if (!mounted) return;
    setState(() => _reserveLockSetsCtrl.text = '$cap');
  }

  void _showLocalNodeSynced() {
    final ctx = _nav.currentContext;
    if (ctx == null) return;
    showDialog<void>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        key: const Key('local-node-synced'),
        title: const SheText('Local node synced'),
        content: const SheText(
          'Your wallet local node is synced to the tip. Sends can use local-node mode.',
        ),
        actions: [
          TextButton(
            key: const Key('local-node-synced-ok'),
            onPressed: () => Navigator.pop(dctx),
            child: const SheText('OK'),
          ),
        ],
      ),
    );
  }

  TipHud get _tipHud {
    final live = ledger.pool?.nodeLive == true && !sidecar.seekerDishonest;
    final seek = live ? ledger.pool?.liveTip : null;
    final ibd = sidecar.seekerDishonest || (sidecar.running && !sidecar.honest);
    return tipHud(
      sealed: ledger.sealedHeight,
      seek: seek,
      live: live,
      ibd: ibd,
    );
  }

  String get _syncLabel => _tipHud.syncWord;

  /// A Deposit locks exactly one π leaf, so it needs a ready node, and as
  /// every spend (W20) a Spendable figure: greyed while it says syncing.
  bool _reserveSendReady(ShearIdentity ident) =>
      _reserveNodeReady && ledger.spendableFigureReady(ident.address, paymentCode: ident.paymentCode);

  /// Withdraw and the vote carry no Deposit amount. They wait only on
  /// the node, never on what is typed in the Deposit field.
  bool get _reserveNodeReady {
    if (ledger.viewOnly) return false;
    if (sidecar.committed == ClosureSendMode.localNode ||
        sidecar.committed == ClosureSendMode.localNodeFull) {
      return sidecar.honest || walletAtTip(_syncLabel);
    }
    return true;
  }

  Future<bool> _reserveLockPosted(
    BuildContext context,
    ShearIdentity ident, {
    required String dest,
    required BigInt nanos,
    required int levyUnits,
  }) async {
    ledger.rememberVaultDest(dest);
    if (mounted) {
      setState(
        () => _reserveDepositProgress =
            'Consolidating Continuum notes for Deposit…',
      );
      await _yieldUiFrame();
    }
    final local = reserveLockPostsLocal(
      hasPool: ledger.pool != null,
      skipPoolSync: _v12Quiet,
      postReserveLock: widget.postReserveLock,
    );
    final consent = await _ensurePublicIpConsent(context, local: local);
    if (!consent || !mounted) {
      if (mounted) setState(() => _reserveDepositProgress = null);
      return false;
    }
    final result = await postReserveDeposit(
      ledger: ledger,
      reserve: reserve,
      restFrame: ident.address,
      paymentCode: ident.paymentCode,
      dest: dest,
      nanos: nanos,
      depth: _mempoolDepth,
      spendSeed: hexToBytes(ident.seedHex),
      local: local,
      publicIpConsent: _reservePostConsent(local: local),
    );
    if (!result.posted || result.tx == null) {
      if (mounted) setState(() => _reserveDepositProgress = null);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SheText(
              result.remark.isEmpty
                  ? 'Not enough Continuum spendable'
                  : result.remark,
            ),
          ),
        );
      }
      return false;
    }
    final tx = result.tx!;
    final p = reserve.portal(dest);
    _reserveLockHold?.cancel();
    _reserveLockDismissable = false;
    _reserveLockHold = Timer(kReserveLockHold, () {
      if (mounted) setState(() => _reserveLockDismissable = true);
    });
    _reserveLockNotice = {
      'nanos': nanos,
      'txid': tx.id,
      // VS17-1: the portal total in its units, cut from them when shown.
      'cumulativeNanos': p.nanos,
      'canVote': p.canVote,
      'levyNanos': levyUnits,
      'sent': kReserveLockSent,
    };
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: SheText(kReserveLockSent)));
    }
    if (mounted) {
      setState(() => _reserveDepositProgress = null);
    }
    return true;
  }

  /// One frame of budget so the pay/connect card paints before fee crypto or Connect.
  Future<void> _yieldUiFrame() =>
      Future<void>.delayed(const Duration(milliseconds: 1));

  Future<bool> _confirmPublicIp(BuildContext context) async {
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('reserve-unprivate-confirm'),
        title: const SheText(kUnprivateConfirmTitle),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SheText(kRemoteNodeWarning, key: Key('remote-node-warning')),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('reserve-unprivate-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('reserve-unprivate-accept'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const SheText(
              kUnprivateConfirmLabel,
              key: Key('remote-node-warning-accept'),
            ),
          ),
        ],
      ),
    );
    return go == true;
  }

  Future<void> _reserveUnprivateConfirm(BuildContext context) async {
    if (await _confirmPublicIp(context) && mounted)
      await _rememberPublicConsent();
  }

  bool _usesPublicNodeNow() =>
      sidecar.committed == ClosureSendMode.connectBare &&
      !ownNodeSkipsPublicConsent(session.ownNodeUrl);

  bool _needsPublicChoice() {
    if (ownNodeSkipsPublicConsent(session.ownNodeUrl) && _ownNodeError == null)
      return false;
    final ownElsewhere = session.ownNodeUrl.trim().isNotEmpty &&
        !ownNodeSkipsPublicConsent(session.ownNodeUrl) &&
        !session.remoteWarningAck;
    if (!ownElsewhere && sidecar.committed != ClosureSendMode.connectBare)
      return false;
    if (session.remoteWarningAck) return false;
    if (!ownElsewhere &&
        session.publicNodeChoiceMade &&
        !session.publicNodeConsent) {
      return false;
    }
    if (!ownElsewhere && _v12Quiet && !widget.askPublicNode)
      return false;
    return true;
  }

  void _armRememberedConsent() {
    if (session.publicNodeConsent && _usesPublicNodeNow()) {
      _reserveUnprivateOk = true;
      ledger.pool?.publicConsent = true;
    }
    if (session.remoteWarningAck) {
      ledger.pool?.remoteWarningSeen = session.remoteWarningAck;
    }
  }

  Future<void> _rememberPublicConsent() async {
    session.publicNodeConsent = true;
    session.publicNodeChoiceMade = true;
    session.remoteWarningAck = true;
    _reserveUnprivateOk = true;
    _awaitingPublicChoice = false;
    _localNodePending = false;
    if (_usesPublicNodeNow()) {
      ledger.pool?.publicConsent = true;
      ledger.pool?.remoteWarningSeen = session.remoteWarningAck;
    }
    // WH12-4: a tip watch the withdrawn consent closed starts again now.
    if (_tipWatchEndedByConsent) {
      _tipWatchEndedByConsent = false;
      if (mounted && unlocked && !_v12Quiet) _startAccrualTick(immediate: true);
    }
    if (mounted) setState(() {});
    // Disk seal is slow. A send that just accepted must not wait on it.
    unawaited(_persistQuiet());
  }

  /// W31 (PA P2-A): the Flux read goes to the public pool, a host off this
  /// device. The R01c remote-node warning comes first, once; accepted, the
  /// wallet remembers it as for any remote host.
  Future<bool> _askFluxRemoteConsent() async {
    if (session.remoteWarningAck) return true;
    final ctx = _nav.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    final ok = await _confirmPublicIp(ctx);
    if (!ok) return false;
    session.remoteWarningAck = true;
    if (mounted) setState(() {});
    unawaited(_persistQuiet());
    return true;
  }

  /// The new chain's Flux asks a pool for this wallet's miner and its shares. The pool's own
  /// question comes first, once on this device: what a pool sees (this device's address and the
  /// worker tag) is not what a node sees, and a yes to a public node is not a yes to a pool.
  Future<bool> _askFluxPoolConsent() async {
    if (session.fluxPoolAck) return true;
    final ctx = _nav.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    final ok = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        key: const Key('flux-pool-consent'),
        title: const SheText(kPoolConsentTitle),
        content: const SheText(kPoolConsentWarning),
        actions: [
          TextButton(
            key: const Key('flux-pool-consent-cancel'),
            onPressed: () => Navigator.pop(c, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('flux-pool-consent-accept'),
            onPressed: () => Navigator.pop(c, true),
            child: const SheText('Ask the pool'),
          ),
        ],
      ),
    );
    if (ok != true) return false;
    session.fluxPoolAck = true;
    if (mounted) setState(() {});
    unawaited(_persistQuiet());
    return true;
  }

  Future<void> _persistQuiet() async {
    try {
      await session.persist();
    } catch (_) {}
  }

  Future<void> _revokePublicConsent() async {
    session.publicNodeConsent = false;
    session.publicNodeChoiceMade = true;
    session.remoteWarningAck = false;
    _reserveUnprivateOk = false;
    ledger.pool?.remoteWarningSeen = session.remoteWarningAck;
    ledger.pool?.stopPublicReads();
    // WH12-4: the tip stream held to that host is an open connection too.
    // It is closed with the consent, at once, and its poll stops with it.
    if (_tipWatch?.endOnConsentWithdrawn() ?? false) {
      _tipWatch = null;
      _tipWatchEndedByConsent = true;
    }
    if (mounted) setState(() {});
    try {
      await session.persist();
    } catch (_) {}
  }

  /// The tip watch was closed because the public-node consent was withdrawn;
  /// it is started again when the consent is given again, not before.
  bool _tipWatchEndedByConsent = false;

  void _syncPublicReadsToMode() {
    if (_usesPublicNodeNow() && session.publicNodeConsent) {
      _reserveUnprivateOk = true;
      ledger.pool?.publicConsent = true;
      ledger.pool?.remoteWarningSeen = session.remoteWarningAck;
    } else if (!_usesPublicNodeNow()) {
      ledger.pool?.stopPublicReads();
    }
  }

  Future<void> _acceptPublicFromChoice() async {
    await _rememberPublicConsent();
    if (!mounted) return;
    await _openWalletBody();
  }

  /// Desktop only. P2P and solo are the existing Closure modes, not a new launcher.
  Future<void> _chooseExistingLocalMode(ClosureSendMode mode) async {
    if (_hostAndroid) return;
    if (mode != ClosureSendMode.localNode &&
        mode != ClosureSendMode.localNodeFull)
      return;
    ledger.pool?.stopPublicReads();
    session.publicNodeConsent = false;
    _reserveUnprivateOk = false;
    sidecar.select(mode);
    final msg = await sidecar.apply();
    if (!mounted) return;
    _keepStoredNodeChoice();
    session.publicNodeChoiceMade = sidecar.running;
    _localNodePending = true;
    setState(() => _ownNodeError = msg);
    try {
      await session.persist();
    } catch (_) {}
    if (sidecar.honest) await _finishLocalChoice();
  }

  Future<void> _finishLocalChoice() async {
    if (_localChoiceOpening || !sidecar.honest) return;
    _localChoiceOpening = true;
    session.publicNodeChoiceMade = true;
    _localNodePending = false;
    _awaitingPublicChoice = false;
    ledger.pool?.stopPublicReads();
    if (mounted) setState(() {});
    try {
      await session.persist();
    } catch (_) {}
    if (!mounted) return;
    await _openWalletBody();
  }

  Future<void> _backFromLocalChoice() async {
    sidecar.select(ClosureSendMode.connectBare);
    await sidecar.apply();
    if (!mounted) return;
    _keepStoredNodeChoice();
    session.publicNodeChoiceMade = false;
    _localNodePending = false;
    ledger.pool?.stopPublicReads();
    setState(() => _ownNodeError = null);
    try {
      await session.persist();
    } catch (_) {}
  }

  void _selectSendMode(ClosureSendMode mode) {
    setState(() => sidecar.select(mode));
    // Consent is armed when Apply commits Connect bare, not when the radio moves.
    if (mode != ClosureSendMode.connectBare) {
      ledger.pool?.stopPublicReads();
    }
  }

  /// Public-node posts wait on the VPN / IP confirm. A local or own-node post does not.
  Future<bool> _ensurePublicIpConsent(
    BuildContext context, {
    required bool local,
  }) async {
    if (local ||
        _reserveUnprivateOk ||
        ownNodeSkipsPublicConsent(session.ownNodeUrl))
      return true;
    await _reserveUnprivateConfirm(context);
    return _reserveUnprivateOk;
  }

  /// The consent a reserve post (lock, claim, withdraw, vote) carries: the
  /// one [_ensurePublicIpConsent] stands on. An own node on this device or
  /// network asks none and needs none (money-flow leg, 6 Dec 2026: Lock π on
  /// an own node was refused for want of a consent it was never asked).
  bool _reservePostConsent({required bool local}) =>
      !local && (_reserveUnprivateOk || ownNodeSkipsPublicConsent(session.ownNodeUrl));

  bool _flowPostsToPublicNode() {
    if (sidecar.committed != ClosureSendMode.connectBare) return false;
    return !ownNodeSkipsPublicConsent(session.ownNodeUrl);
  }

  Future<bool> _flowPublicConsent(BuildContext context) async {
    if (!_flowPostsToPublicNode()) return true;
    return _ensurePublicIpConsent(context, local: false);
  }

  /// Lookup finishes before the own node is used. A DNS miss keeps the saved URL.
  Future<void> _applyOwnNode() async {
    final url = session.ownNodeUrl.trim();
    if (url.isEmpty) {
      ledger.pool?.useOwnNode(null);
      return;
    }
    if (parseOwnNodeUrl(url) == null) {
      ledger.pool?.useOwnNode(null);
      return;
    }
    ledger.pool?.useOwnNode(null);
    ledger.pool?.publicConsent = false;
    final check = await checkOwnNodeUrl(url);
    if (!mounted || session.ownNodeUrl.trim() != url.trim()) return;
    if (check.url == null) {
      ledger.pool?.useOwnNode(null);
      setState(() {
        _ownNodeError = check.dnsFailed
            ? kOwnNodeUnresolvedCopy
            : kOwnNodeUrlError;
      });
      return;
    }
    setState(() => _ownNodeError = null);
    final warned = session.remoteWarningAck || ledger.pool?.remoteWarningSeen == true;
    if (remoteWarningNeeded(check.url!) && !warned) {
      ledger.pool?.useOwnNode(null);
      return;
    }
    ledger.pool?.stopPublicReads();
    if (session.remoteWarningAck) {
      ledger.pool?.remoteWarningSeen = session.remoteWarningAck;
    }
    ledger.pool?.useOwnNode(check.url);
  }

  Future<void> _saveOwnNode() async {
    final fromChoice = _awaitingPublicChoice;
    final raw = _ownNodeCtrl.text;
    if (raw.trim().isEmpty) {
      setState(() {
        _ownNodeError = null;
        session.ownNodeUrl = '';
        _ownNodeCtrl.text = '';
      });
      ledger.pool?.useOwnNode(null);
      if (session.publicNodeConsent) _armRememberedConsent();
      try {
        await session.persist();
      } catch (_) {}
      return;
    }
    final err = ownNodeUrlError(raw);
    if (err != null) {
      setState(() => _ownNodeError = err);
      return;
    }
    final check = await checkOwnNodeUrl(raw);
    if (!mounted) return;
    if (check.url == null) {
      setState(() {
        _ownNodeError = check.dnsFailed
            ? kOwnNodeUnresolvedCopy
            : kOwnNodeUrlError;
      });
      return;
    }
    if (remoteWarningNeeded(check.url!)) {
      ledger.pool?.remoteWarningSeen = false;
      final go = await _confirmPublicIp(context);
      if (!mounted || !go) return;
      session.remoteWarningAck = true;
      ledger.pool?.remoteWarningSeen = session.remoteWarningAck;
    }
    setState(() {
      _ownNodeError = null;
      session.ownNodeUrl = check.url!;
      _ownNodeCtrl.text = check.url!;
      session.publicNodeConsent = false;
      session.publicNodeChoiceMade = true;
      _reserveUnprivateOk = false;
    });
    ledger.pool?.stopPublicReads();
    ledger.pool?.useOwnNode(check.url);
    try {
      await session.persist();
    } catch (_) {}
    if (fromChoice && mounted) {
      _awaitingPublicChoice = false;
      await _openWalletBody();
    }
  }

  /// The Vortex withdraw or claim control. [claim]: the stake claim control
  /// shown beside Withdraw once the epoch reads over (Y5): it posts the due
  /// claim, never a withdraw.
  /// One wallet password before a withdraw is signed. A wrong password signs nothing.
  Future<bool> _reservePasswordOnce(BuildContext context) async {
    final want = session.password ?? '';
    if (want.isEmpty) return false;
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('reserve-withdraw-pass-dialog'),
        title: const SheText(kEpochEndWithdrawQuestion),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SheText(kEpochEndWithdrawMeaning),
            ShearPasswordField(
              key: const Key('reserve-withdraw-pass'),
              controller: controller,
              label: 'Wallet password',
            ),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('reserve-withdraw-pass-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('reserve-withdraw-pass-confirm'),
            onPressed: () => Navigator.pop(ctx, controller.text == want),
            child: const SheText('Withdraw all'),
          ),
        ],
      ),
    );
    controller.dispose();
    return ok == true;
  }

  Future<void> _reserveWithdraw(
    BuildContext context,
    ShearIdentity ident, {
    bool claim = false,
    bool passwordChecked = false,
  }) async {
    if (ledger.viewOnly) {
      _sayViewOnly(context);
      return;
    }
    final dest = _reserveDestOf(ident);
    if (dest == null) return;
    final to = ledger.currentDest(
      ident.address,
      paymentCode: ident.paymentCode,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    // P2-F (FUX r9): the claim is offered when the chain plan names one.
    final canPrev = dest.isNotEmpty && _reserveClaimPlan(ident, dest) != null;
    // U6: a reward claim's no-post snack names a claim, never a withdraw.
    // Y5: the claim control posts the due claim whatever the epoch clock says.
    // Y5 layout: only the claim control claims; Withdraw never does.
    final claiming = claim && canPrev;
    if (claim && !canPrev) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: SheText(kReserveClaimNotReady)));
      }
      return;
    }
    // PE-81: the same test the Withdraw control is shown by.
    if (!claiming && !reserveWithdrawOpen(reserve, ledger.notes, nowMs: now, lockedNanos: reserve.portal(dest).nanos)) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: SheText(reserveEpochStillOpenCopy())));
      }
      return;
    }
    if (!claiming && !passwordChecked) {
      final authed = await _reservePasswordOnce(context);
      if (!authed || !mounted) return;
    }
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('reserve-withdraw-sign'),
        title: SheText(claiming ? kReserveClaimDialogTitle : 'Sign Reserve withdraw'),
        content: SheText(claiming ? kReserveClaimDialogCopy : reserveWithdrawDialogCopy()),
        actions: [
          TextButton(
            key: const Key('reserve-withdraw-sign-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('reserve-withdraw-sign-accept'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const SheText('Sign'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final local = ledger.pool == null || _v12Quiet;
    final consent = await _ensurePublicIpConsent(context, local: local);
    if (!consent || !mounted) return;
    final ({ShearTx tx, Map<String, int> settled})? posted;
    try {
      final seed = hexToBytes(ident.seedHex);
      if (claiming) {
        final claimDepth = await _mempoolDepthNow();
        posted = await postWalletRewardClaim(
          ledger,
          reserve: reserve,
          dest: dest,
          payout: to,
          nowMs: now,
          spendSeed: seed,
          local: local,
          depth: claimDepth,
          publicIpConsent: _reservePostConsent(local: local),
          prove: (input) => compute(proveVaultLockRewardWire, input),
        );
      } else {
        final postedAll = await _postMaturedWithdrawsOf(
          ident,
          dest: dest,
          payout: to,
          nowMs: now,
          local: local,
        );
        posted = postedAll.isEmpty ? null : postedAll.last;
      }
    } on StateError catch (err) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: SheText(shownFailure(err.message))));
      }
      return;
    }
    if (posted == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: SheText(reservePostWaitCopy(
            remark: ledger.reserveRemark,
            waitMs: ledger.reserveWaitMs,
            action: claiming ? 'Claim' : 'Withdraw',
          ))),
        );
      }
      return;
    }
    if (mounted) setState(() {});
    if (context.mounted) {
      final label = posted.tx.kind == 'reward-claim' ? 'Stake claim submitted' : 'Withdraw submitted';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: SheText('$label — tx ${posted.tx.id}')),
      );
    }
  }

  /// No spend is planned while the coins are read again from the chain. The
  /// tap is told why, in the line shown under Spendable during the re-read.
  void _sayChainReread(BuildContext context) {
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(const SnackBar(content: SheText(kChainRereadLine)));
  }

  Future<void> _reserveVote(
    BuildContext context,
    ShearIdentity ident,
    String choice,
  ) async {
    if (!claimSingleSubmit(held: _reserveVoteBusy)) return;
    _reserveVoteBusy = true;
    if (mounted) setState(() {});
    try {
      await _reserveVoteBody(context, ident, choice);
    } finally {
      _reserveVoteBusy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _reserveVoteBody(
    BuildContext context,
    ShearIdentity ident,
    String choice,
  ) async {
    if (ledger.viewOnly) {
      _sayViewOnly(context);
      return;
    }
    final dest = _reserveDestOf(ident);
    if (dest == null || dest.isEmpty) return;
    final gate = reserveVoteGate(ledger, reserve, dest);
    if (gate != null) {
      if (context.mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.clearSnackBars();
        messenger.showSnackBar(SnackBar(content: SheText(gate)));
      }
      return;
    }
    // VS13-3: a vote the chain proved dead does not lock the ballot.
    if (ownVoteLocks(reserve, ledger, dest)) {
      if (!reserve.portal(dest).voteRevisionOpen(reserve.currentEpoch)) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: SheText(voteFailCopy(StateError('vote_locked')))),
          );
        }
        return;
      }
    }
    var depth = await _mempoolDepthNow();
    var voteL = estimateSendLevyUnits(inputs: 1, outputs: 1, memo: false, depth: depth);
    if (ledger.chainRereadActive) {
      _sayChainReread(context);
      return;
    }
    if (!spendableCoversLevyNanos(
      ledger.spendableOwnedNanos(ident.address, paymentCode: ident.paymentCode),
      voteL,
    )) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SheText(
              'Not enough Continuum spendable for vote tx fee ${formatSheFromNanos(voteL)} SHE',
            ),
          ),
        );
      }
      return;
    }
    final sealed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ReserveVoteSealDialog(
        levyLine: _txFeeAdvice(0, oneFeeTo: 'cast this vote', depth: depth),
      ),
    );
    if (sealed != true || !mounted) return;
    depth = await _mempoolDepthNow();
    voteL = estimateSendLevyUnits(inputs: 1, outputs: 1, memo: false, depth: depth);
    if (ledger.chainRereadActive) {
      _sayChainReread(context);
      return;
    }
    if (!spendableCoversLevyNanos(
      ledger.spendableOwnedNanos(ident.address, paymentCode: ident.paymentCode),
      voteL,
    )) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SheText(
              'Not enough Continuum spendable for vote tx fee ${formatSheFromNanos(voteL)} SHE',
            ),
          ),
        );
      }
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('reserve-vote-sign'),
        title: const SheText('Sign Reserve vote'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SheText(
              'Post this vote to the chain so every node and wallet reads the same tally.\n'
              'Choice: $choice',
            ),
            const SizedBox(height: 8),
            SheText(
              _txFeeAdvice(0, oneFeeTo: 'cast this vote', depth: depth),
              key: const Key('reserve-vote-sign-levy'),
            ),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('reserve-vote-sign-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const SheText('Cancel'),
          ),
          FilledButton(
            key: const Key('reserve-vote-sign-accept'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const SheText('Sign'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final local = ledger.pool == null || _v12Quiet;
    final consent = await _ensurePublicIpConsent(context, local: local);
    if (!consent || !mounted) return;
    final result = await castPlannedLeafVotes(
      ledger: ledger,
      reserve: reserve,
      planDir: votePlanFolder(votePlanAppRoot(session.store.parent.path)),
      dest: dest,
      choice: choice,
      restFrame: ident.address,
      paymentCode: ident.paymentCode,
      spendSeed: hexToBytes(ident.seedHex),
      local: local,
      publicIpConsent: _reservePostConsent(local: local),
    );
    if (context.mounted) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: SheText(result.remark)));
    }
    if (!result.enacted) return;
    if (!_v12Quiet) {
      await _syncVaults(ident);
    }
    if (mounted) setState(() => _reserveVoteDraft = choice);
  }

  /// Vortex on the new chain: the Reserve from the open wallet (order C-1141).
  List<Widget> _v13ReservePane(BuildContext context) {
    final w = _qr;
    return [
      // The ballot as it stands, read from the chain (order C-1270).
      QrReserveTally(key: const Key('qr-reserve-tally'), controller: w?.controller),
      const SizedBox(height: 12),
      _panel(context, [
        const SheText('The Reserve', style: TextStyle(fontWeight: FontWeight.w700)),
        const SheText('How it works', key: Key('reserve-how'), style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        const SheText('A lock is one whole unit: π SHE (3.14159265358) or 5.17σ (5.17 SHE). What you do not lock stays spendable.'),
        const SheText('The locked return of each full period a lock is held for is claimed with a stake claim. A lock is withdrawn once its epoch has ended.'),
        SheText(qrVoteCopy(w?.network.name ?? _qrProbe.name)),
        const SizedBox(height: 12),
        QrVortexPanel(key: const Key('qr-vortex-panel'), controller: w?.controller, book: w?.network.book ?? Uint8List(48), prove: widget.qrProve ?? qrProve, phone: _hostAndroid),
        const SizedBox(height: 20),
        QrReserveStatsCard(key: const Key('qr-reserve-stats-card'), controller: w?.controller),
      ]),
    ];
  }

  List<Widget> _reservePane(BuildContext context, ShearIdentity ident) {
    if (widget.newChain) return _v13ReservePane(context);
    final dest = _reserveDestOf(ident) ?? '';
    final p = dest.isEmpty ? ReservePortal() : reserve.portal(dest);
    final now = DateTime.now().millisecondsSinceEpoch;
    final claimRead = dest.isEmpty ? null : vaultClaimRead(ledger, seed: hexToBytes(ident.seedHex), dest: dest);
    final claimPlan = claimRead?.plan;
    final claimDue = claimPlan != null;
    final heightClock = reserveHeightClock(ledger.sealedHeight);
    final dayOfEpoch = reserve.epochKnown ? heightClock.dayOfEpoch : null;
    final epochKnown = reserve.epochKnown && dayOfEpoch != null;
    final daysLeft = epochKnown ? heightClock.daysLeft : 0;
    final stakedShe = formatSheFromNanos(p.staked);
    final idleShe = formatSheFromNanos(p.idle);
    final totalShe = formatSheFromNanos(p.nanos);
    final programShe = formatSheFromNanos(reserve.totalLockedNanos);
    final vortex = reconstructVortexSums(
      reserve,
      dest,
      flowNanos: ledger.continuumFlowNanos(
        ident.address,
        paymentCode: ident.paymentCode,
      ),
    );
    final needVoteShe = formatSheFromNanos(p.remainingToVoteNanos);
    final rw = dest.isEmpty
        ? const ReserveRewards(
            accrued: null,
            projected: null,
            staked: 0,
            idle: 0,
            oracleBps: 0,
            elapsedMs: 0,
          )
        : reserve.rewards(dest, now, ledger: ledger);
    // The completed periods' stake claims, or no figure while an input is
    // not read (owner rule C-519).
    final accruedUnits = rw.accrued;
    final accruedShe = accruedUnits == null ? null : formatSheFromNanos(accruedUnits);
    // What the chain pays these leaves for the epoch, or no figure while a
    // leaf's mined height is not read (r46f ME46f-2, owner rule C-519).
    final projectedUnits = rw.projected;
    final endShe = projectedUnits == null ? null : formatSheFromNanos(projectedUnits);
    final rate = '${(rw.oracleBps / 100).toStringAsFixed(2)}%';
    // VS15-1 (C-552): the ballot's one lock check, which drops a vote the
    // chain proved dead first, with or without a vault read.
    final voted = ownVoteLocks(reserve, ledger, dest);
    final draft = _reserveVoteDraft ?? p.vote;
    final yours = _panel(context, [
            const SheText('The Reserve', style: TextStyle(fontWeight: FontWeight.w700)),
            if ((sidecar.committed == ClosureSendMode.localNode ||
                    sidecar.committed == ClosureSendMode.localNodeFull) &&
                sidecar.sendBlocked)
              SheText(
                sidecar.sendBlockedCopy,
                key: const Key('reserve-local-wait'),
                style: TextStyle(color: shearMutedOf(context)),
              ),
            const SheText('How it works', key: Key('reserve-how'), style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            const SheText('Locks are units of π. The remainder stays spendable.'),
            SheText(reservePeriodCopy()),
            const SheText(
              'Principal unlocks only at epoch end. Withdraw it with your own signed transaction.',
            ),
            SheText(reserveVoteWindowCopy()),
            const SizedBox(height: 8),
            const SheText(
              "The locked return is newly minted by the protocol: a period's locked return in the block that mines its stake claim, the part-period locked return in the block that mines the withdraw. It doesn't come from any pool or pot of existing Shear, and nobody holds your coins.",
            ),
            const SizedBox(height: 8),
            _glowBanner(
              context,
              key: const Key('reserve-hashbonus-per-u'),
              text: "Miner's HashBonus now = ${formatHashBonusShe(reserve.liveHashBonusNanos)}",
              bareFigures: true,
            ),
            if (heightClock.cutoff) ...[
              const SizedBox(height: 8),
              const SheText(kReserveCutoffDisclaimer),
            ],
            if (_reserveLockNotice != null) ...[
              const SizedBox(height: 8),
              Card(
                key: const Key('reserve-locked-in'),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SheText(
                        kReserveLockSent,
                        key: Key('reserve-lock-sent'),
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      SheText(
                        'Locked in  ${formatSheNanos(_reserveLockNotice!['nanos'] as BigInt)} SHE. '
                        'Coins are locked in your portal.',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (_reserveLockNotice!['levyNanos'] != null)
                        SheText(
                          'Tx fee ${formatSheFromNanos(_reserveLockNotice!['levyNanos'] as int)} SHE from Continuum spendable. One fee to add funds to the vault.',
                          key: const Key('reserve-locked-in-levy'),
                        ),
                      SheText('Tx  ${_reserveLockNotice!['txid']}'),
                      SheText(
                        'Portal total  ${formatSheFromNanos(_reserveLockNotice!['cumulativeNanos'] as int)} SHE'
                        '${_reserveLockNotice!['canVote'] == true ? '  ·  vote unlocked' : ''}',
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          key: const Key('reserve-lock-dismiss'),
                          onPressed: _reserveLockDismissable
                              ? () => setState(() => _reserveLockNotice = null)
                              : null,
                          child: const SheText('Dismiss'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
      if (p.nanos > 0 && _vaultReadError == null) ...[
        const SizedBox(height: 8),
        _glowBanner(
          context,
          key: const Key('reserve-issuance-rate'),
          text:
              'Reserve rate $rate · ${vaultObserveLabel(sealed: false)}',
        ),
      ],
      if (p.deposits.isNotEmpty) ...[
        const SizedBox(height: 8),
        const SheText(
          'Your deposits',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        SizedBox(
          key: const Key('reserve-deposits-scroll'),
          height: kDepositRowHeight * 2,
          child: ListView.builder(
            controller: _depositsScroll,
            primary: false,
            physics: const AlwaysScrollableScrollPhysics(),
            itemExtent: kDepositRowHeight,
            itemCount: p.deposits.length,
            itemBuilder: (context, i) {
              final d = p.deposits.reversed.elementAt(i);
              return SheText(
                '${formatSheFromNanos(d.nanos)} SHE  ·  ${DateTime.fromMillisecondsSinceEpoch(d.atMs).toIso8601String().split('T').first}',
                key: Key('reserve-deposit-$i'),
              );
            },
          ),
        ),
      ],
      const SizedBox(height: 8),
      // A lock is exactly one π leaf: the amount is shown, never typed.
      ...[
        SheText(
          kReserveLockAmountLine,
          key: const Key('reserve-amount'),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        SheText(
          _txFeeAdvice(kPiSheNanos, oneFeeTo: 'add funds to the vault'),
          key: const Key('reserve-lock-levy'),
        ),
        TextField(
          key: const Key('reserve-lock-sets'),
          controller: _reserveLockSetsCtrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'How many multiples of π',
          ),
        ),
      ],
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: const Key('reserve-lock-max'),
          onPressed: () => _fillReserveLockMax(ident),
          child: const SheText(kReserveLockMaxButton),
        ),
      ),
      if (_reserveDepositProgress != null) ...[
        const SizedBox(height: 8),
        SheText(
          _reserveDepositProgress!,
          key: const Key('reserve-deposit-progress'),
        ),
      ],
      const SizedBox(height: 8),
      const SheText(kReserveIpDisclaimer, key: Key('reserve-ip-disclaimer')),
      const SizedBox(height: 8),
      if (claimDue)
        SheText(
          'Fee ${formatSheFromNanos(postedKindFee('reward-claim', depth: _mempoolDepth))} SHE',
          key: const Key('reserve-claim-fee'),
        ),
      // Y5 layout (owner card 24 Nov): whenever a claim is due, epoch open or
      // over, the stake claim has its own control, first, above Withdraw.
      if (claimDue) ...[
        const SheText(kReserveClaimAction, key: Key('reserve-claim-copy')),
        const SizedBox(height: 4),
        FilledButton(
          key: const Key('reserve-claim'),
          onPressed: _reserveNodeReady
              ? () => _reserveWithdraw(context, ident, claim: true)
              : null,
          child: const SheText(kReserveClaimButton),
        ),
        const SizedBox(height: 8),
      ],
      // A signed relock not done yet, read from the book, never a guess.
      if (_relockRecordNow() != null) ...[
        SheText(
          relockPendingCopy(_relockView(_relockRecordNow()!)),
          key: const Key('reserve-relock-pending'),
        ),
        const SizedBox(height: 8),
      ],
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton(
            key: const Key('reserve-send'),
            onPressed: !widget.newChain && _reserveSendReady(ident)
                ? () => _reserveSend(context, ident)
                : null,
            child: const SheText(kReserveLockButton),
          ),
          // Withdraw as before: where the one control was the claim (a claim
          // due, the epoch open) no Withdraw is offered.
          // PE-81: shown only where the handler posts (reserveWithdrawOpen).
          if (reserveWithdrawOpen(reserve, ledger.notes, nowMs: now, lockedNanos: p.nanos) &&
              !(claimDue && !reserve.epochIsOver(now))) ...[
            ReserveEpochEndChoice(
              walletPassword: session.password ?? '',
              onLock: () => _reserveEpochRelock(context, ident),
              onWithdraw: () => _reserveWithdraw(context, ident, passwordChecked: true),
            ),
            const SheText(
              kReserveWithdrawAction,
              key: Key('reserve-withdraw-copy'),
            ),
            FilledButton(
              key: const Key('reserve-withdraw'),
              onPressed: _reserveNodeReady
                  ? () => _reserveWithdraw(context, ident)
                  : null,
              child: const SheText('Withdraw'),
            ),
          ],
          // R1 (owner GO 22 Nov "Hide roll now"): no v12 node takes a roll
          // this wallet builds, so where a roll was offered (a stake whose
          // epoch is over) the view says so and offers none.
          if ((p.nanos > 0 ||
                  (reserveLockLeaves(ledger.notes)?.isNotEmpty ?? false)) &&
              reserve.epochIsOver(now))
            const SheText(
              kReserveRollNotAvailable,
              key: Key('reserve-roll-unavailable'),
            ),
        ],
      ),
    ], key: const Key('reserve-yours-box'));
    final overall = _panel(context, [
      SheText(
        'Overall sums',
        key: const Key('reserve-overall'),
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      SheText(
        'program ${formatSheFromNanos(vortex.overallNanos)} SHE',
        key: const Key('vortex-overall-program'),
      ),
      SheText('Program locked  $programShe SHE'),
      SheText(
        'Program staked  ${formatSheFromNanos(reserve.totalStakedNanos)} SHE  ·  idle ${formatSheFromNanos(reserve.totalIdleNanos)} SHE',
      ),
      SheText(
        'Fee bank  ${formatSheFromNanos(reserve.feeBankNanos)} SHE  ·  extra-minted ${formatSheFromNanos(reserve.mintBankNanos)} SHE',
      ),
      SheText(
        'Accrued (all portals)  ${formatSheFromNanos(reserve.totalAccruedNanos)} SHE  ·  claimable ${formatSheFromNanos(reserve.totalClaimableNanos)} SHE',
      ),
      SheText(
        'Live hash bonus  ${formatHashBonusShe(reserve.liveHashBonusNanos)} SHE/hash',
      ),
      SheText(
        reserve.bonusEnacted
            ? 'Enacted +${reserve.enactedUp} / −${reserve.enactedDown} / hold ${reserve.enactedHold} → delta ${formatSheFromNanos(reserve.enactedDelta)} SHE, live bonus = ${formatHashBonusShe(reserve.enactedLiveBonus)} SHE/hash'
            : 'Votes  +${reserve.votesIncrease} / −${reserve.votesDecrease} / hold ${reserve.votesHold}',
        key: const Key('reserve-overall-votes'),
      ),
      SheText(
        epochKnown
            ? '$daysLeft ${daysLeft == 1 ? 'day' : 'days'} remaining in this epoch  ·  day $dayOfEpoch of $kReserveEpochDays'
            : kReserveWaitingForSync,
      ),
      if (reserve.uniqueEpochs.isNotEmpty) ...[
        const SizedBox(height: 8),
        const SheText('Epochs', style: TextStyle(fontWeight: FontWeight.w600)),
        Table(
          key: const Key('reserve-epoch-table'),
          columnWidths: const {
            0: FlexColumnWidth(0.7),
            1: FlexColumnWidth(1.4),
            2: FlexColumnWidth(1.4),
          },
          children: [
            const TableRow(
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 2),
                  child: SheText('Epoch'),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 2),
                  child: SheText('Start'),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 2),
                  child: SheText('End'),
                ),
              ],
            ),
            for (final e in reserve.uniqueEpochs)
              TableRow(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: SheText('${e.epoch}'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: SheText(reserveLocalDateTime(e.startMs)),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: SheText(reserveLocalDateTime(e.endMs)),
                  ),
                ],
              ),
          ],
        ),
      ],
    ], key: const Key('reserve-overall-box'));
    final voteKids = <Widget>[
      SheText(reserveVoteWindowCopy()),
    ];
    if (voted) {
      final choice = p.vote!;
      voteKids.add(
        ListTile(
          key: Key('reserve-vote-$choice'),
          dense: true,
          leading: const Icon(
            Icons.check,
            color: Color(0xFF1A9A4A),
            key: Key('reserve-vote-check'),
          ),
          title: SheText(choice),
        ),
      );
      voteKids.add(
        SheText(
          'Vote results  +${reserve.votesIncrease} / −${reserve.votesDecrease} / hold ${reserve.votesHold}',
          key: const Key('reserve-vote-results'),
        ),
      );
      voteKids.add(const SizedBox(height: 8));
      voteKids.add(
        _glowBanner(
          context,
          key: const Key('reserve-your-vote'),
          text: 'Your vote: $choice',
        ),
      );
    } else {
      for (final v in [kVoteIncrease, kVoteDecrease, kVoteHold]) {
        voteKids.add(
          CheckboxListTile(
            key: Key('reserve-vote-$v'),
            dense: true,
            title: SheText(v),
            value: draft == v,
            onChanged: (on) {
              setState(() => _reserveVoteDraft = on == true ? v : null);
            },
          ),
        );
      }
      voteKids.add(SheText(
        _txFeeAdvice(0, oneFeeTo: 'cast this vote'),
        key: const Key('reserve-vote-levy'),
      ));
      voteKids.add(FilledButton(
        key: const Key('reserve-vote-submit'),
        onPressed: draft == null || _reserveVoteBusy || !_reserveNodeReady
            ? null
            : () => _reserveVote(context, ident, draft),
        child: SheText(p.nanos ~/ kPiSheNanos > 0
            ? 'Cast your ${p.nanos ~/ kPiSheNanos} votes'
            : 'Cast vote'),
      ));
    }
    final vote = _panel(context, voteKids, key: const Key('reserve-vote-box'));
    final sumsBox = Container(
      key: const Key('reserve-yours-sums-box'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheText(
            'Your sums',
            key: const Key('reserve-holdings'),
            textAlign: TextAlign.left,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          // The portal read failed: say so, and paint no figure from it.
          if (_vaultReadError != null)
            SheText(
              _vaultReadError!,
              key: const Key('reserve-read-error'),
              textAlign: TextAlign.left,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else ...[
          SheText('portal ${formatSheFromNanos(vortex.yourNanos)} SHE',
              key: const Key('vortex-your-portal'), textAlign: TextAlign.left),
          // C-519: a partial book names no Flow figure; the line says syncing.
          SheText(
              'Flow continuum ${vortex.flowNanos == null ? kSpendableSyncing : '${formatSheFromNanos(vortex.flowNanos!)} SHE'}',
              key: const Key('vortex-flow-continuum'), textAlign: TextAlign.left),
          SheText('Staked  $stakedShe SHE', textAlign: TextAlign.justify),
          SheText(
            reserve.epochIsOver(now) && p.nanos > 0
                ? '$kReserveUnlockedIdle  $totalShe SHE'
                : 'Idle  $idleShe SHE',
            key: const Key('reserve-idle-line'),
            textAlign: TextAlign.justify,
          ),
          SheText(
            'Locked  $totalShe SHE${p.joined ? '  ·  joined this epoch' : ''}',
            textAlign: TextAlign.justify,
          ),
          if (p.canVote)
            const SheText(
              'Locked stake can vote',
              key: Key('reserve-locked-can-vote'),
              textAlign: TextAlign.justify,
            ),
          SheText(
            reserveFigureLine(
              'Locked return this epoch',
              epochKnown: epochKnown,
              figureShe: accruedShe,
              knownDetail:
                  'claimed per period with a stake claim; the first part-period with the withdraw',
            ),
            textAlign: TextAlign.justify,
          ),
          SheText(
            reserveClaimDueLine(claimPlan?.period, known: claimRead?.known ?? true),
            key: const Key('reserve-claim-line'),
            textAlign: TextAlign.justify,
          ),
          SheText(
            p.canVote
                ? 'Vote unlocked  portal holds ≥ π SHE'
                : 'Need $needVoteShe SHE more to reach π and unlock a vote. Deposits add up.',
            key: const Key('reserve-pi-progress'),
            textAlign: TextAlign.justify,
          ),
          if (p.nanos > 0) ...[
            SheText(
              reserveFigureLine(
                kReserveAccruedLabel,
                epochKnown: epochKnown,
                figureShe: accruedShe,
                knownDetail: 'grows as each period completes',
              ),
              textAlign: TextAlign.justify,
            ),
            SheText(
              reserveFigureLine(
                'Projected for this epoch',
                epochKnown: epochKnown,
                figureShe: endShe,
              ),
              key: const Key('reserve-projected'),
              textAlign: TextAlign.justify,
            ),
          ],
          ],
        ],
      ),
    );
    return [
      ReserveVoteTowers(
        decrease: reserve.bonusEnacted
            ? reserve.enactedDown
            : reserve.votesDecrease,
        hold: reserve.bonusEnacted ? reserve.enactedHold : reserve.votesHold,
        increase: reserve.bonusEnacted
            ? reserve.enactedUp
            : reserve.votesIncrease,
      ),
      const SizedBox(height: 12),
      LayoutBuilder(
        builder: (ctx, box) {
          final side = box.maxWidth >= 560;
          final right = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [overall, const SizedBox(height: 12), vote],
          );
          if (side) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: yours),
                const SizedBox(width: 12),
                Expanded(child: right),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              yours,
              const SizedBox(height: 12),
              overall,
              const SizedBox(height: 12),
              vote,
            ],
          );
        },
      ),
      const SizedBox(height: 12),
      sumsBox,
    ];
  }

  Future<void> _syncVaults(ShearIdentity ident) async {
    final pool = ledger.pool;
    if (pool == null) return;
    // W3: the Reserve view reads the claim plan as a pure read; the sync
    // settles page heights the checked chain disproves, never a frame.
    ledger.settlePageHeights();
    try {
      final dest = _reserveDestOf(ident);
      // A read. The phone's live base is often the public pool, and that
      // snapshot is what replays a thin staked=0 back to this portal's locks.
      if (dest != null) {
        final p = reserve.portal(dest);
        final keepJoined = p.joined;
        // A refused or failed read (an own node has no pool vault route and
        // answers 400) is shown on the pane, and nothing is painted from it.
        final read = await readVaultPortal(pool, dest);
        if (mounted) setState(() => _vaultReadError = read.error.isEmpty ? null : read.error);
        final json = read.portal;
        if (json == null) return;
        final locks = _reserveLockRows(dest);
        if (locks.isNotEmpty) {
          final prior = json['locks'];
          json['locks'] = [if (prior is List) ...prior, ...locks];
        }
        // Pool can lag the lock that was just signed. A withdraw the replay
        // already netted against a lock row is not that lag.
        reserve.applyRemotePortal(
          dest,
          json,
          lockNotice: _reserveLockNotice != null,
          book: ledger.bookMagic,
        );
        // Design 5.2: the public view names no portal. Stake is this wallet's lock notes.
        ownPortalFigures(reserve, ledger, dest);
        if (keepJoined && p.nanos >= kPiSheNanos) p.joined = true;
        if (!ledger.blankFork) {
          ledger.vaultLockedNanos = reserve.totalLockedNanos;
          ledger.clearSnapshotStakeHold(dest);
        } else {
          ledger.vaultLockedNanos = 0;
          ledger.setReserveHeldNanos(dest, 0);
        }
        ledger.extraMintedNanos = reserve.mintBankNanos;
      }
    } catch (_) {}
    try {
      final p = await pool.mempoolPressure();
      _mempoolDepth = (p['depth'] as num?)?.toInt() ?? _mempoolDepth;
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Widget _vortex(BuildContext context, ShearIdentity ident) {
    final tabs = [
      ...vortices.where(vorticeChipVisible),
      const Vortice(id: '_add', name: 'Add new vortice'),
    ];
    final i = vortexTab.clamp(0, tabs.length - 1);
    final cur = tabs[i];
    final kids = <Widget>[
      const SheText(
        'Vortex  Ω^{μν}',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var n = 0; n < tabs.length; n++)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: ForeignText(tabs[n].name),
                  selected: n == i,
                  onSelected: (_) => setState(() => vortexTab = n),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 8),
    ];
    if (cur.id == '_add') {
      kids.addAll([
        widget.newChain
            ? const SheText(
                'Enter a vortice key (vort1…). This wallet adds a vortice only when the key names code it ships, '
                'checked by its SHA-384 hash. Nothing is downloaded. A vortice never mints SHE.',
                key: Key('vortice-add-copy'),
              )
            : const SheText(
                'Paste a vortice deploy key from the dapp creator. '
                'A valid key names the host; this wallet downloads that dapp and deploys it here. '
                'Third-party vortice cannot mint SHE.',
              ),
        TextField(
          key: const Key('vortice-key'),
          controller: vorticeKeyCtrl,
          decoration: const InputDecoration(labelText: 'Vortice deploy key'),
          minLines: 2,
          maxLines: 4,
          onChanged: (v) {
            if (widget.newChain ? _qrKeyWhole(v) : parseVorticeKey(v) != null) _deployFromKey(v);
          },
          onSubmitted: _deployFromKey,
        ),
        FilledButton(
          onPressed: () => _deployFromKey(vorticeKeyCtrl.text),
          child: const SheText('Add vortice'),
        ),
      ]);
    } else if (cur.id == reserveProgram) {
      return ListView(
        controller: _tabScroll[(widget.newChain ? kV13Tabs : kTabs).indexOf('Vortex')],
        primary: false,
        padding: const EdgeInsets.all(16),
        children: [
          _panel(context, kids),
          const SizedBox(height: 12),
          ..._reservePane(context, ident),
        ],
      );
    } else if (widget.newChain && cur.id == kQrLaunchpadProgram) {
      kids.add(
        QrLaunchpadPanel(
          key: const Key('qr-launchpad-panel'),
          registry: const QrTokenRegistry.unknown(),
          creator: session.launchpadCreator,
          saveCreator: (hex) async {
            session.launchpadCreator = hex;
            await session.persist();
          },
          balanceOf: (tag) {
            final w = _qr;
            if (w == null || w.controller.phase != QrWalletPhase.atTip) return null;
            return w.controller.sync.ledger.spendableOf(tag);
          },
        ),
      );
      kids.add(
        OutlinedButton(
          key: const Key('vortice-remove'),
          onPressed: () => _removeVortice(context, cur),
          child: const SheText('Remove vortice'),
        ),
      );
    } else if (widget.newChain && cur.id == kQrPrivacyVpnProgram) {
      kids.add(
        QrPrivacyVpnPanel(
          key: const Key('qr-privacy-vpn-panel'),
          driver: _privacyVpnDriver(),
        ),
      );
      kids.add(
        OutlinedButton(
          key: const Key('vortice-remove'),
          onPressed: () => _removeVortice(context, cur),
          child: const SheText('Remove vortice'),
        ),
      );
    } else if (cur.id == kRxPrivacyBrowserProgram) {
      kids.add(const RxPrivacyBrowserPane());
      kids.add(
        OutlinedButton(
          key: const Key('vortice-remove'),
          onPressed: () => _removeVortice(context, cur),
          child: const SheText('Remove vortice'),
        ),
      );
    } else if (cur.id == kRpMailProgram) {
      kids.add(const RpMailPane());
      kids.add(
        OutlinedButton(
          key: const Key('vortice-remove'),
          onPressed: () => _removeVortice(context, cur),
          child: const SheText('Remove vortice'),
        ),
      );
    } else {
      kids.addAll([
        ForeignText(cur.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        SheText('Program  ${cur.id}'),
        if (cur.origin != null) SheText('Origin  ${cur.origin}'),
        const SheText(
          'Third-party vortice cannot mint SHE; it must fund its own rewards.',
        ),
        const SheText(
          'Removing it only drops it from this wallet. The vort1 origin the creator published is unchanged.',
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          key: const Key('vortice-remove'),
          onPressed: () => _removeVortice(context, cur),
          child: const SheText('Remove vortice'),
        ),
      ]);
    }
    return _card(kids);
  }

  Future<void> _resistanceStart(BuildContext context) async {
    await _applyResistancePath(context, sidecar.startResistanceNode);
  }

  Future<void> _resistanceStop(BuildContext context) async {
    await _applyResistancePath(context, sidecar.stopResistanceNode);
  }

  Future<void> _applyResistancePath(
    BuildContext context,
    Future<String> Function() run,
  ) async {
    final msg = await run();
    _keepStoredNodeChoice();
    if (!_v12Quiet) await session.persist();
    if (!mounted || !context.mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: SheText(msg.isEmpty ? 'Send path applied' : msg)),
    );
  }

  Future<void> _importViewKey(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => ViewKeyImportDialog(controller: ctrl),
    );
    final raw = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true || !mounted) return;
    if (session.hasStoredWallet && !await viewOnlyStoreForWindow(session.store.path)) {
      if (!mounted || !context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: SheText('A full wallet is already stored here.'),
        ),
      );
      return;
    }
    try {
      final watch = importViewKey(raw);
      ledger.bindViewOnly(watch);
      session.identity = null;
      session.rememberedReserve = null;
      reserve.portals.clear();
      password = '';
      id = ShearIdentity(
        seedHex: '',
        address: watch.address,
        viewKey: watch.viewKey,
        paymentCode: watch.paymentCode,
      );
      unlocked = true;
      setState(() {});
    } on FormatException {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: SheText('That view key was not recognized.')),
      );
    }
  }

  /// W25/W46 (VS P3-2, FUX P3-3): a height is live only once a node answered
  /// in this process: a Flyclient sample that passed, or a read the node
  /// client saw answered. A saved height, or one after a failed sample, never is.
  bool get _heightLive {
    if (!_chromeReady) return false;
    if (widget.newChain) return _qrLiveHeight != null;
    if (_usesFlyclientTip) return _flyOk && _flyTip > 0 && !_flyFailed;
    return !_spendSyncing && (ledger.pool?.nodeLive ?? false);
  }

  /// Closure's sync line. A height shows only once it is live; until then it
  /// says syncing, never a figure.
  String _closureSyncText() =>
      _heightLive ? 'Sync  ${_barHeightText()}' : 'Sync  syncing (not live yet)';

  Widget _closure(BuildContext context, ShearIdentity ident) {
    return _card([
      const SheText(
        'Closure  G_{μν}',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      if (widget.newChain) SheText(kWalletReleaseLine, key: const Key('wallet-version')),
      const SheText(
        'Settings. Every wallet setting is here; the top bar only shows status.',
      ),
      const SizedBox(height: 8),
      const SheText('Link and sync', style: TextStyle(fontWeight: FontWeight.w700)),
      SheText('Link  ${_linkWord()}', key: const Key('closure-link-status')),
      SheText(_closureSyncText(), key: const Key('closure-sync-status')),
      // The old chain's rest-frame shear1, she1 and ssa1 mailbox rows. The new chain's pay
      // code is in Continuum (P3-3).
      if (!widget.newChain) ...[
        const SizedBox(height: 8),
        const SheText(
          'This is your rest-frame shear1. It never goes on the book. '
          'Confirmed SHE settles here. Chain dests are ssa1 mailboxes derived '
          'from this identity; they do not need to be kept after prune.',
        ),
        const SizedBox(height: 8),
        const SheText('shear1 (rest-frame — do not share)'),
        RestFrameAddress(address: ident.address),
        const SizedBox(height: 8),
        const SheText('she1 (public receive ID)'),
        SelectableText(ident.paymentCode, key: const Key('closure-she1')),
        const SheText(
          'Fingerprint only — not payable. Use Continuum Show QR / full she1 to receive.',
          key: Key('closure-she1-fingerprint'),
        ),
      ],
      if (widget.newChain) ...[
        const SizedBox(height: 12),
        ..._qrNodeRows(context),
        // What a node that is not on this device sees: said once on Closure. On the old chain the
        // Connect Bare path below says it; the new chain has no send paths (P2-3).
        const SizedBox(height: 8),
        SheText(
          kRemoteNodeWarning,
          key: const Key('closure-remote-node-warning'),
          style: TextStyle(color: shearMutedOf(context), fontSize: 12),
        ),
      ] else ...[
        const SizedBox(height: 16),
        QrPrivateCodesSection(
          keys: qrKeys,
          codes: qrPrivateCodes,
          tipHeight: qrTipHeight,
          onChanged: (codes) => onQrPrivateCodesChanged?.call(codes),
        ),
      ],
      // The old chain's send paths, node field and Apply. The new chain follows its nodes by
      // itself, so none of them is shown there (P2-3).
      if (!widget.newChain) ...[
        const SizedBox(height: 16),
        SheText(
          'Send path',
          key: const Key('closure-send-path'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        SheText(
          _hostAndroid
              ? 'This phone reads height and confirms coins. It does not start a node.'
              : 'Three paths. Choose one, then Apply. The top bar shows the path that is on.',
        ),
        RadioListTile<ClosureSendMode>(
          key: const Key('closure-send-path-bare'),
          contentPadding: EdgeInsets.zero,
          value: ClosureSendMode.connectBare,
          groupValue: sidecar.pending,
          title: const SheText('Connect Bare'),
          subtitle: const SheText(kConnectBareCopy),
          onChanged: (v) => _selectSendMode(v!),
        ),
        if (sidecar.pending == ClosureSendMode.connectBare) ...[
          if (!widget.newChain) const SheText(kPublicNodeEverySendCopy, key: Key('connect-bare-ip-copy')),
          const SizedBox(height: 16),
          TextField(
            key: const Key('connect-own-node'),
            controller: _ownNodeCtrl,
            decoration: InputDecoration(
              labelText: 'Own node',
              helperText:
                  'Optional. host:port or https://host:port. A bare public host uses https. '
                  'http is only for this machine, a private IP, or a .local name. '
                  'Own node means a node you run, not a public Shear host. '
                  'Empty uses the public node when Public node is on in Settings.',
              errorText: _ownNodeError,
            ),
            onSubmitted: (_) => _saveOwnNode(),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('connect-own-node-save'),
              onPressed: _saveOwnNode,
              child: const SheText('Save node'),
            ),
          ),
        ],
        if (!_hostAndroid)
          RadioListTile<ClosureSendMode>(
            key: const Key('closure-send-path-local'),
            contentPadding: EdgeInsets.zero,
            value: ClosureSendMode.localNode,
            groupValue: sidecar.pending,
            title: const SheText('p2P Node'),
            subtitle: const SheText(kLocalNodeModeCopy),
            onChanged: (v) => _selectSendMode(v!),
          ),
        if (!_hostAndroid)
          RadioListTile<ClosureSendMode>(
            key: const Key('closure-send-path-full'),
            contentPadding: EdgeInsets.zero,
            value: ClosureSendMode.localNodeFull,
            groupValue: sidecar.pending,
            title: const SheText('Full Node'),
            subtitle: const SheText(kLocalNodeFullModeCopy),
            onChanged: (v) => _selectSendMode(v!),
          ),
        FilledButton(
          key: const Key('closure-apply'),
          onPressed: () {
            unawaited(() async {
              sidecar.adoptBookPin(
                genesis: _flyGenesis ?? ledger.chainGenesis,
                magic: ledger.bookMagic,
                trustedTip: _flyOk && _flyTip > 0 ? _flyTip : ledger.sealedHeight,
              );
              final msg = await sidecar.apply();
              ledger.onClosureApply(bookChanged: sidecar.rescanFromGenesis);
              _keepStoredNodeChoice();
              _syncPublicReadsToMode();
              if (_usesPublicNodeNow() && !session.remoteWarningAck) {
                final go = await _confirmPublicIp(context);
                if (!mounted || !go) {
                  ledger.pool?.publicConsent = false;
                  _reserveUnprivateOk = false;
                  return;
                }
                session.remoteWarningAck = true;
                _syncPublicReadsToMode();
              }
              if (!_v12Quiet) {
                Zone.root.run(() {
                  unawaited(_followBalancesAfterApply(ident));
                });
              }
              if (!mounted) return;
              setState(() {});
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: SheText(msg.isEmpty ? 'Send path applied' : msg)),
              );
              if (!_v12Quiet) unawaited(session.persist());
            }());
          },
          child: const SheText('Apply'),
        ),
      ],
      const SizedBox(height: 16),
      const SheText('Settings', style: TextStyle(fontWeight: FontWeight.w700)),
      // The old chain's public-node switch and remote-node line. On the new chain the wallet
      // follows the public Sentinel from first launch by design, so neither is shown (C-1245).
      if (!widget.newChain)
        SwitchListTile(
        key: const Key('settings-public-node'),
        contentPadding: EdgeInsets.zero,
        title: const SheText('Public node'),
        subtitle: widget.newChain ? null : const SheText(kPublicNodeEverySendCopy),
        value: session.publicNodeConsent,
        onChanged: (on) {
          if (on) {
            unawaited(_reserveUnprivateConfirm(context));
          } else {
            unawaited(_revokePublicConsent());
          }
        },
      ),
      if (!widget.newChain)
        SheText(
        session.remoteWarningAck
            ? 'Remote-node warning: accepted.'
            : 'Remote-node warning: not accepted. A node that is not on this device gets no request until you accept it.',
        key: const Key('closure-remote-consent'),
        style: TextStyle(color: shearMutedOf(context), fontSize: 12),
      ),
      // The new chain's sends are not resent at a higher levy, and none asks for one.
      if (!widget.newChain)
        SwitchListTile(
        key: const Key('rbf-every-send'),
        contentPadding: EdgeInsets.zero,
        title: const SheText('RBF every send'),
        subtitle: const SheText(
          'When this is on, a waiting send from this wallet may be resent at a higher levy without asking. Destinations and amounts stay the same. When this is off, each send asks. This choice is on this wallet only.',
        ),
        value: session.rbfEverySend,
        onChanged: (on) {
          setState(() => session.rbfEverySend = on);
          unawaited(session.persist());
        },
      ),
      SwitchListTile(
        key: const Key('settings-dark-mode'),
        contentPadding: EdgeInsets.zero,
        title: const SheText('Dark mode'),
        subtitle: const SheText(
          'Dark mode is set here only. The bar shows the logo, the link, and the block height.',
        ),
        value: _themeMode == ThemeMode.dark,
        onChanged: (_) => _toggleTheme(),
      ),
      _biometricsSwitch(context),
      if (widget.newChain) _minedSwitch('settings-mined'),
      const SizedBox(height: 16),
      MyPoolSetting(
        initialAddress: session.poolAddress,
        postFor: (base) => minerStatsPostFor(ledger, base),
        askRemoteConsent: widget.newChain ? _askFluxPoolConsent : _askFluxRemoteConsent,
        onAddress: (addr) {
          session.poolAddress = addr;
          // Saved when it is set, on the new chain too: a close before the next block, or a
          // backup made next, has the pool the user set.
          if (widget.newChain || !widget.skipPoolSync) unawaited(_persistQuiet());
          // The pickup and the stats follow the pool on the next frame.
          if (mounted) setState(() {});
        },
      ),
      const SizedBox(height: 16),
      const SheText('Password', style: TextStyle(fontWeight: FontWeight.w700)),
      ShearPasswordField(
        key: const Key('closure-password-current'),
        controller: _pwCurrentCtrl,
        label: 'Current password',
      ),
      ShearPasswordField(
        key: const Key('closure-password-new'),
        controller: _pwNewCtrl,
        label: 'New password',
      ),
      ShearPasswordField(
        key: const Key('closure-password-confirm'),
        controller: _pwConfirmCtrl,
        label: 'Confirm new password',
      ),
      if (_pwChangeError != null)
        SheText(
          _pwChangeError!,
          key: const Key('closure-password-error'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      const SizedBox(height: 8),
      FilledButton(
        key: const Key('closure-password-change'),
        onPressed: ledger.viewOnly ? null : () => unawaited(_changePassword()),
        child: const SheText('Change password'),
      ),
      const SizedBox(height: 8),
      // On the new chain the backup carries the seed (the wallet and its pay code come from it)
      // and the Flux state with the new chain's wallet state (ShearSession.fluxBackup).
      if (widget.newChain)
        const SheText(
          'Password seals shewall.bin (AES-256-GCM). Export that file and the '
          'same password restores this wallet, its pay code, and its Flux state '
          'on another device.',
          key: Key('closure-export-copy'),
        )
      else
        const SheText(
          'Password seals shewall.bin (AES-256-GCM). Export that file and the '
          'same password restores this shear1, dests, and this wallet\'s '
          'transactions on another device.',
        ),
      if (widget.newChain)
        const SheText(
          'A wallet restored from a backup does not hand in again what the old '
          'device had not finished. Check History there, and send again what '
          'is missing.',
          key: Key('closure-restore-unsent'),
        ),
      const SizedBox(height: 8),
      FilledButton(
        key: const Key('export-shewall'),
        onPressed: ledger.viewOnly ? null : exportShewallNow,
        child: const SheText('Export shewall.bin'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('import-shewall'),
        onPressed: importShewallNow,
        child: const SheText('Import shewall.bin'),
      ),
      // Both are of the old chain's ledger: its second reading, and its view key, which sees no payment of the
      // new chain.
      if (!widget.newChain) ...[
        const SizedBox(height: 8),
        ListTile(
          key: const Key('chain-reread'),
          title: const SheText(kChainRereadLabel),
          subtitle: const SheText(kChainRereadNote),
          onTap: () => unawaited(_rereadFromChain()),
        ),
        const SizedBox(height: 16),
        const SheText('View key', style: TextStyle(fontWeight: FontWeight.w700)),
        ViewKeyExportPanel(
          warning: kViewKeyWarning,
          spendsNotice: kViewOnlySpendsNotice,
          onExport: () => exportViewKey(ident, acknowledgeWarning: true),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const Key('view-key-import-open'),
          onPressed: () => _importViewKey(context),
          child: const SheText('Watch a view key'),
        ),
      ],
      const SizedBox(height: 16),
      const SheText(kShearAttribution),
      const SizedBox(height: 8),
      TextButton(
        key: const Key('about-licences'),
        onPressed: () => showShearLicenses(context, version: kWalletVersion),
        child: const SheText('About and licences'),
      ),
    ]);
  }
}

/// CONFIRM step owns its field controller until the route is gone.
/// Disposing in the caller races the dialog's exit animation and the
/// TextField rebuilds against a dead controller.
class _ReserveVoteSealDialog extends StatefulWidget {
  const _ReserveVoteSealDialog({required this.levyLine});

  final String levyLine;

  @override
  State<_ReserveVoteSealDialog> createState() => _ReserveVoteSealDialogState();
}

class _ReserveVoteSealDialogState extends State<_ReserveVoteSealDialog> {
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ok = _typed.text == 'CONFIRM';
    return AlertDialog(
      key: const Key('reserve-vote-confirm'),
      title: const SheText('YOUR VOTE WILL BE SEALED'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SheText(
              'You will not be entitled to change your mind before the end of this epoch.\n'
              'Type CONFIRM to continue.',
            ),
            const SizedBox(height: 8),
            SheText(widget.levyLine, key: const Key('reserve-vote-confirm-levy')),
            TextField(
              key: const Key('reserve-vote-confirm-field'),
              controller: _typed,
              maxLines: 1,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'Type CONFIRM'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('reserve-vote-confirm-cancel'),
          onPressed: () => Navigator.pop(context, false),
          child: const SheText('Cancel'),
        ),
        FilledButton(
          key: const Key('reserve-vote-confirm-accept'),
          onPressed: ok ? () => Navigator.pop(context, true) : null,
          child: const SheText('CONFIRM'),
        ),
      ],
    );
  }
}

/// Live camera on Android/iOS/macOS. Windows/Linux have no mobile_scanner
/// plugin: Scan QR (ReceiveQrScanPage, lib/receive_qr_scan.dart) reads a picked picture instead.
bool scanQrUsesLiveCamera() {
  if (kIsWeb) return true;
  return Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
}

/// One π leaf, to the protocol unit (11 decimals), as the Deposit shows it.
final String kPiExactText = sheText(BigInt.from(kPiSheNanos));

/// The Deposit amount line. A lock is exactly one π leaf (Raskul, 25 Oct
/// 14:20, Corrections 1); there is no amount to type.
final String kReserveLockAmountLine = 'Amount: $kPiExactText SHE (a lock is exactly one π)';

/// The Deposit action.
const kReserveLockButton = 'SUBMIT TO RESERVE';
const kReserveLockMaxButton = 'Calculate maximum for me';

/// Under the mining login on Android and iOS: ShearK will not run on phones.
const kPhoneMiningLine = 'Mining is for desktops and servers; ShearK will not run on phones.';

/// R01a D2: the mining dest's certificate for this book, as the 256 hex
/// ShearK takes (--mine-base); empty when the wallet has no spend seed.
String _miningCertHex(ShearLedger ledger, ShearIdentity ident) {
  final cert = ledger.miningCertificate(ledger.bookMagic, ident.address, paymentCode: ident.paymentCode);
  if (cert == null) return '';
  return cert.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// A worker tag: 24 characters of A-Z, a-z, 0-9, _ and -, each drawn from [random]; always
/// one a pool takes ([qrRandomWorkerTag]).
String v13RandomWorkerTag(math.Random random) => qrRandomWorkerTag(random);

/// The Owner's words for a part of the screen that failed to build (19 Dec).
const kShearFaultLine = 'Biometric adherence is slavery, anon.';

/// What is shown in place of a part of the screen that failed to build: one calm line, never the
/// framework's red page of code.
class ShearFaultScreen extends StatelessWidget {
  const ShearFaultScreen({super.key});

  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: Color(0xFF0B1626),
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: SheText(
              kShearFaultLine,
              key: Key('shear-fault-line'),
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFE6F1FF), fontSize: 18, fontWeight: FontWeight.w600, decoration: TextDecoration.none),
            ),
          ),
        ),
      );
}

/// Show [ShearFaultScreen] for a failed build. A debug build also keeps the fault and its stack in
/// the app's own cache folder, so the cause can be read off a test device; a release build keeps
/// nothing.
void installShearFaultScreen() {
  ErrorWidget.builder = (details) => const ShearFaultScreen();
  if (!kDebugMode) return;
  final before = FlutterError.onError;
  var kept = 0;
  FlutterError.onError = (details) {
    before?.call(details);
    if (kept >= 12) return;
    kept += 1;
    try {
      File('${Directory.systemTemp.path}/shear-build-faults.txt').writeAsStringSync(
        '--- $kept\n${details.exceptionAsString()}\n${details.context ?? ''}\n${details.stack ?? ''}\n',
        mode: FileMode.append,
      );
    } catch (_) {}
  };
}
