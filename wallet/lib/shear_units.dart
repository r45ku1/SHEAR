// SHE amounts are whole units, from the chain to the screen (owner ruling
// C-590, 30 Nov 2026). 1 SHE is 10^11 units. Text is built from the units by
// integer division and remainder, never from a floating-point figure.

/// The decimal digits of one SHE: 1 SHE is 10^11 units.
const int kSheDecimals = 11;

/// The decimals shown in the small font: the last two of the eleven.
const int kSheSmallDecimals = 2;

/// Shown in place of a figure whose units are not known (owner card 30 Nov).
const String kSheUnknown = '—';

final BigInt _perShe = BigInt.from(10).pow(kSheDecimals);

/// The exact SHE text of [units]. A whole figure shows no decimals; any other
/// figure shows all eleven, so no unit is ever cut, rounded or guessed.
String sheText(BigInt units) {
  final p = sheTextParts(units);
  return '${p.lead}${p.small}';
}

/// [sheText] in the two parts the GUI draws: [lead] at the figure's own size
/// and [small], the last two decimals, in the small font. A whole figure has
/// no small part. The two parts joined are always [sheText].
({String lead, String small}) sheTextParts(BigInt units) {
  final neg = units.isNegative;
  final v = units.abs();
  final whole = v ~/ _perShe;
  final frac = v.remainder(_perShe);
  final sign = neg ? '-' : '';
  if (frac == BigInt.zero) return (lead: '$sign$whole', small: '');
  final digits = frac.toString().padLeft(kSheDecimals, '0');
  final cut = kSheDecimals - kSheSmallDecimals;
  return (lead: '$sign$whole.${digits.substring(0, cut)}', small: digits.substring(cut));
}

/// [sheText], or [kSheUnknown] when the units are not known.
String sheTextOrUnknown(BigInt? units) => units == null ? kSheUnknown : sheText(units);
