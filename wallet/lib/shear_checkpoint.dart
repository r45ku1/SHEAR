/// False: a block of mainnet is pinned in [kReleaseCheckpoint]. Tests install a fixture.
const bool kCheckpointIsPlaceholder = false;

/// False: mainnet has blocks and one is pinned, so a release build with no pin shows the
/// checkpoint-missing screen. (Before mainnet had blocks this was true and a build started
/// without a pin, Owner ruling D3.)
const bool kCheckpointAwaitsChain = false;

/// The genesis header time of mainnet in milliseconds (2026-12-21T00:00:00Z, Owner ruling D1):
/// the anchor time a pin of mainnet must name. [releaseCheckpointReady] is false while this is 0.
const int kV12GenesisMs = 1797811200000;

/// Consensus ASERT anchor height. chain.js headerLinkReason uses 1.
const int kConsensusAnchorHeight = 1;

/// GENESIS_BITS_PACKED. 17 bits in Q16.16. The day-0 difficulty seed of the public networks.
const int kConsensusAnchorBits = 17 * 65536;

/// Shipped pin: block 224 of shear-mainnet-q1, as every public node served it on 21 Dec 2026
/// (security audit #1). A wallet does not follow a chain whose block 224 has another id.
/// crypto/vectors/qr_mainnet_checkpoint.json holds headers 1 to 224, and
/// test/qr_release_checkpoint_test.dart checks this pin against them. Do not put a host header here.
const CheckpointPin kReleaseCheckpoint = CheckpointPin(
  network: 'shear-mainnet-q1',
  height: 224,
  hashHex: 'b49892d72141c0521c916f6e041d43ab6b3f2dbe11ed7b93f9618116832edec178b5b6949065e0c473008a66dff2dd83',
  timeMs: 1797856500001,
  bits: 884463,
  anchorHeight: kConsensusAnchorHeight,
  anchorTimeMs: kV12GenesisMs,
  anchorBits: kConsensusAnchorBits,
  priorTimesMs: <int>[
    1797856320001, 1797856380000, 1797856380001, 1797856380002, 1797856380003,
    1797856440000, 1797856440001, 1797856440002, 1797856440003, 1797856500000,
  ],
  genesisHashHex: 'cd81cb4d46e7d662d032de67d477fcd47c639080c9a5c84c94256e977918983f1393ff8e4eb3fefe4ab00b1084a8d6ab',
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

/// Whether a build must stop at the checkpoint-missing screen. Debug and tests (`product`
/// false) never do. A product build does when it has no shippable pin, unless the chain has no
/// blocks to pin yet (`awaitsChain`).
bool releaseCheckpointBlocksStart({required bool product, bool awaitsChain = kCheckpointAwaitsChain, CheckpointPin? pin}) {
  if (!product || awaitsChain) return false;
  return !releaseCheckpointReady(pin);
}

/// Release startup. Debug and tests keep the normal shell.
/// A product build that must have a pin and has none shows [CheckpointMissingApp] instead of throwing.
bool releaseCheckpointMissing() => releaseCheckpointBlocksStart(product: const bool.fromEnvironment('dart.vm.product'));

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
