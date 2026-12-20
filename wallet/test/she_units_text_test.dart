// Owner ruling C-590 (30 Nov 2026) and its layout card: a SHE figure's text
// is built from its whole units by integer division and remainder. A whole
// figure shows no decimals; any other figure shows all eleven, the last two
// as the small part. Lanes round 23 (WH23-1, CA-R23-1): the cut from a double
// showed a ninth-digit step the wallet does not hold.
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_units.dart';

BigInt _u(String digits) => BigInt.parse(digits);

void main() {
  test('WH23-1 / CA-R23-1: the lanes\' figures show the units they hold, no step above', () {
    // The double cut showed 100000.000000002 and 100000.000000001.
    expect(sheText(_u('10000000000000199')), '100000.00000000199');
    expect(sheText(_u('10000000000000099')), '100000.00000000099');
    expect(sheTextParts(_u('10000000000000199')), (lead: '100000.000000001', small: '99'));
    expect(sheTextParts(_u('10000000000000099')), (lead: '100000.000000000', small: '99'));
  });

  test('above 2^14 SHE and above 90072 SHE (2^53 units) every unit shows', () {
    expect(sheText(_u('1638400000000001')), '16384.00000000001');
    expect(sheText(_u('9007199254740993')), '90071.99254740993');
    expect(sheText(_u('10000000000000001')), '100000.00000000001');
    expect(sheText(_u('10000000000000003')), '100000.00000000003');
    expect(sheText(_u('10000000000000007')), '100000.00000000007');
    // Above a 64-bit count too: the text is the units, at any size.
    expect(sheText(_u('18446744073709551617')), '184467440.73709551617');
  });

  test('a whole figure stays whole', () {
    expect(sheText(_u('10000000000000000')), '100000');
    expect(sheTextParts(_u('10000000000000000')), (lead: '100000', small: ''));
    expect(sheText(_u('100000000000')), '1');
    expect(sheText(BigInt.zero), '0');
  });

  test('a figure with a fraction shows all eleven decimals', () {
    expect(sheText(_u('150000000000')), '1.50000000000');
    expect(sheTextParts(_u('150000000000')), (lead: '1.500000000', small: '00'));
    expect(sheText(BigInt.one), '0.00000000001');
    expect(sheTextParts(BigInt.one), (lead: '0.000000000', small: '01'));
    expect(sheText(_u('100000001000')), '1.00000001000');
    expect(sheText(_u('99999999999')), '0.99999999999');
  });

  test('the two parts joined are the full text, for every size and sign', () {
    for (final digits in ['1', '99', '100', '12345678901', '100000000000', '314159265358979', '-150000000000', '-1']) {
      final u = _u(digits);
      final p = sheTextParts(u);
      expect('${p.lead}${p.small}', sheText(u));
      expect(p.small.length, anyOf(0, kSheSmallDecimals));
    }
    expect(sheText(_u('-150000000000')), '-1.50000000000');
    expect(sheText(_u('-1')), '-0.00000000001');
  });

  test('unknown units show no figure', () {
    expect(sheTextOrUnknown(null), kSheUnknown);
    expect(kSheUnknown, '—');
    expect(sheTextOrUnknown(_u('150000000000')), '1.50000000000');
  });
}
