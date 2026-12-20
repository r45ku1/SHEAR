// Exact SHE amounts for tests (owner ruling C-590: amounts are whole units,
// 1 SHE = 10^11 units; no double holds one). A test writes she('1.5') where
// it used to write the double 1.5.
import 'package:shear_wallet/shear_ledger.dart';

/// The units of a decimal SHE text: she('1.5') is 150000000000 units. The
/// text is parsed exactly ([parseSheDecimalToNanos]); a text that is not an
/// exact amount (more than eleven decimals, an exponent, a sign) throws.
BigInt she(String text) {
  final nanos = parseSheDecimalToNanos(text);
  if (nanos == null) throw ArgumentError.value(text, 'text', 'not an exact SHE amount');
  return BigInt.parse(nanos);
}

/// [n] whole units as a BigInt.
BigInt units(int n) => BigInt.from(n);
