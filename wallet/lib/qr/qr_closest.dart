// The public Sentinel endpoint an Add Node screen offers (C-1094). There is one (Owner decision,
// 22 Dec 2026), so nothing is dialled to find the closest. The user can type a different node.

/// The node of Shear that every wallet may follow.
const List<String> qrPublicSentinelHosts = ['shear.digital'];

/// The public dial. shear.digital answers a wallet on this port.
const int qrPublicSentinelPort = 443;

// What the list offered up to v11.2.1 beside it. These names do not resolve and never will.
const Set<String> _retired = {'p2pa.shear.digital:443', 'p2pb.shear.digital:443', 'p2pc.shear.digital:443'};

/// The nodes a wallet file names (host:port), without the public ones that are no longer offered: the
/// wallet follows the list's node in their place. Every other one is the user's own, and is kept.
List<String> qrNodesKept(Iterable<String> saved) => [
      for (final node in saved)
        if (!_retired.contains(node.trim().toLowerCase())) node,
    ];
