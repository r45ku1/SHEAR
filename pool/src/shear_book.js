// Which book this Shear pool will start. The rules are crypto/qr. Any other book is refused.
import { QR_NETWORKS, QR_REGTEST_NAME } from '../../crypto/qr/params.js';

export const SHEAR_LOCK_BOOKS = Object.freeze([
  QR_NETWORKS.testnet.name,
  QR_NETWORKS.mainnet.name,
  QR_REGTEST_NAME,
]);

export function poolBookVerdict(name) {
  const book = String(name ?? '');
  if (!SHEAR_LOCK_BOOKS.includes(book)) return { ok: false, reason: 'book_refused' };
  return { ok: true, book };
}
