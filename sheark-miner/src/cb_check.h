#ifndef SHEAR_CB_CHECK_H
#define SHEAR_CB_CHECK_H

/* R37: the miner's check of a job's coinbase before it hashes. Not consensus.
 * The reference is pool/src/job_witness.js checkJobCoinbase; both read
 * crypto/vectors/job_witness_v1.json and must give the same verdict. */

#include <stddef.h>

typedef enum {
  CB_OK = 0,
  CB_MINE_BASE,       /* the miner's own inputs do not fit, or a mineReg entry under its key is not its certificate */
  CB_NO_PROOF,        /* no witness, or a part of it is missing */
  CB_PROOF,           /* the witness does not give the header's merkle root */
  CB_FORM,            /* the text is not a canonical coinbase in the miner's grammar */
  CB_LABEL,           /* a row for this dest20 has another label or no key */
  CB_NOT_PAID,        /* solo: no pot row for this dest20 */
  CB_FINDER_NOT_MINE  /* pool: finder-fee rows pay one dest, not mine (2+ distinct dests: the work split, pass) */
} cb_verdict;

#define CB_HEADER_LEN 128
#define CB_CERT_LEN 128
#define CB_MAX_DEPTH 64

typedef struct {
  const unsigned char *header;     /* the header the miner would hash */
  size_t header_len;
  const char *core_hex;            /* 64 lower-case hex, or NULL when the witness has none */
  const char *body;                /* the canonical text as received, or NULL */
  size_t body_len;
  const char *const *branch_hex;   /* merkle siblings of leaf 0, each 64 lower-case hex */
  size_t branch_n;
  int has_branch;                  /* 0 when the witness has no branch list */
  const unsigned char *dest20;     /* the miner's own dest20, or NULL */
  const unsigned char *note_commit;/* the label of that dest20 (32 bytes) */
  const unsigned char *cert;       /* the miner's own certificate, or NULL */
  size_t cert_len;
  int solo;                        /* the miner's own flag: 1 solo node, 0 pool */
} cb_job;

cb_verdict cb_check_job(const cb_job *job);

/* The reason as the pool and the operator see it: "ok", "mine_base", ... */
const char *cb_verdict_name(cb_verdict v);

#endif
