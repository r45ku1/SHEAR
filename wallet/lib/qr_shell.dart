// The wallet's screens on the new chain (owner ruling PL-9 B; C-1070, C-1071, C-1048; C-1099):
// one tab for every function, over the Misty Harbour background, dark or light, with the network
// named in the corner. Spendable is the first tab.
//
// - Spendable: the figure a send can use, first on its tab: a number only once the wallet has
//   checked the chain to the node's tip (lib/qr/qr_wallet_controller.dart), else the words saying
//   why not. Claimable sits under it: the mined credits this wallet can claim, on the same rule.
// - Receive: the she1 pay code. Mining: the shc1 claim tag a miner mines to. Until the wallet is
//   at the tip, that tab is the coin loader with how far the check has come.
// - Codes: the private codes.
// - Closure: the node followed, the wallet's own settings, Import mined shares, licences. A desktop
//   build may also pass the miner's shares file and the wallet reads it.
//
// Checked by test/qr_shell_test.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'shear_theme.dart';
import 'qr/qr_claim_tag_text.dart';
import 'qr/qr_keys.dart';
import 'qr/qr_networks.dart';
import 'qr/qr_open_wallet.dart';
import 'qr/qr_pay_code.dart';
import 'qr/qr_private_codes.dart';
import 'qr/qr_suite.dart';
import 'qr/qr_wallet_controller.dart';
import 'qr_private_codes_section.dart';
import 'receive_qr_animated.dart';
import 'she_figure.dart';
import 'shear_coin_loader.dart';
import 'shear_licenses.dart';

const List<String> kQrTabs = ['Spendable', 'Receive', 'Mining', 'Codes', 'Closure'];

/// The corner label of the public testnet (C-1048); sentinel/src/config.js says the same.
const String kQrTestnetLabel = "Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks)";
const String kQrRegtestLabel = 'Developer chain (regtest)';

/// The banner of mainnet, on every platform: these words exactly, and no testnet wording.
const String kQrMainnetLabel = 'SHE IS PRIVATE';

/// The corner label of the chain called `name`; a developer chain's when none is open.
String qrCornerLabel(String? name) {
  if (name == qrPublicNetworkName('mainnet')) return kQrMainnetLabel;
  if (name == qrPublicNetworkName('testnet')) return kQrTestnetLabel;
  return kQrRegtestLabel;
}

/// How votes work, as the Reserve page says it, with the epoch of the chain called `name`.
String qrVoteCopy(String name) {
  const votes = 'A π lock is one vote. A 5.17σ lock is two votes, cast by two hidden ballot tags.';
  const ballot = 'One ballot: the hash bonus.';
  if (name == qrPublicNetworkName('testnet')) return '$votes On this testnet an epoch is 4 days. $ballot';
  if (name == qrPublicNetworkName('mainnet')) return '$votes On mainnet an epoch is 150 days. $ballot';
  return '$votes $ballot';
}

class QrShell extends StatefulWidget {
  const QrShell({
    super.key,
    required this.wallet,
    required this.cornerLabel,
    required this.version,
    this.settings = const [],
    this.startFollowing = true,
    this.minedSharesPath,
  });

  final QrOpenWallet wallet;
  final String cornerLabel;
  final String version;

  /// The wallet's own settings for Closure (password, theme, lock), built by the app.
  final List<Widget> settings;

  /// Follow the chain on a timer (off in tests, which drive the rounds).
  final bool startFollowing;

  /// The miner's shares file, when a desktop build knows where that miner writes it. The phone
  /// imports the file from Closure instead. Null reads nothing.
  final String? minedSharesPath;

  @override
  State<QrShell> createState() => _QrShellState();
}

class _QrShellState extends State<QrShell> {
  int tab = 0;
  String? _payCode;
  String? _claimTag;
  String? _sharesNote;

  String get _payCodeText => _payCode ??= qrEncodePayCode(qrMainPayCode(_keys, addressIndex: 0));
  String get _claimTagText => _claimTag ??= qrEncodeClaimTag(qrClaimKeyTag(qrClaimKeySecret(_keys.sk)));

  QrWalletController get _c => widget.wallet.controller;
  QrWalletKeys get _keys => widget.wallet.keys;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    if (widget.startFollowing) _c.start();
    final path = widget.minedSharesPath;
    if (path != null) unawaited(_importSharesText(File(path).readAsString()));
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _importSharesText(Future<String> text) async {
    try {
      await _c.importMinedShares(await text);
      _sharesNote = 'Mined shares imported';
    } on QrError {
      _sharesNote = 'That file is not this wallet\'s mined shares';
    } catch (_) {
      _sharesNote = 'The mined shares file could not be read';
    }
    _changed();
  }

  Future<void> _pickShares() async {
    try {
      final picked = await FilePicker.platform.pickFiles(withData: true);
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.single;
      final bytes = file.bytes;
      final Future<String> text;
      if (bytes != null) {
        text = Future.value(utf8.decode(bytes));
      } else if (file.path != null) {
        text = File(file.path!).readAsString();
      } else {
        _sharesNote = 'The mined shares file could not be read';
        _changed();
        return;
      }
      await _importSharesText(text);
    } catch (_) {
      _sharesNote = 'The mined shares file could not be read';
      _changed();
    }
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    _c.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [_balance, _receive, _mining, _codes, _closure];
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: Image.asset(mistyHarbourAssetFor(Theme.of(context).brightness, MediaQuery.sizeOf(context)), fit: BoxFit.cover, gaplessPlayback: true, excludeFromSemantics: true),
          ),
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(widget.cornerLabel, key: const Key('qr-corner'), style: Theme.of(context).textTheme.labelSmall),
                ),
                Expanded(child: pages[tab](context)),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: [
          for (final t in kQrTabs) NavigationDestination(key: Key('qr-tab-$t'), icon: const SizedBox.shrink(), label: t),
        ],
      ),
    );
  }

  Widget _balance(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final h = _c.sync.ledger.height;
    return ListView(
      key: const Key('qr-balance'),
      padding: const EdgeInsets.all(16),
      children: [
        Text('Spendable', style: t.titleMedium),
        SheText(qrSpendableFigure(_c), key: const Key('qr-spendable'), style: t.headlineMedium),
        const SizedBox(height: 12),
        Text('Claimable', style: t.titleMedium),
        SheText(qrClaimableFigure(_c), key: const Key('qr-claimable'), style: t.titleLarge),
        if (qrClaimingLine(_c) case final claiming?) Text(claiming, key: const Key('qr-claiming'), style: t.bodySmall),
        if (qrSelfMergeLine(_c) case final merging?) Text(merging, key: const Key('qr-self-merge'), style: t.bodySmall),
        if (qrCoinGoalLine(_c) case final merging?) Text(merging, key: const Key('qr-goal-merge'), style: t.bodySmall),
        const SizedBox(height: 12),
        Text(_followLine(h), key: const Key('qr-follow'), style: t.bodySmall),
        // Asked before the older blocks are read from a public node (Owner, 25 Dec 2026).
        if (_c.askPublicCheck)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const Key('qr-ask-public-check'),
              onPressed: () => unawaited(_c.allowPublicCheck()),
              child: const Text(kQrAskPublicCheckButton),
            ),
          ),
        if (widget.wallet.startedAgain != null)
          Text(
              widget.wallet.startedAgain == 'qr_state_chain'
                  ? 'The saved wallet state was of another chain, so this wallet reads this chain from its start.'
                  : 'The saved wallet state did not check, so this wallet reads this chain from its start.',
              key: const Key('qr-started-again'), style: t.bodySmall),
      ],
    );
  }

  String _followLine(int height) {
    // Asked in every state, also before the first dial of a wallet opened again.
    if (_c.askPublicCheck) return _c.publicCheckQuestion;
    // Said in every state: until the owner acts, this wallet is in no file.
    if (_c.saveFault == kQrSaveMetOther) return qrSaveFaultNote(_c).trim();
    switch (_c.phase) {
      case QrWalletPhase.atTip:
        return 'Checked to block $height, the tip of ${_c.node?.ownMachine == true ? 'the node on this machine' : 'the node followed'}.${qrSaveFaultNote(_c)}';
      case QrWalletPhase.noNode:
        return _c.lastFault == null ? 'No node answers.' : 'No node answers (${_c.lastFault}).';
      case QrWalletPhase.syncing:
        return qrSyncingLine(_c);
      case QrWalletPhase.starting:
        return 'Looking for a node.';
    }
  }

  Widget _loading(String key) {
    final tip = _c.nodeTip;
    return ShearCoinLoader(
      key: Key(key),
      progress: tip == null || tip <= 0 ? null : (_c.sync.ledger.height / tip).clamp(0, 1).toDouble(),
      onBack: () => setState(() => tab = 0),
    );
  }

  Widget _receive(BuildContext context) {
    if (_c.phase != QrWalletPhase.atTip) return _loading('qr-receive-loading');
    final t = Theme.of(context).textTheme;
    final code = _payCodeText;
    return ListView(
      key: const Key('qr-receive'),
      padding: const EdgeInsets.all(16),
      children: [
        Text('Receive', style: t.titleMedium),
        const Text('Give this pay code to whoever pays you. Each payment to it is a new private note.'),
        const SizedBox(height: 8),
        // C-1273: the pay code as a loop of small QR codes a phone camera reads off a screen.
        Center(child: ReceiveQrAnimated(key: const Key('qr-pay-code-qr'), code: code)),
        _copyRow(context, 'qr-pay-code', 'Pay code ${qrPayCodeFingerprint(code)}', code),
      ],
    );
  }

  Widget _mining(BuildContext context) {
    if (_c.phase != QrWalletPhase.atTip) return _loading('qr-mining-loading');
    final t = Theme.of(context).textTheme;
    final tag = _claimTagText;
    return ListView(
      key: const Key('qr-mining'),
      padding: const EdgeInsets.all(16),
      children: [
        Text('Mining', style: t.titleMedium),
        const Text('Give this claim tag to ShearK or a pool. Mined shares are claimed to this wallet with it.'),
        _copyRow(context, 'qr-claim-tag', tag, tag),
      ],
    );
  }

  Widget _codes(BuildContext context) {
    return ListView(
      key: const Key('qr-codes'),
      padding: const EdgeInsets.all(16),
      children: [
        QrPrivateCodesSection(
          keys: _keys,
          codes: _c.sync.ledger.codes,
          tipHeight: _c.phase == QrWalletPhase.atTip ? _c.sync.ledger.height : null,
          onChanged: (QrPrivateCodes _) {
            unawaited(_c.codesChanged());
            _changed();
          },
        ),
      ],
    );
  }

  Widget _copyRow(BuildContext context, String key, String shown, String copied) => Row(
        children: [
          Expanded(child: SelectableText(shown, key: Key('$key-text'), maxLines: 2)),
          IconButton(
            key: Key('$key-copy'),
            tooltip: 'Copy',
            icon: const Icon(Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: copied));
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
            },
          ),
        ],
      );

  Widget _closure(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final node = _c.node;
    return ListView(
      key: const Key('qr-closure'),
      padding: const EdgeInsets.all(16),
      children: [
        Text('Node', style: t.titleMedium),
        Text(node == null ? 'None yet.' : '${node.host}:${node.port}${node.ownMachine ? ' (this machine)' : ''}', key: const Key('qr-node')),
        const SizedBox(height: 16),
        ...widget.settings,
        const SizedBox(height: 16),
        TextButton(
          key: const Key('qr-import-shares'),
          onPressed: () => unawaited(_pickShares()),
          child: const Text('Import mined shares'),
        ),
        if (_sharesNote != null) Text(_sharesNote!, key: const Key('qr-shares-note'), style: t.bodySmall),
        const SizedBox(height: 16),
        TextButton(
          key: const Key('qr-licences'),
          onPressed: () => showShearLicenses(context, version: widget.version),
          child: const Text('About and licences'),
        ),
      ],
    );
  }
}
