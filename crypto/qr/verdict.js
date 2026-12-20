// A refusal that is no verdict on the block: this node could not make a hash (`pow_error`, also
// for a share the block commits or seats, `seat:pow_error`: C-1005, SY-28 A item 6), a
// verifier gave no verdict (`...:verifier_error`), or a header is ahead of this node's clock
// (`block_time_ahead`, `share_time_ahead`). The same block may hold when it is asked again, so
// nothing is remembered against it and nothing of a chain is given up for it (QNode), and a
// supply replay gives no answer for it (supply.js).
export const noVerdict = (reason) => typeof reason === 'string' && (/(^|:)pow_error$/.test(reason) || /:verifier_error$/.test(reason) || /_time_ahead$/.test(reason));
