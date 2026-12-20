/// False since the v11 cut: [kReleaseCheckpoint] is a real pin (Owner GO, C-1225).
/// A release build shows the checkpoint-missing screen while this is true.
const bool kCheckpointIsPlaceholder = false;

/// The genesis header time of the live testnet in milliseconds (2026-12-20T00:25:00Z).
/// [releaseCheckpointReady] is false while this is 0.
const int kV12GenesisMs = 1797726300000;

/// Consensus ASERT anchor height. chain.js headerLinkReason uses 1.
const int kConsensusAnchorHeight = 1;

/// GENESIS_BITS_PACKED. 17 bits in Q16.16. The day-0 difficulty seed of the public networks.
const int kConsensusAnchorBits = 17 * 65536;

/// Shipped pin: block 11 of the live testnet `shear-testnet-q1`, as the Owner approved it
/// (C-1225). Ids are the new chain's 48-byte SHA-384 header ids. The new-chain wallet refuses
/// a chain whose block 11 is not this one (qr/qr_wallet_sync.dart). Do not put a host header here.
const CheckpointPin kReleaseCheckpoint = CheckpointPin(
  network: 'shear-testnet-q1',
  height: 11,
  hashHex: 'ba75e6c026495e397d48c544c340914b11837a746a3ecf5cb09257541ad3d57234e11c002591f31b1685212f369a4066',
  timeMs: 1797733018092,
  bits: 1061259,
  anchorHeight: 1,
  anchorTimeMs: 1797726300000,
  anchorBits: 17 * 65536,
  priorTimesMs: <int>[
    1797728051338,
    1797729645263,
    1797729751767,
    1797730146749,
    1797730348589,
    1797730774952,
    1797730860145,
    1797731180603,
    1797731504549,
    1797733006568,
  ],
  genesisHashHex: 'f39e539f915c74e6949a7aa16730d373c4781bc823ebc2863c027015356a1eec01d2645b5d108d555b6a261b2eafeabb',
);

/// The genesis time the old-chain ledger (shear_ledger.dart) holds the anchor of a pin to.
/// That chain was never cut: its time is known only when the shipped pin is an old-chain pin
/// (32-byte ids). [kV12GenesisMs] is the genesis time of the new chain and binds no old-chain pin.
int get kOldChainGenesisMs => checkpointIdBytes(kReleaseCheckpoint) == 32 ? kV12GenesisMs : 0;

/// One release checkpoint. The hash is the block id. The anchor is the ASERT
/// state the next header is checked against. [priorTimesMs] is the ten header
/// times before this block, oldest first, so median-time-past has 11 samples.
/// On the old chain [genesisHashHex] is the hash of the chain's height-1 block,
/// the one every spend signature names: the wallet computes that hash from
/// header 1 itself, and when this is set the two must be equal or the wallet
/// does not sign. On the new chain it is the genesis header id the book id is
/// made of. A shipped pin must carry it ([releaseCheckpointReady]).
/// Ids are 32 bytes on the old chain and 48 on the new one ([checkpointIdBytes]);
/// one pin never mixes the two, and only a new-chain pin may ship.
class CheckpointPin {
  const CheckpointPin({
    required this.network,
    required this.height,
    required this.hashHex,
    required this.timeMs,
    required this.bits,
    required this.anchorHeight,
    required this.anchorTimeMs,
    required this.anchorBits,
    required this.priorTimesMs,
    this.genesisHashHex = '',
  });

  /// The genesis hash, as wide as [hashHex]. Empty when the pin does not name it.
  final String genesisHashHex;

  final String network;
  final int height;
  final String hashHex;
  final int timeMs;
  final int bits;
  final int anchorHeight;
  final int anchorTimeMs;
  final int anchorBits;
  final List<int> priorTimesMs;
}

bool _hexOf(String hex, int bytes) {
  if (hex.length != 2 * bytes) return false;
  for (var i = 0; i < hex.length; i++) {
    final c = hex.codeUnitAt(i);
    final digit = c >= 48 && c <= 57;
    final lower = c >= 97 && c <= 102;
    final upper = c >= 65 && c <= 70;
    if (!digit && !lower && !upper) return false;
  }
  return true;
}

/// How wide the ids of [pin] are: 48 bytes on the new chain (SHA-384 header
/// ids), 32 on the old one, 0 when [CheckpointPin.hashHex] is neither.
int checkpointIdBytes(CheckpointPin pin) {
  if (_hexOf(pin.hashHex, 48)) return 48;
  if (_hexOf(pin.hashHex, 32)) return 32;
  return 0;
}

/// A pin a release can ship. The placeholder fails this.
/// The ASERT anchor is consensus: height 1 and [kConsensusAnchorBits].
bool checkpointPinWellFormed(CheckpointPin pin) {
  if (pin.network.isEmpty || pin.height < 11) return false;
  final idBytes = checkpointIdBytes(pin);
  if (idBytes == 0) return false;
  if (pin.timeMs <= 0 || pin.bits < 65536) return false;
  final pinBits = pin.bits / 65536;
  if (pinBits < 4 || pinBits > 256) return false;
  if (pin.anchorHeight != kConsensusAnchorHeight) return false;
  if (pin.anchorTimeMs <= 0 || pin.anchorBits != kConsensusAnchorBits) return false;
  if (pin.priorTimesMs.length != 10) return false;
  var prev = 0;
  for (final t in pin.priorTimesMs) {
    if (t <= prev) return false;
    prev = t;
  }
  if (pin.priorTimesMs.last >= pin.timeMs) return false;
  // A named genesis hash is as wide as the block id. Anything else is not a pin.
  if (pin.genesisHashHex.isNotEmpty && !_hexOf(pin.genesisHashHex, idBytes)) return false;
  return true;
}

/// True when [pin] may ship: not a placeholder, well formed, a new-chain pin
/// (48-byte ids), and its anchor time is the published genesis millisecond.
bool releaseCheckpointReady([CheckpointPin? pin]) {
  final got = pin ?? kReleaseCheckpoint;
  if (kCheckpointIsPlaceholder || !checkpointPinWellFormed(got)) return false;
  if (kV12GenesisMs <= 0 || got.anchorTimeMs != kV12GenesisMs) return false;
  // A release is of the new chain, and names its genesis.
  if (checkpointIdBytes(got) != 48 || !_hexOf(got.genesisHashHex, 48)) return false;
  return true;
}

/// Throws when the shipped pin is missing or malformed. Release CI calls this.
void requireReleaseCheckpoint([CheckpointPin? pin]) {
  if (!releaseCheckpointReady(pin)) throw StateError('checkpoint_pin');
}

/// Release startup. Debug and tests keep the normal shell.
/// A product build with no pin shows [CheckpointMissingApp] instead of throwing.
bool releaseCheckpointMissing() {
  if (!const bool.fromEnvironment('dart.vm.product')) return false;
  return !releaseCheckpointReady();
}

/// A pin handed to the credit worker, which checks the same chain from it.
Map<String, Object> checkpointPinToJson(CheckpointPin pin) => {
      'network': pin.network,
      'height': pin.height,
      'hashHex': pin.hashHex,
      'timeMs': pin.timeMs,
      'bits': pin.bits,
      'anchorHeight': pin.anchorHeight,
      'anchorTimeMs': pin.anchorTimeMs,
      'anchorBits': pin.anchorBits,
      'priorTimesMs': List<int>.from(pin.priorTimesMs),
      if (pin.genesisHashHex.isNotEmpty) 'genesisHashHex': pin.genesisHashHex,
    };

/// Null unless every field is there and the pin is well formed.
CheckpointPin? checkpointPinFromJson(Map<String, dynamic> j) {
  try {
    final pin = CheckpointPin(
      network: j['network'] as String,
      height: (j['height'] as num).toInt(),
      hashHex: j['hashHex'] as String,
      timeMs: (j['timeMs'] as num).toInt(),
      bits: (j['bits'] as num).toInt(),
      anchorHeight: (j['anchorHeight'] as num).toInt(),
      anchorTimeMs: (j['anchorTimeMs'] as num).toInt(),
      anchorBits: (j['anchorBits'] as num).toInt(),
      priorTimesMs: [for (final t in j['priorTimesMs'] as List) (t as num).toInt()],
      genesisHashHex: (j['genesisHashHex'] as String?) ?? '',
    );
    return checkpointPinWellFormed(pin) ? pin : null;
  } catch (_) {
    return null;
  }
}
