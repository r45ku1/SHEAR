// One shared mark for a nonce search. Byte 0 ends the search. Bytes 8 to 15 are the
// count of hashes finished so far, as a little-endian integer, when the mark is 16 bytes.
// Every event that ends a search sets byte 0 here and nowhere else.

export function searchMark() {
  return new Uint8Array(new SharedArrayBuffer(16));
}

export function endSearch(mark) {
  if (mark && mark[0] === 0) mark[0] = 1;
}

export function readFinished(mark) {
  if (!mark || mark.byteLength < 16) return 0;
  const n = new DataView(mark.buffer, mark.byteOffset, mark.byteLength).getBigUint64(8, true);
  const max = BigInt(Number.MAX_SAFE_INTEGER);
  if (n > max) return Number.MAX_SAFE_INTEGER;
  return Number(n);
}

// While a search runs, end it as soon as the caller says it is no longer of use.
export function watchSearch(mark, shouldEnd) {
  const timer = setInterval(() => {
    if (shouldEnd()) endSearch(mark);
  }, 20);
  if (typeof timer.unref === 'function') timer.unref();
  return () => clearInterval(timer);
}

// Add only the hashes finished since the last read. The last call books whatever remains.
export function pumpHashes(mark, book) {
  let seen = 0;
  const take = (total) => {
    const n = Number.isSafeInteger(total) && total >= 0 ? total : readFinished(mark);
    if (n > seen) {
      book(n - seen);
      seen = n;
    }
  };
  const timer = setInterval(() => take(null), 200);
  if (typeof timer.unref === 'function') timer.unref();
  return (total) => {
    clearInterval(timer);
    take(total);
  };
}
