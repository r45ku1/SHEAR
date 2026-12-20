#ifndef SHEARK_HASH_H
#define SHEARK_HASH_H

#include <stddef.h>
#include <stdint.h>

#define SHEAR_HEADER_LEN 128
#define SHEAR_PERSONAL "ShearHash-v3"
#define SHEAR_KEY_PERSONAL "ShearHash-v3/key"
#define SHEAR_RX_SALT "ShearHash-v3/rx"
#define SHEAR_ALGO "ShearHash"
#define SHEAR_CLIENT "ShearHash"
#define SHEAR_MINER_NAME "ShearK-Miner"
#define SHEAR_VERSION "3.1"
#define SHEAR_MAGIC "shear-regtest-q1"
#define SHEAR_RX_CACHE_MIB 128

#ifdef __cplusplus
extern "C" {
#endif

void shear_hash_hex(const unsigned char hash[32], char hex[65]);
void shear_set_nonce(unsigned char header[SHEAR_HEADER_LEN], uint64_t nonce);
void shear_key(const unsigned char header[SHEAR_HEADER_LEN], unsigned char k[32]);
#define SHEAR_KEY_NOT_LIVE 2
/* 0: out is ShearHash-v3(header). SHEAR_KEY_NOT_LIVE: that key is not the live
 * dataset, and the live dataset was not rebuilt. -1: hard failure. A non-zero
 * return leaves out all zeros and must not be submitted. */
int shear_hash(const unsigned char header[SHEAR_HEADER_LEN], unsigned char out[32]);
/* 1 when a queued share for share_gen may still be submitted at live_gen.
 * age_ms is how long ago live_gen became current. N-1 is kept while
 * age_ms < SHEAR_N1_GRACE_MS, the pool's PREV_JOB_GRACE_MS. */
#define SHEAR_N1_GRACE_MS 12000
int shear_n1_share_kept(int share_gen, int live_gen, long long age_ms);
/* Cancel an in-flight dataset prep, join it, free a prep pair, and return.
 * Must not block on a full build. 1 when a prep was building or ready (now
 * stopped and freed), 0 when there was none. */
int shear_hash_shutdown(void);
/* The miner refuses a header whose key is not its live (or committed) dataset
 * (SHEAR_KEY_NOT_LIVE); off by default, so the node addon and the wallet,
 * which build this file too, hash every header with its own key. */
void shear_set_live_key_only(int on);
/* 1 when the refusal above is on. */
int shear_live_key_only(void);
int shear_bind(const unsigned char header[SHEAR_HEADER_LEN]);
int shear_prepare(const unsigned char header[SHEAR_HEADER_LEN]);
int shear_epoch_ready(const unsigned char header[SHEAR_HEADER_LEN]);
int shear_commit_epoch(void);
int shear_hash_first(const unsigned char header[SHEAR_HEADER_LEN]);
int shear_hash_next(const unsigned char header[SHEAR_HEADER_LEN], unsigned char out[32]);
int shear_meets_target(const unsigned char hash[32], int bits);
void shear_note_commit(const unsigned char dest20[20], unsigned char out[32]);
void shear_share_bind(const unsigned char rx[32], const unsigned char note_commit[32], unsigned char out[32]);
int shear_selftest(char got_hex[65]);
/* 0: digest_hex and k_hex are set. -1: the header hex is bad. 1: the hash
 * failed; digest_hex is not set (there is no digest). */
int shear_verify_header_hex(const char *header_hex, char digest_hex[65], char k_hex[65]);
const char *shear_hash_backend(void);
int shear_hash_huge_pages(void);
/* How many times a RandomX key was set up (the cache built), ever: for a hash,
 * and ahead of time for the key that comes next. A header of the key used last
 * is hashed without one. */
unsigned shear_hash_key_builds(void);
/* 1 when the live VM is JIT. Asked on every fast path, including Apple MAP_JIT
 * and Windows. */
int shear_hash_jit_on(void);
int shear_hash_aes_on(void);
/* 1 when a full dataset is live. */
int shear_hash_full_mode(void);
/* shear_page_kind value. 0 none, 1 one-gigabyte, 2 two-megabyte, 3 normal. */
int shear_hash_dataset_page_kind(void);
/* Milliseconds to fill the dataset. -1 when no dataset was filled. */
long shear_hash_dataset_init_ms(void);
/* Next set_backend refuses light mode when the full dataset cannot be allocated.
 * Nothing is written down: the next process tries full mode again. */
void shear_hash_set_require_full(int on);
unsigned long shear_host_ram_mib(void);
/* Full-memory datasets allocated on large pages and on regular pages. */
void shear_hash_dataset_pages(unsigned long *large, unsigned long *plain);
/* 0 ready. -1 no cache. 2: --require-full and the full dataset was not
 * allocated; the process must exit. A 2 leaves no dataset running. */
int shear_hash_set_backend(const char *name);
/* fn runs first thing on every thread this file starts (the epoch prep and
 * the dataset slices), on that thread. NULL (the default) runs nothing: the
 * node addon and the wallet leave it unset. Set it before the first
 * shear_hash_set_backend, while no such thread exists. */
void shear_hash_set_build_thread_hook(void (*fn)(void));

#ifdef __cplusplus
}
#endif

#endif
