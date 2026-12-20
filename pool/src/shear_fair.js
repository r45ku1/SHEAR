// Per-connection fair share of serving space and checking time. There is no ban list.
// A slow reader keeps its connection. A connection that sends more than its share with no
// line, or a line that is not the protocol, is hung up and may connect again.

export const SERVE_BUDGET = 1 << 20;
export const CHECK_BUDGET_MS = 1000;

export function fairServeBytes(live) {
  if (!Number.isInteger(live) || live < 1) throw new Error('fair_live');
  return Math.floor(SERVE_BUDGET / live);
}

export function fairCheckMs(live) {
  if (!Number.isInteger(live) || live < 1) throw new Error('fair_live');
  return Math.floor(CHECK_BUDGET_MS / live);
}
