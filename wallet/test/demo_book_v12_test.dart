import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_identity.dart';

void main() {
  test('the demo runs only behind the define and only on the regtest book', () {
    expect(demoActionsAllowed(define: false, book: kRegtestBookMagic), isFalse);
    expect(demoActionsAllowed(define: true, book: kBookMagic), isFalse);
    expect(demoActionsAllowed(define: true, book: 'shear-mainnet'), isFalse);
    expect(demoActionsAllowed(define: true, book: kRegtestBookMagic), isTrue);
  });
}
