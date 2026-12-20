/* C-012 R46. The pointer swap must observe g_in_hash == 0.
 *
 * order: park a hash inside hash_enter, then commit. The swap hook records
 * the in-flight count. The pre-fix tree swaps before exclusive_begin, so the
 * count is still above zero and this process exits 1. The fix drains first.
 *
 * The modes behind that assertion (spread, pause, key, rebind, shutdown,
 * cancel, n1) are the rest of the finding. They are not reached while order
 * fails.
 *
 * Built only with -DSHEAR_TEST_HOOKS.
 */
#include "shear_hash.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

extern void (*shear_test_in_hash_hook)(void);
extern void (*shear_test_at_swap_hook)(void);
extern int shear_test_inflight(void);
extern int shear_test_live_rebuilds(void);
extern void (*shear_test_prep_hook)(void);
extern int shear_test_prep_readies(void);
extern int shear_test_prep_state(void);
extern int shear_test_prep_cancelled(void);
extern int shear_test_fail_slice_create;
extern void (*shear_test_slice_start_hook)(void);
extern void (*shear_test_inline_slice_hook)(void);
extern void (*shear_test_slice_join_hook)(void);
extern void (*shear_test_dataset_done_hook)(void);
extern int shear_test_slices_running(void);
extern void (*shear_test_live_build_hook)(void);
extern int shear_test_live_building(void);
extern int shear_test_cache_inits(void);
extern const char SHEAR_SELFTEST_HASH[];
extern void (*shear_test_pre_enter_hook)(void);
extern void (*shear_test_pre_drain_hook)(void);
extern void (*shear_test_pre_bind_lock_hook)(void);

static atomic_int g_in_hook = 0;
static atomic_int g_go = 0;
static atomic_int g_parked = 0;
static atomic_int g_inflight_at_swap = -1;
static atomic_int g_swap_bad = 0;
static atomic_int g_stop_workers = 0;
static atomic_int g_live_tag = 0;
static unsigned char g_hdr_a[SHEAR_HEADER_LEN];
static unsigned char g_live_hdr[SHEAR_HEADER_LEN];

static void header_for(unsigned char h[SHEAR_HEADER_LEN], unsigned char tag) {
  memset(h, 0, SHEAR_HEADER_LEN);
  h[0] = 1;
  for (int i = 4; i < 36; i++) h[i] = tag;
}

static void note_swap(void) {
  int n = shear_test_inflight();
  atomic_store(&g_inflight_at_swap, n);
  if (n != 0) atomic_store(&g_swap_bad, 1);
}

static void pause_in_hash(void) {
  /* Every parked hash has already taken g_in_hash. The swap on the pre-fix
   * tree runs before any of them leave. */
  atomic_fetch_add(&g_parked, 1);
  atomic_store(&g_in_hook, 1);
  while (!atomic_load(&g_go)) usleep(1000);
  usleep(200000);
}

static void *worker_once(void *arg) {
  (void)arg;
  unsigned char out[32];
  shear_hash(g_hdr_a, out);
  return NULL;
}

/* set_backend falls back (jit-full to light JIT when the dataset selftest
 * fails, JIT to the interpreter) and still returns 0. A mode that asked for
 * a backend and runs on another tests nothing it claims: say so, rc 12. */
static int hex_is(const unsigned char d[32], const char *want);

static int backend_differs(const char *asked) {
  const char *got = shear_hash_backend();
  if (strcmp(got, asked) == 0) return 0;
  fprintf(stderr, "asked backend %s, running %s\n", asked, got);
  return 1;
}

/* The miner's install of a key: prepare it, wait until it is ready, commit.
 * A key that is live already needs no commit (that commit returns -1). The
 * miner never builds a key in place under its hashes. */
static int go_live(const unsigned char h[SHEAR_HEADER_LEN]) {
  if (shear_prepare(h) < 0) return -1;
  while (!shear_epoch_ready(h)) usleep(1000);
  (void)shear_commit_epoch();
  return 0;
}

static int order_check(const char *backend) {
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char hb[SHEAR_HEADER_LEN], out[32];
  header_for(g_hdr_a, 0xa1);
  header_for(hb, 0xb2);
  if (go_live(g_hdr_a) != 0 || shear_hash(g_hdr_a, out) != 0) return 3;
  if (shear_prepare(hb) < 0) return 4;
  while (!shear_epoch_ready(hb)) usleep(1000);
  atomic_store(&g_parked, 0);
  atomic_store(&g_in_hook, 0);
  atomic_store(&g_go, 0);
  atomic_store(&g_inflight_at_swap, -1);
  shear_test_in_hash_hook = pause_in_hash;
  shear_test_at_swap_hook = note_swap;
  pthread_t th;
  if (pthread_create(&th, NULL, worker_once, NULL) != 0) return 5;
  while (!atomic_load(&g_in_hook)) usleep(1000);
  atomic_store(&g_go, 1);
  if (shear_commit_epoch() != 0) return 6;
  pthread_join(th, NULL);
  shear_test_in_hash_hook = NULL;
  if (atomic_load(&g_inflight_at_swap) != 0) return 1;
  return 0;
}

static void *spread_worker(void *arg) {
  (void)arg;
  unsigned char hdr[SHEAR_HEADER_LEN], out[32];
  int seen = -1;
  while (!atomic_load(&g_stop_workers)) {
    int tag = atomic_load(&g_live_tag);
    if (tag != seen) {
      header_for(hdr, (unsigned char)tag);
      seen = tag;
    }
    if (shear_hash(hdr, out) != 0) usleep(1000);
  }
  return NULL;
}

static int spread_check(const char *backend, int threads, int chain, int reps) {
  if (threads < 1 || threads > 64 || chain < 1 || reps < 1) return 2;
  if (shear_hash_set_backend(backend) != 0) return 3;
  if (backend_differs(backend)) return 12;
  atomic_store(&g_swap_bad, 0);
  atomic_store(&g_stop_workers, 0);
  shear_test_in_hash_hook = NULL;
  shear_test_at_swap_hook = note_swap;
  unsigned char hdr[SHEAR_HEADER_LEN], out[32];
  header_for(hdr, 1);
  memcpy(g_live_hdr, hdr, SHEAR_HEADER_LEN);
  atomic_store(&g_live_tag, 1);
  if (go_live(hdr) != 0 || shear_hash(hdr, out) != 0) return 4;
  pthread_t th[64];
  for (int i = 0; i < threads; i++) {
    if (pthread_create(&th[i], NULL, spread_worker, NULL) != 0) return 5;
  }
  int tag = 1;
  for (int r = 0; r < reps; r++) {
    for (int c = 0; c < chain; c++) {
      tag++;
      if (tag > 250) tag = 2;
      unsigned char next[SHEAR_HEADER_LEN];
      header_for(next, (unsigned char)tag);
      if (shear_prepare(next) < 0) return 6;
      while (!shear_epoch_ready(next)) usleep(1000);
      if (shear_commit_epoch() != 0) return 7;
      atomic_store(&g_live_tag, tag);
    }
  }
  atomic_store(&g_stop_workers, 1);
  for (int i = 0; i < threads; i++) pthread_join(th[i], NULL);
  if (atomic_load(&g_swap_bad)) return 1;
  return 0;
}

static void *pause_worker(void *arg) {
  (void)arg;
  unsigned char out[32];
  shear_hash(g_hdr_a, out);
  return NULL;
}

static void *commit_thread(void *arg) {
  int *rc = (int *)arg;
  /* A commit thread that starts 1 ms late is a legal schedule. A mode that
   * passes only when this thread wins prep_mu tests the scheduler. */
  usleep(1000);
  *rc = shear_commit_epoch();
  return NULL;
}

static void *prepare_thread(void *arg) {
  unsigned char *hdr = (unsigned char *)arg;
  shear_prepare(hdr);
  return NULL;
}

static atomic_int g_commit_holds = 0;

static void note_commit_holds(void) {
  atomic_store(&g_commit_holds, 1);
}

/* Several hashes parked on A. One thread commits B, another prepares C
 * while those hashes are still inside the hook. C must not free A's dataset
 * out from under them, and the swap must still see inflight == 0.
 * The prepare thread starts only once the commit holds prep_mu (about to
 * drain), and the parked hashes are let go only after that: the prepare
 * waits out the drain, whichever thread the scheduler runs first. */
static int pause_check(const char *backend, int threads) {
  if (threads < 1 || threads > 64) return 2;
  if (shear_hash_set_backend(backend) != 0) return 3;
  if (backend_differs(backend)) return 12;
  unsigned char hb[SHEAR_HEADER_LEN], hc[SHEAR_HEADER_LEN], out[32];
  header_for(g_hdr_a, 0xa1);
  header_for(hb, 0xb2);
  header_for(hc, 0xc3);
  if (go_live(g_hdr_a) != 0 || shear_hash(g_hdr_a, out) != 0) return 4;
  if (shear_prepare(hb) < 0) return 5;
  while (!shear_epoch_ready(hb)) usleep(1000);
  atomic_store(&g_parked, 0);
  atomic_store(&g_in_hook, 0);
  atomic_store(&g_go, 0);
  atomic_store(&g_inflight_at_swap, -1);
  atomic_store(&g_swap_bad, 0);
  shear_test_in_hash_hook = pause_in_hash;
  shear_test_at_swap_hook = note_swap;
  pthread_t th[64], tc, tp;
  for (int i = 0; i < threads; i++) {
    if (pthread_create(&th[i], NULL, pause_worker, NULL) != 0) return 6;
  }
  while (atomic_load(&g_parked) < threads) usleep(1000);
  atomic_store(&g_commit_holds, 0);
  shear_test_pre_drain_hook = note_commit_holds;
  int crc = -1;
  if (pthread_create(&tc, NULL, commit_thread, &crc) != 0) return 7;
  while (!atomic_load(&g_commit_holds)) usleep(1000);
  if (pthread_create(&tp, NULL, prepare_thread, hc) != 0) return 8;
  usleep(10000);
  atomic_store(&g_go, 1);
  pthread_join(tc, NULL);
  pthread_join(tp, NULL);
  for (int i = 0; i < threads; i++) pthread_join(th[i], NULL);
  shear_test_in_hash_hook = NULL;
  shear_test_pre_drain_hook = NULL;
  if (crc != 0) return 9;
  if (atomic_load(&g_inflight_at_swap) != 0) return 1;
  return 0;
}

static int key_check(const char *backend) {
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char ha[SHEAR_HEADER_LEN], hb[SHEAR_HEADER_LEN], out[32];
  header_for(ha, 0xa1);
  header_for(hb, 0xb2);
  int before = shear_test_live_rebuilds();
  if (go_live(ha) != 0 || shear_hash(ha, out) != 0) return 3;
  memset(out, 0x5a, sizeof(out));
  int rc = shear_hash(hb, out);
  if (rc != SHEAR_KEY_NOT_LIVE) return 4;
  for (int i = 0; i < 32; i++) if (out[i] != 0) return 5;
  if (shear_test_live_rebuilds() != before) return 6;
  /* A primed pair on A, then B is committed: the next nonce of A is refused
   * by shear_hash_next itself (SHEAR_KEY_NOT_LIVE), not run on B. */
  if (shear_hash_first(ha) != 0) return 7;
  if (shear_prepare(hb) != 1) return 8;
  while (!shear_epoch_ready(hb)) usleep(1000);
  if (shear_commit_epoch() != 0) return 9;
  unsigned char a2[SHEAR_HEADER_LEN];
  memcpy(a2, ha, SHEAR_HEADER_LEN);
  shear_set_nonce(a2, 1);
  if (shear_hash_next(a2, out) != SHEAR_KEY_NOT_LIVE) return 10;
  return 0;
}

static unsigned char g_rebind_hdr[SHEAR_HEADER_LEN];
static unsigned char g_rebind_out[2][32];
static int g_rebind_rc[2];

static void *rebind_worker(void *arg) {
  int i = (int)(intptr_t)arg;
  g_rebind_rc[i] = shear_hash(g_rebind_hdr, g_rebind_out[i]);
  return NULL;
}

static int rebind_check(const char *backend, const char *hex_b) {
  if (!hex_b || strlen(hex_b) != 64) return 2;
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char ha[SHEAR_HEADER_LEN], hb[SHEAR_HEADER_LEN], out[32];
  header_for(ha, 0x11);
  header_for(hb, 0x22);
  memcpy(g_rebind_hdr, hb, SHEAR_HEADER_LEN);
  /* Thread 0 builds a VM on A, then both threads hash B after the commit. */
  if (go_live(ha) != 0 || shear_hash(ha, out) != 0) return 3;
  if (shear_prepare(hb) < 0) return 4;
  while (!shear_epoch_ready(hb)) usleep(1000);
  pthread_t early;
  /* Park one hash so the commit's rebind runs against an existing VM. */
  atomic_store(&g_parked, 0);
  atomic_store(&g_in_hook, 0);
  atomic_store(&g_go, 0);
  memcpy(g_hdr_a, ha, SHEAR_HEADER_LEN);
  shear_test_in_hash_hook = pause_in_hash;
  shear_test_at_swap_hook = note_swap;
  if (pthread_create(&early, NULL, worker_once, NULL) != 0) return 5;
  while (!atomic_load(&g_in_hook)) usleep(1000);
  atomic_store(&g_go, 1);
  if (shear_commit_epoch() != 0) return 6;
  pthread_join(early, NULL);
  shear_test_in_hash_hook = NULL;
  pthread_t th[2];
  if (pthread_create(&th[0], NULL, rebind_worker, (void *)(intptr_t)0) != 0) return 7;
  if (pthread_create(&th[1], NULL, rebind_worker, (void *)(intptr_t)1) != 0) return 8;
  pthread_join(th[0], NULL);
  pthread_join(th[1], NULL);
  if (g_rebind_rc[0] != 0 || g_rebind_rc[1] != 0) return 9;
  if (memcmp(g_rebind_out[0], g_rebind_out[1], 32) != 0) return 10;
  /* Both are B's digest from the committed prep pair: the light verifier's. */
  if (!hex_is(g_rebind_out[0], hex_b)) return 16;
  int old = shear_hash(ha, out);
  if (old != SHEAR_KEY_NOT_LIVE) return 11;
  return 0;
}

static int shutdown_check(const char *backend) {
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char ha[SHEAR_HEADER_LEN], hb[SHEAR_HEADER_LEN], out[32];
  header_for(ha, 0x31);
  header_for(hb, 0x32);
  if (go_live(ha) != 0 || shear_hash(ha, out) != 0) return 3;
  if (shear_prepare(hb) < 0) return 4;
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  /* The B prep was just started: shutdown reports that it stopped one. */
  if (shear_hash_shutdown() != 1) return 5;
  clock_gettime(CLOCK_MONOTONIC, &t1);
  double sec = (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
  if (sec > 5.0) return 6;
  return 0;
}

static atomic_int g_prep_release = 0;
static atomic_int g_prep_parked = 0;

/* Holds a prep once its cache is built, before its dataset, until the test
 * lets it go or the library cancels it. A held prep cannot finish on its
 * own, so what the test sees next does not depend on build time. */
static void park_prep_until_cancel(void) {
  atomic_store(&g_prep_parked, 1);
  while (!atomic_load(&g_prep_release) && !shear_test_prep_cancelled()) usleep(1000);
}

static int cancel_check(const char *backend) {
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char ha[SHEAR_HEADER_LEN], hb[SHEAR_HEADER_LEN], out[32];
  header_for(ha, 0x41);
  header_for(hb, 0x42);
  if (go_live(ha) != 0 || shear_hash(ha, out) != 0) return 3;
  atomic_store(&g_prep_release, 0);
  atomic_store(&g_prep_parked, 0);
  shear_test_prep_hook = park_prep_until_cancel;
  int readies = shear_test_prep_readies();
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  if (shear_prepare(hb) < 0) return 4;
  /* The B prep is held before its dataset; it is still building. */
  while (!atomic_load(&g_prep_parked)) usleep(1000);
  /* A is live again: the B prep must be cancelled, and this call must return
   * without waiting out a full dataset build. */
  if (shear_prepare(ha) != 0) return 5;
  clock_gettime(CLOCK_MONOTONIC, &t1);
  /* Cancelled and joined before shear_prepare(A) returned: no B prep is
   * building or ready. Read that first, then let a held prep go: a B prep
   * that was not cancelled would now run to ready. */
  int st = shear_test_prep_state();
  atomic_store(&g_prep_release, 1);
  if (st != 0) return 9;
  double sec = (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
  if (sec > 5.0) return 6;
  usleep(200000);
  if (shear_test_prep_readies() != readies) return 10;
  if (shear_epoch_ready(hb)) return 7;
  if (shear_commit_epoch() == 0 && shear_epoch_ready(hb)) return 8;
  shear_test_prep_hook = NULL;
  return 0;
}

static atomic_int g_slice_release = 0;
static atomic_int g_slices_parked = 0;
static atomic_int g_inline_entered = 0;
static atomic_int g_orphans = -1;

static void park_slice(void) {
  atomic_fetch_add(&g_slices_parked, 1);
  while (!atomic_load(&g_slice_release)) usleep(1000);
}

static void inline_wait_cancel(void) {
  atomic_store(&g_inline_entered, 1);
  while (!shear_test_prep_cancelled()) usleep(1000);
}

static void release_slices(void) {
  atomic_store(&g_slice_release, 1);
}

/* Right after init_dataset_on returns in the prep thread. A slice thread
 * still running here outlives the call: the prep thread is about to free the
 * dataset and cache it writes. Count it, then let it go and wait it out, so
 * this run reports the count instead of faulting. */
static void dataset_done(void) {
  if (atomic_load(&g_orphans) < 0) atomic_store(&g_orphans, shear_test_slices_running());
  atomic_store(&g_slice_release, 1);
  while (shear_test_slices_running() != 0) usleep(1000);
}

/* One slice thread could not be started (EAGAIN at a thread limit), so its
 * slice runs inline, and the prep is cancelled while slice 0 still runs in
 * its own thread. init_dataset_on must join slice 0 before it returns. */
static int cancel_fallback_check(const char *backend) {
  if (strcmp(backend, "jit-full") != 0) return 2;
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char ha[SHEAR_HEADER_LEN], hb[SHEAR_HEADER_LEN], out[32];
  header_for(ha, 0x61);
  header_for(hb, 0x62);
  if (go_live(ha) != 0 || shear_hash(ha, out) != 0) return 3;
  atomic_store(&g_slice_release, 0);
  atomic_store(&g_slices_parked, 0);
  atomic_store(&g_inline_entered, 0);
  atomic_store(&g_orphans, -1);
  shear_test_fail_slice_create = 1;
  shear_test_slice_start_hook = park_slice;
  shear_test_inline_slice_hook = inline_wait_cancel;
  shear_test_slice_join_hook = release_slices;
  shear_test_dataset_done_hook = dataset_done;
  if (shear_prepare(hb) != 1) return 4;
  /* Slice 0 runs in its own thread (held at its start), slice 1 inline. */
  while (atomic_load(&g_slices_parked) < 1 || !atomic_load(&g_inline_entered)) usleep(1000);
  /* A is live: this cancels the B prep and joins it. */
  if (shear_prepare(ha) != 0) return 5;
  shear_test_fail_slice_create = -1;
  shear_test_slice_start_hook = NULL;
  shear_test_inline_slice_hook = NULL;
  shear_test_slice_join_hook = NULL;
  shear_test_dataset_done_hook = NULL;
  if (atomic_load(&g_orphans) != 0) return 13;
  if (shear_test_slices_running() != 0) return 14;
  if (shear_test_prep_state() != 0) return 15;
  return 0;
}

/* The light verifier's digest of header_for(tag): what the node and the
 * pool check a share against. The JS test passes it to the modes below. */
static int digest_main(const char *tag_hex) {
  shear_set_live_key_only(0);
  if (!tag_hex) return 2;
  if (shear_hash_set_backend("interpreter") != 0) return 2;
  if (strcmp(shear_hash_backend(), "interpreter") != 0) return 12;
  unsigned char h[SHEAR_HEADER_LEN], out[32];
  char hex[65];
  header_for(h, (unsigned char)strtoul(tag_hex, NULL, 16));
  if (shear_hash(h, out) != 0) return 3;
  shear_hash_hex(out, hex);
  printf("%s\n", hex);
  return 0;
}

static int hex_is(const unsigned char d[32], const char *want) {
  char hex[65];
  shear_hash_hex(d, hex);
  return want && strcmp(hex, want) == 0;
}

static atomic_int g_live_parked = 0;
static atomic_int g_live_release = 0;
static atomic_int g_swap_seen = 0;
static atomic_int g_swap_in_build = -1;

static void park_live_build(void) {
  atomic_store(&g_live_parked, 1);
  while (!atomic_load(&g_live_release)) usleep(1000);
}

static void note_swap_build(void) {
  atomic_store(&g_swap_in_build, shear_test_live_building());
  atomic_store(&g_swap_seen, 1);
}

/* Holds a prep before its dataset until the test lets it go; a cancel does
 * not release it, so the cancel stays raised for as long as the test needs. */
static void park_prep_hard(void) {
  atomic_store(&g_prep_parked, 1);
  while (!atomic_load(&g_prep_release)) usleep(1000);
}

typedef struct {
  unsigned char hdr[SHEAR_HEADER_LEN];
  unsigned char out[32];
  int rc;
} ColdArg;

static void *cold_hash_thread(void *p) {
  ColdArg *a = (ColdArg *)p;
  a->rc = shear_hash(a->hdr, a->out);
  return NULL;
}

/* The in-place build of the live pair: a verifier's header of a new key, or
 * the first key after set_backend. Part 1: an epoch commit while that build
 * holds the pair must not swap or free it (it waits for the build). Part 2:
 * a prepare of another key while that build runs must not cancel it; the
 * build is the live pair, not a prep. Both builds must give the light
 * verifier's digest. */
static int cold_check(const char *backend, const char *hex_a, const char *hex_d) {
  shear_set_live_key_only(0);
  if (!hex_a || !hex_d || strlen(hex_a) != 64 || strlen(hex_d) != 64) return 2;
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char hb[SHEAR_HEADER_LEN], hc[SHEAR_HEADER_LEN];
  static unsigned char he[SHEAR_HEADER_LEN];
  header_for(hb, 0x72);
  header_for(hc, 0x73);
  header_for(he, 0x75);

  if (shear_prepare(hb) != 1) return 3;
  while (!shear_epoch_ready(hb)) usleep(1000);
  atomic_store(&g_live_parked, 0);
  atomic_store(&g_live_release, 0);
  atomic_store(&g_swap_seen, 0);
  atomic_store(&g_swap_in_build, -1);
  shear_test_live_build_hook = park_live_build;
  shear_test_at_swap_hook = note_swap_build;
  static ColdArg a;
  header_for(a.hdr, 0x71);
  a.rc = -9;
  pthread_t ta, tq;
  if (pthread_create(&ta, NULL, cold_hash_thread, &a) != 0) return 4;
  while (!atomic_load(&g_live_parked)) usleep(1000);
  int crc = -9;
  if (pthread_create(&tq, NULL, commit_thread, &crc) != 0) return 5;
  /* The commit is started while A's build is held. Give it 2 s to swap; it
   * must not until the build is done. */
  for (int i = 0; i < 2000 && !atomic_load(&g_swap_seen); i++) usleep(1000);
  shear_test_live_build_hook = NULL;
  atomic_store(&g_live_release, 1);
  pthread_join(ta, NULL);
  pthread_join(tq, NULL);
  shear_test_at_swap_hook = NULL;
  if (atomic_load(&g_swap_in_build) > 0) return 13;
  if (crc != 0) return 14;
  if (a.rc != 0) return 15;
  if (!hex_is(a.out, hex_a)) return 16;

  atomic_store(&g_prep_parked, 0);
  atomic_store(&g_prep_release, 0);
  atomic_store(&g_live_parked, 0);
  atomic_store(&g_live_release, 0);
  shear_test_prep_hook = park_prep_hard;
  if (shear_prepare(hc) != 1) return 17;
  while (!atomic_load(&g_prep_parked)) usleep(1000);
  shear_test_live_build_hook = park_live_build;
  static ColdArg d;
  header_for(d.hdr, 0x74);
  d.rc = -9;
  pthread_t td, tp;
  if (pthread_create(&td, NULL, cold_hash_thread, &d) != 0) return 4;
  while (!atomic_load(&g_live_parked)) usleep(1000);
  shear_test_live_build_hook = NULL;
  /* Prepare E: this raises the prep cancel and waits on the held C prep. */
  if (pthread_create(&tp, NULL, prepare_thread, he) != 0) return 5;
  while (!shear_test_prep_cancelled()) usleep(1000);
  /* D's build now runs its dataset with the prep cancel raised. */
  atomic_store(&g_live_release, 1);
  pthread_join(td, NULL);
  int raised = shear_test_prep_cancelled();
  atomic_store(&g_prep_release, 1);
  pthread_join(tp, NULL);
  shear_test_prep_hook = NULL;
  if (d.rc != 0) return 18;
  if (!hex_is(d.out, hex_d)) return 19;
  if (!raised) return 20;
  return 0;
}

static atomic_int g_t_ready = 0;
static atomic_int g_t_go = 0;
static atomic_int g_pre_once = 0;
static atomic_int g_pre_parked = 0;
static atomic_int g_pre_release = 0;
static atomic_int g_entered_after = 0;
static atomic_int g_genbump_bad = 0;

/* The first pass only: the hash has bound its VM and released prep_mu, and
 * has not yet taken the in-flight count. */
static void park_pre_enter(void) {
  if (atomic_exchange(&g_pre_once, 1)) return;
  atomic_store(&g_pre_parked, 1);
  while (!atomic_load(&g_pre_release)) usleep(1000);
}

static void note_enter(void) {
  if (atomic_load(&g_pre_release)) atomic_store(&g_entered_after, 1);
}

/* At the swap, after the drain: let the held hash go. With the gen bumped
 * it cannot enter (its VM's gen is stale, and the rebind waits on prep_mu).
 * If it enters, it would read the pair this commit is about to free: record
 * it, and let it finish first so the run reports instead of faulting. */
static void swap_release_pre(void) {
  atomic_store(&g_pre_release, 1);
  for (int i = 0; i < 500 && !atomic_load(&g_entered_after); i++) usleep(1000);
  if (atomic_load(&g_entered_after)) {
    atomic_store(&g_genbump_bad, 1);
    while (shear_test_inflight() != 0) usleep(1000);
  }
}

static void *genbump_worker(void *arg) {
  (void)arg;
  unsigned char out[32];
  shear_hash(g_hdr_a, out);
  atomic_store(&g_t_ready, 1);
  while (!atomic_load(&g_t_go)) usleep(1000);
  shear_hash(g_hdr_a, out);
  return NULL;
}

/* A hash that has passed shear_bind (prep_mu released, VM bound on A) but
 * not hash_enter when a commit starts is not counted by the drain. The gen
 * bump in shear_commit_epoch is what keeps it out after the drain. */
static int genbump_check(const char *backend) {
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char hb[SHEAR_HEADER_LEN], out[32];
  header_for(g_hdr_a, 0x81);
  header_for(hb, 0x82);
  if (go_live(g_hdr_a) != 0 || shear_hash(g_hdr_a, out) != 0) return 3;
  atomic_store(&g_t_ready, 0);
  atomic_store(&g_t_go, 0);
  atomic_store(&g_pre_once, 0);
  atomic_store(&g_pre_parked, 0);
  atomic_store(&g_pre_release, 0);
  atomic_store(&g_entered_after, 0);
  atomic_store(&g_genbump_bad, 0);
  pthread_t t;
  if (pthread_create(&t, NULL, genbump_worker, NULL) != 0) return 4;
  while (!atomic_load(&g_t_ready)) usleep(1000);
  if (shear_prepare(hb) != 1) return 5;
  while (!shear_epoch_ready(hb)) usleep(1000);
  shear_test_pre_enter_hook = park_pre_enter;
  shear_test_in_hash_hook = note_enter;
  atomic_store(&g_t_go, 1);
  while (!atomic_load(&g_pre_parked)) usleep(1000);
  shear_test_at_swap_hook = swap_release_pre;
  if (shear_commit_epoch() != 0) return 6;
  pthread_join(t, NULL);
  shear_test_pre_enter_hook = NULL;
  shear_test_in_hash_hook = NULL;
  shear_test_at_swap_hook = NULL;
  if (atomic_load(&g_genbump_bad)) return 13;
  return 0;
}

/* set_backend builds and checks the selftest key's pair (JIT and jit-full);
 * that pair is valid and stays live. Hashing the selftest header right after
 * must not build it again, and set_backend must not build it twice. The
 * interpreter builds nothing in set_backend; its first hash builds once. */
static int builds_check(const char *backend) {
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  int after_set = shear_test_cache_inits();
  unsigned char h[SHEAR_HEADER_LEN], out[32];
  header_for(h, 0);
  if (shear_hash(h, out) != 0) return 3;
  if (!hex_is(out, SHEAR_SELFTEST_HASH)) return 4;
  int after_hash = shear_test_cache_inits();
  if (after_set > 1 || after_hash != (after_set ? after_set : 1)) {
    fprintf(stderr, "live pair builds: %d in set_backend, %d after one selftest hash\n", after_set, after_hash);
    return 13;
  }
  return 0;
}

/* A verifier that sets the same backend twice (the node's tests do, per
 * case). With unchanged flags set_backend keeps the cache and rebuilds it
 * in place for the selftest key. A light-JIT VM compiles its superscalar
 * code for the key it was bound to (randomx setCache), so a VM made before
 * must be rebound, or it runs the old key's code over the new cache. */
static int rebackend_check(const char *backend) {
  shear_set_live_key_only(0);
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  /* Without huge pages the second call sees other flags and drops every
   * VM, which hides the case; this host must give huge pages. */
  if (!shear_hash_huge_pages()) {
    fprintf(stderr, "no huge pages: flags change between calls\n");
    return 12;
  }
  unsigned char h[SHEAR_HEADER_LEN], out[32];
  header_for(h, 0x11);
  if (shear_hash(h, out) != 0) return 3;
  if (shear_hash_set_backend(backend) != 0) return 4;
  if (backend_differs(backend)) return 12;
  header_for(h, 0);
  if (shear_hash(h, out) != 0) return 5;
  if (!hex_is(out, SHEAR_SELFTEST_HASH)) {
    char hex[65];
    shear_hash_hex(out, hex);
    fprintf(stderr, "selftest header after a second set_backend: %s\n", hex);
    return 13;
  }
  return 0;
}

static atomic_int g_bl_once = 0;
static atomic_int g_bl_parked = 0;
static atomic_int g_bl_release = 0;

static void park_pre_bind_lock(void) {
  if (atomic_exchange(&g_bl_once, 1)) return;
  atomic_store(&g_bl_parked, 1);
  while (!atomic_load(&g_bl_release)) usleep(1000);
}

/* shear_bind reads have/same under prep_mu, drops it, then takes rx_wr and
 * reads them again. A library caller that hashes K1 with no live pair
 * (interpreter: set_backend leaves none) while another thread commits K2
 * passes the first check; the second must refuse K1 (live-key mode), not
 * rebuild K1 in place over the committed K2 pair. */
static int bindrace_check(const char *backend) {
  if (strcmp(backend, "interpreter") != 0) return 2;
  if (shear_hash_set_backend(backend) != 0) return 2;
  if (backend_differs(backend)) return 12;
  unsigned char k2[SHEAR_HEADER_LEN], out[32];
  header_for(k2, 0x92);
  atomic_store(&g_bl_once, 0);
  atomic_store(&g_bl_parked, 0);
  atomic_store(&g_bl_release, 0);
  shear_test_pre_bind_lock_hook = park_pre_bind_lock;
  static ColdArg x;
  header_for(x.hdr, 0x91);
  x.rc = -9;
  pthread_t tx;
  if (pthread_create(&tx, NULL, cold_hash_thread, &x) != 0) return 3;
  while (!atomic_load(&g_bl_parked)) usleep(1000);
  int before = shear_test_live_rebuilds();
  if (go_live(k2) != 0) return 4;
  atomic_store(&g_bl_release, 1);
  pthread_join(tx, NULL);
  shear_test_pre_bind_lock_hook = NULL;
  if (x.rc != SHEAR_KEY_NOT_LIVE) return 13;
  if (shear_test_live_rebuilds() != before) return 14;
  if (shear_hash(k2, out) != 0) return 15;
  return 0;
}

static int n1_check(void) {
  if (shear_n1_share_kept(5, 5, 0) != 1) return 1;
  if (shear_n1_share_kept(4, 5, 0) != 1) return 2;
  /* Age in ms against the pool's (now - at) < 12000. */
  if (shear_n1_share_kept(4, 5, 11999) != 1) return 3;
  if (shear_n1_share_kept(4, 5, 12000) != 0) return 4;
  if (shear_n1_share_kept(3, 5, 1) != 0) return 5;
  return 0;
}

static void usage(void) {
  fprintf(stderr, "usage: r46_uaf order|spread|pause|key|rebind|shutdown|cancel|cancel-fallback|cold|genbump|builds|rebackend|bindrace|digest|n1 ...\n");
}

int main(int argc, char **argv) {
  const char *mode = argc > 1 ? argv[1] : "order";
  /* The harness drives the library as the miner does. */
  shear_set_live_key_only(1);
  const char *backend = argc > 2 ? argv[2] : "interpreter";
  int rc = 99;
  if (strcmp(mode, "order") == 0) rc = order_check(backend);
  else if (strcmp(mode, "spread") == 0) {
    int threads = argc > 3 ? atoi(argv[3]) : 1;
    int chain = argc > 4 ? atoi(argv[4]) : 1;
    int reps = argc > 5 ? atoi(argv[5]) : 1;
    rc = spread_check(backend, threads, chain, reps);
  } else if (strcmp(mode, "pause") == 0) {
    int threads = argc > 3 ? atoi(argv[3]) : 4;
    rc = pause_check(backend, threads);
  } else if (strcmp(mode, "key") == 0) rc = key_check(backend);
  else if (strcmp(mode, "rebind") == 0) rc = rebind_check(backend, argc > 3 ? argv[3] : NULL);
  else if (strcmp(mode, "shutdown") == 0) rc = shutdown_check(backend);
  else if (strcmp(mode, "cancel") == 0) rc = cancel_check(backend);
  else if (strcmp(mode, "cancel-fallback") == 0) rc = cancel_fallback_check(backend);
  else if (strcmp(mode, "genbump") == 0) rc = genbump_check(backend);
  else if (strcmp(mode, "builds") == 0) rc = builds_check(backend);
  else if (strcmp(mode, "rebackend") == 0) rc = rebackend_check(backend);
  else if (strcmp(mode, "bindrace") == 0) rc = bindrace_check(backend);
  else if (strcmp(mode, "cold") == 0) rc = cold_check(backend, argc > 3 ? argv[3] : NULL, argc > 4 ? argv[4] : NULL);
  else if (strcmp(mode, "digest") == 0) {
    rc = digest_main(argc > 2 ? argv[2] : NULL);
    if (rc == 0) return 0;
  }
  else if (strcmp(mode, "n1") == 0) rc = n1_check();
  else {
    usage();
    return 2;
  }
  if (rc != 0) {
    fprintf(stderr, "%s rc=%d\n", mode, rc);
    return rc;
  }
  printf("ok\n");
  return 0;
}
