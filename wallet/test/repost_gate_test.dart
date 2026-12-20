// The merge re-post gate (ShearPoolClient.mayRepostTo; design 2.5, card C-010):
// the identical body goes again only to the node that accepted it, and only
// while that node is still one this client would post to now. Each clause
// has its own case so no clause can be dropped unseen.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_read_sync.dart';

void main() {
  test('own node: only the own node, never a seed or the old base', () {
    final c = ShearPoolClient(baseUrl: 'http://127.0.0.1:9')..useOwnNode('http://127.0.0.1:10');
    c.publicConsent = true;
    expect(c.mayRepostTo('http://127.0.0.1:10'), isTrue);
    expect(c.mayRepostTo('http://127.0.0.1:10/'), isTrue, reason: 'a trailing slash is the same node');
    expect(c.mayRepostTo('http://127.0.0.1:9'), isFalse, reason: 'the pinned base before the switch');
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isFalse, reason: 'consent does not reopen a public seed after an own-node switch');
  });

  test('a public accepting node: only a listed seed, and only under live consent', () {
    final c = ShearPoolClient();
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isFalse, reason: 'no consent');
    c.publicConsent = true;
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isTrue);
    expect(c.mayRepostTo(kPublicNodeSeeds.last), isTrue);
    expect(c.mayRepostTo('https://other.shear.digital'), isFalse, reason: 'a public host the send walk does not use');
    c.publicConsent = false;
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isFalse, reason: 'consent withdrawn');
  });

  test('a pinned node: only the pinned node, never a public seed (a pinned client never posted there)', () {
    final c = ShearPoolClient(baseUrl: 'http://127.0.0.1:9');
    expect(c.mayRepostTo('http://127.0.0.1:9'), isTrue);
    c.publicConsent = true;
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isFalse);
    c.publicConsent = false;
    expect(c.mayRepostTo('http://127.0.0.1:11'), isFalse);
    expect(c.mayRepostTo(kLocalNodeRpc), isFalse, reason: 'the local default is not the pinned node');
    expect(c.mayRepostTo(''), isFalse);
  });

  test('no pin, no own node: the send walk decides (the local node, not another loopback)', () {
    final c = ShearPoolClient();
    expect(c.mayRepostTo(kLocalNodeRpc), isTrue, reason: 'the walk posts to the local node');
    expect(c.mayRepostTo('http://127.0.0.1:12'), isFalse);
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isFalse, reason: 'no consent');
  });

  test('a client pinned to a public host re-posts there only under live consent', () {
    final c = ShearPoolClient(baseUrl: kPublicNodeSeeds.first);
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isFalse, reason: 'no consent');
    c.publicConsent = true;
    expect(c.mayRepostTo(kPublicNodeSeeds.first), isTrue);
  });
}
