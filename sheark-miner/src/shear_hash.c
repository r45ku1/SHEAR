#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#endif
#include "shear_hash.h"
#include "dataset_mode.h"
#include "sha256.h"
#include "sha512.h"
#include "randomx.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <unistd.h>
#endif

static const char V1_SELFTEST[] = SHEAR_SELFTEST_V1;

const char SHEAR_SELFTEST_HASH[] = SHEAR_SELFTEST_VECTOR;

#define SHEAR_MAX_VM 256

static pthread_rwlock_t g_rx;
static pthread_once_t g_rx_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_key_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_key_t g_vm_key;
static int g_key_ok = 0;
static randomx_cache *g_cache = NULL;
static randomx_dataset *g_dataset = NULL;
static unsigned char g_k[32];
static int g_have = 0;
static atomic_uint g_gen;
/* RandomX keys set up (the cache built), ever: for a hash, and ahead of time
 * for the key that comes next (init_cache_locked_run and the prepare path). */
static atomic_uint g_key_builds;
static atomic_int g_in_hash;
static randomx_flags g_flags = RANDOMX_FLAG_DEFAULT;
static const char *g_backend = "interpreter";
static shear_page_kind g_page_kind = SHEAR_PAGES_NONE;
static long g_dataset_init_ms = -1;
static int g_dataset_fail = 0;
static int g_require_full = 0;
static randomx_vm *g_vms[SHEAR_MAX_VM];
static atomic_int g_tid_n;

typedef struct {
  randomx_vm *vm;
  unsigned gen;
  unsigned epoch;
  int tid;
  int primed;
} RxTls;

static atomic_uint g_epoch;
static pthread_mutex_t g_prep_mu = PTHREAD_MUTEX_INITIALIZER;
static atomic_int g_prep_state; /* 0 idle, 1 running, 2 ready */
static pthread_t g_prep_th;
static int g_prep_join;
static atomic_int g_prep_cancel;
static int prep_cancelled(void) {
  return atomic_load_explicit(&g_prep_cancel, memory_order_seq_cst) != 0;
}
static unsigned char g_prep_want_k[32];
static unsigned char g_prep_k[32];
static randomx_cache *g_prep_cache;
static randomx_dataset *g_prep_dataset;

static void rx_lock_init(void) {
#if defined(__linux__) && defined(__GLIBC__)
  pthread_rwlockattr_t a;
  pthread_rwlockattr_init(&a);
  pthread_rwlockattr_setkind_np(&a, PTHREAD_RWLOCK_PREFER_WRITER_NONRECURSIVE_NP);
  pthread_rwlock_init(&g_rx, &a);
  pthread_rwlockattr_destroy(&a);
#else
  pthread_rwlock_init(&g_rx, NULL);
#endif
}

static void cpu_relax(void) {
#if defined(_MSC_VER)
  _mm_pause();
#elif defined(__x86_64__) || defined(__i386__)
  __asm__ __volatile__("pause");
#elif defined(__aarch64__)
  __asm__ __volatile__("yield");
#endif
}

static void rx_wr(void) {
  pthread_once(&g_rx_once, rx_lock_init);
  pthread_rwlock_wrlock(&g_rx);
}

static void rx_un(void) {
  pthread_rwlock_unlock(&g_rx);
}

/* Invalidate VMs, then wait for in-flight calculate_hash* to finish before
 * the writer mutates cache/VMs. Hashers bump g_in_hash instead of rdlock. */
static void wait_hash_idle(void) {
  while (atomic_load_explicit(&g_in_hash, memory_order_seq_cst) != 0) {
    cpu_relax();
  }
}

static void exclusive_begin(void) {
  rx_wr();
  atomic_fetch_add_explicit(&g_gen, 1, memory_order_seq_cst);
  wait_hash_idle();
}

static int hash_enter(unsigned gen, randomx_vm *vm, int tid) {
  /* seq_cst pairs with exclusive_begin / commit: the gen bump cannot land
   * after a hash has entered and still be missed, and a hash cannot enter
   * on the new gen before the swap has published it. */
  atomic_fetch_add_explicit(&g_in_hash, 1, memory_order_seq_cst);
  if (atomic_load_explicit(&g_gen, memory_order_seq_cst) != gen ||
      tid < 0 || tid >= SHEAR_MAX_VM || g_vms[tid] != vm) {
    atomic_fetch_sub_explicit(&g_in_hash, 1, memory_order_seq_cst);
    return -1;
  }
  return 0;
}

#ifdef SHEAR_TEST_HOOKS
/* Tests only (never in a release build): runs inside a hash, after the
 * in-flight count is taken and before the VM reads the dataset. */
void (*shear_test_in_hash_hook)(void) = NULL;
/* Runs at the moment the live cache/dataset pointers are about to move. */
void (*shear_test_at_swap_hook)(void) = NULL;
int shear_test_inflight(void) {
  return atomic_load_explicit(&g_in_hash, memory_order_seq_cst);
}
static atomic_int g_live_rebuilds;
int shear_test_live_rebuilds(void) {
  return atomic_load_explicit(&g_live_rebuilds, memory_order_seq_cst);
}
/* Runs in the prep thread once its cache is built, before its dataset. */
void (*shear_test_prep_hook)(void) = NULL;
/* Preps that reached state 2 (ready), ever. */
static atomic_int g_prep_readies;
int shear_test_prep_readies(void) {
  return atomic_load_explicit(&g_prep_readies, memory_order_seq_cst);
}
int shear_test_prep_state(void) {
  return atomic_load_explicit(&g_prep_state, memory_order_seq_cst);
}
int shear_test_prep_cancelled(void) {
  return prep_cancelled();
}
/* init_dataset_on treats pthread_create of this slice index as failed
 * (EAGAIN at a thread limit), so that slice runs inline. -1: none. */
int shear_test_fail_slice_create = -1;
/* A slice thread, before its first chunk. */
void (*shear_test_slice_start_hook)(void) = NULL;
/* The inline fallback, before its first chunk. */
void (*shear_test_inline_slice_hook)(void) = NULL;
/* init_dataset_on, before it joins its slice threads. */
void (*shear_test_slice_join_hook)(void) = NULL;
/* prep_thread, right after init_dataset_on returns. */
void (*shear_test_dataset_done_hook)(void) = NULL;
static atomic_int g_slices_running;
int shear_test_slices_running(void) {
  return atomic_load_explicit(&g_slices_running, memory_order_seq_cst);
}
/* An in-place build of the live pair (init_cache_locked), right after its
 * cache is initialised and before its dataset. */
void (*shear_test_live_build_hook)(void) = NULL;
static atomic_int g_live_building;
int shear_test_live_building(void) {
  return atomic_load_explicit(&g_live_building, memory_order_seq_cst);
}
/* Builds of the live pair (init_cache_locked calls), ever. */
static atomic_int g_cache_inits;
int shear_test_cache_inits(void) {
  return atomic_load_explicit(&g_cache_inits, memory_order_seq_cst);
}
/* shear_hash, after its bind and before it takes the in-flight count. */
void (*shear_test_pre_enter_hook)(void) = NULL;
/* shear_bind, after its unlocked checks and before it takes rx_wr. */
void (*shear_test_pre_bind_lock_hook)(void) = NULL;
/* SHEAR_TEST_FAIL_HASH=1: shear_hash, shear_hash_first and shear_hash_next
 * take their -1 path (as a TLS slot or cache allocation failure does). */
static atomic_int g_forced_failures;
static int test_forced_failure(void) {
  const char *fail = getenv("SHEAR_TEST_FAIL_HASH");
  if (!fail || fail[0] != '1') return 0;
  atomic_fetch_add_explicit(&g_forced_failures, 1, memory_order_seq_cst);
  return 1;
}
/* Hashes failed by that seam, ever: a test can tell the seam fired. */
int shear_test_forced_failures(void) {
  return atomic_load_explicit(&g_forced_failures, memory_order_seq_cst);
}
/* shear_commit_epoch, holding rx_wr and prep_mu with a ready prep to swap
 * in, before the gen bump and the drain. */
void (*shear_test_pre_drain_hook)(void) = NULL;
#endif

static void hash_leave(void) {
  atomic_fetch_sub_explicit(&g_in_hash, 1, memory_order_seq_cst);
}

void shear_hash_hex(const unsigned char hash[32], char hex[65]) {
  static const char *digits = "0123456789abcdef";
  for (int i = 0; i < 32; i++) {
    hex[i * 2] = digits[hash[i] >> 4];
    hex[i * 2 + 1] = digits[hash[i] & 15];
  }
  hex[64] = 0;
}

void shear_set_nonce(unsigned char header[SHEAR_HEADER_LEN], uint64_t nonce) {
  for (int i = 0; i < 8; i++) {
    header[112 + i] = (unsigned char)(nonce & 0xff);
    nonce >>= 8;
  }
}

void shear_key(const unsigned char header[SHEAR_HEADER_LEN], unsigned char k[32]) {
  unsigned char buf[16 + 32 + 32 + 32 + 4];
  unsigned char out[64];
  memcpy(buf, SHEAR_KEY_PERSONAL, 16);
  memcpy(buf + 16, header + 4, 32);
  memcpy(buf + 48, header + 68, 32);
  memcpy(buf + 80, header + 36, 32);
  memcpy(buf + 112, header + 108, 4);
  shear_sha512(buf, sizeof(buf), out);
  memcpy(k, out, 32);
}

static void tls_free(void *p) {
  RxTls *t = (RxTls *)p;
  if (!t) return;
  free(t);
}

static void ensure_tls_key(void) {
  pthread_mutex_lock(&g_key_mu);
  if (!g_key_ok) {
    if (pthread_key_create(&g_vm_key, tls_free) == 0) g_key_ok = 1;
  }
  pthread_mutex_unlock(&g_key_mu);
}

static RxTls *tls_slot(void) {
  ensure_tls_key();
  if (!g_key_ok) return NULL;
  RxTls *tls = (RxTls *)pthread_getspecific(g_vm_key);
  if (!tls) {
    tls = (RxTls *)calloc(1, sizeof(*tls));
    if (!tls) return NULL;
    tls->tid = -1;
    pthread_setspecific(g_vm_key, tls);
  }
  if (tls->tid < 0) {
    int n = atomic_fetch_add_explicit(&g_tid_n, 1, memory_order_seq_cst);
    if (n >= SHEAR_MAX_VM) n = SHEAR_MAX_VM - 1;
    tls->tid = n;
  }
  return tls;
}

static void destroy_all_vms_locked(void) {
  int n = atomic_load_explicit(&g_tid_n, memory_order_relaxed);
  if (n > SHEAR_MAX_VM) n = SHEAR_MAX_VM;
  for (int i = 0; i < n; i++) {
    if (g_vms[i]) {
      randomx_destroy_vm(g_vms[i]);
      g_vms[i] = NULL;
    }
  }
}

static void release_rx_pair(randomx_cache **c, randomx_dataset **d);

static void drop_cache_locked(void) {
  destroy_all_vms_locked();
  pthread_mutex_lock(&g_prep_mu);
  if (g_prep_join) {
    pthread_mutex_unlock(&g_prep_mu);
    pthread_join(g_prep_th, NULL);
    pthread_mutex_lock(&g_prep_mu);
    g_prep_join = 0;
  }
  release_rx_pair(&g_prep_cache, &g_prep_dataset);
  atomic_store_explicit(&g_prep_state, 0, memory_order_release);
  pthread_mutex_unlock(&g_prep_mu);
  if (g_dataset) {
    randomx_release_dataset(g_dataset);
    g_dataset = NULL;
  }
  if (g_cache) {
    randomx_release_cache(g_cache);
    g_cache = NULL;
  }
  g_have = 0;
  g_page_kind = SHEAR_PAGES_NONE;
  g_dataset_init_ms = -1;
  atomic_fetch_add_explicit(&g_gen, 1, memory_order_release);
}

static randomx_flags flags_interpreter(void) {
  randomx_flags f = randomx_get_flags();
  f = (randomx_flags)(f & ~RANDOMX_FLAG_FULL_MEM);
  f = (randomx_flags)(f & ~RANDOMX_FLAG_JIT);
#if defined(SHEAR_HASH_INTERPRETER_ONLY) && defined(__linux__)
  /* The wallet build never asks for reserved huge pages (MAP_HUGETLB): on a
   * machine that mines, those pages are the miner's. Its 128 MiB buffer
   * gets the transparent huge page hint instead (alloc_cache). */
  f = (randomx_flags)(f & ~RANDOMX_FLAG_LARGE_PAGES);
#else
  f = (randomx_flags)(f | RANDOMX_FLAG_LARGE_PAGES);
#endif
  return f;
}

/* JIT stays on for every fast path, including Apple (RandomX allocMemoryPages
 * sets MAP_JIT) and Windows (VirtualAlloc / VirtualProtect). Keep
 * RANDOMX_FLAG_SECURE when get_flags set it (Apple aarch64 W^X). jit-full is
 * the configured dataset, same digest as light. */
static randomx_flags flags_jit_light(void) {
#ifdef SHEAR_HASH_INTERPRETER_ONLY
  /* Never JIT, never the full dataset, on any path. */
  return flags_interpreter();
#endif
  randomx_flags f = randomx_get_flags();
  f = (randomx_flags)(f & ~RANDOMX_FLAG_FULL_MEM);
  f = (randomx_flags)(f | RANDOMX_FLAG_JIT | RANDOMX_FLAG_HARD_AES | RANDOMX_FLAG_LARGE_PAGES);
  return f;
}

static randomx_flags flags_jit_full(void) {
#ifdef SHEAR_HASH_INTERPRETER_ONLY
  return flags_interpreter();
#endif
  randomx_flags f = flags_jit_light();
  f = (randomx_flags)(f | RANDOMX_FLAG_FULL_MEM);
  return f;
}

#ifdef SHEAR_TEST_HOOKS
/* SHEAR_TEST_FAIL selects one simulated failure. Production builds omit this. */
static int shear_test_fail(const char *name) {
  const char *v = getenv("SHEAR_TEST_FAIL");
  return v && name && strcmp(v, name) == 0;
}
static int g_full_init_calls;
#endif

#if defined(SHEAR_HASH_INTERPRETER_ONLY) && defined(__linux__) && !defined(__ANDROID__) && !defined(SHEAR_HASH_NO_PAGE_HINT)
#include <sys/mman.h>
#ifndef MADV_HUGEPAGE
#define MADV_HUGEPAGE 14
#endif
/* The wallet's hash buffer (desktop Linux): ask for transparent huge pages
 * on the whole 2 MiB pages inside it, before it is first written. A hint
 * only: the bytes and the digest are the same, a kernel without it (or set
 * to never) answers with an error that changes nothing, and no reserved
 * huge page is taken. SHEAR_HASH_NO_PAGE_HINT compiles the hint out (the
 * test that compares digests with and without it). */
static void wallet_buffer_huge_hint(randomx_cache *cache) {
  size_t bytes = 0;
  void *mem = randomx_get_cache_memory(cache, &bytes);
  const uintptr_t huge = (uintptr_t)2 << 20;
  if (!mem || bytes < (size_t)huge) return;
  uintptr_t lo = ((uintptr_t)mem + huge - 1) & ~(huge - 1);
  uintptr_t hi = ((uintptr_t)mem + bytes) & ~(huge - 1);
  if (hi > lo) (void)madvise((void *)lo, (size_t)(hi - lo), MADV_HUGEPAGE);
}
#endif

static randomx_cache *alloc_cache(randomx_flags flags) {
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_fail("cache-alloc") && (flags & RANDOMX_FLAG_JIT)) return NULL;
#endif
  randomx_cache *cache = randomx_alloc_cache(flags);
#if defined(SHEAR_HASH_INTERPRETER_ONLY) && defined(__linux__) && !defined(__ANDROID__) && !defined(SHEAR_HASH_NO_PAGE_HINT)
  if (cache) wallet_buffer_huge_hint(cache);
#endif
  return cache;
}

/* A build stops early only when its own cancel says so. A prep build passes
 * &g_prep_cancel. The in-place build of the live pair passes NULL: it holds
 * rx_wr, and a prepare of another key must not cancel the live pair. */
static int build_cancelled(atomic_int *cancel) {
  return cancel && atomic_load_explicit(cancel, memory_order_seq_cst) != 0;
}

typedef struct {
  randomx_dataset *ds;
  randomx_cache *cache;
  unsigned long start;
  unsigned long count;
  atomic_int *cancel;
} DsSlice;

static void *dataset_slice_run(DsSlice *s) {
  unsigned long chunk = s->count / 16;
  if (chunk < 1) chunk = s->count;
  unsigned long off = 0;
  while (off < s->count) {
    if (build_cancelled(s->cancel)) return NULL;
    unsigned long c = chunk;
    if (off + c > s->count) c = s->count - off;
    randomx_init_dataset(s->ds, s->cache, s->start + off, c);
    off += c;
  }
  return NULL;
}

static void (*g_build_thread_hook)(void) = NULL;

void shear_hash_set_build_thread_hook(void (*fn)(void)) { g_build_thread_hook = fn; }

static void *dataset_slice(void *arg) {
  if (g_build_thread_hook) g_build_thread_hook();
#ifdef SHEAR_TEST_HOOKS
  atomic_fetch_add_explicit(&g_slices_running, 1, memory_order_seq_cst);
  if (shear_test_slice_start_hook) shear_test_slice_start_hook();
  void *r = dataset_slice_run((DsSlice *)arg);
  atomic_fetch_sub_explicit(&g_slices_running, 1, memory_order_seq_cst);
  return r;
#else
  return dataset_slice_run((DsSlice *)arg);
#endif
}

/* Datasets allocated so far, by page kind: the flag says what was asked,
   these say what the allocator gave. */
static unsigned long g_ds_large_allocs = 0;
static unsigned long g_ds_plain_allocs = 0;

static uint64_t shear_mono_ms(void) {
#if defined(_WIN32)
  return (uint64_t)GetTickCount64();
#else
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (uint64_t)t.tv_sec * 1000ull + (uint64_t)(t.tv_nsec / 1000000ull);
#endif
}

#include "dataset_pages.c"

static int init_dataset_on(randomx_cache *cache, randomx_dataset **ds_out, atomic_int *cancel) {
  if (!(g_flags & RANDOMX_FLAG_FULL_MEM)) {
    if (ds_out) *ds_out = NULL;
    return 0;
  }
  if (!cache || !ds_out) return -1;
  if (build_cancelled(cancel)) return -1;
  randomx_dataset *ds = *ds_out;
  if (!ds) {
#ifndef SHEAR_HASH_INTERPRETER_ONLY
    shear_page_buf buf;
    shear_page_order ord;
    memset(&buf, 0, sizeof buf);
    buf.bytes = SHEAR_DATASET_BYTES;
    ord = shear_dataset_page_order(shear_try_1gb, shear_try_2mb, shear_try_normal, &buf);
    if (ord.kind == SHEAR_PAGES_NONE || !buf.ptr || !buf.freefn) {
      g_dataset_fail = 1;
      g_page_kind = SHEAR_PAGES_NONE;
      fprintf(stderr, "ShearK-Miner: dataset alloc failed\n");
      return -1;
    }
    ds = randomx_adopt_dataset(buf.ptr, buf.mapped, buf.freefn);
    if (!ds) {
      buf.freefn(buf.ptr, buf.mapped);
      g_dataset_fail = 1;
      g_page_kind = SHEAR_PAGES_NONE;
      fprintf(stderr, "ShearK-Miner: dataset alloc failed\n");
      return -1;
    }
    g_page_kind = ord.kind;
    g_dataset_fail = 0;
    if (ord.kind == SHEAR_PAGES_1GB || ord.kind == SHEAR_PAGES_2MB) g_ds_large_allocs++;
    else g_ds_plain_allocs++;
#else
    ds = randomx_alloc_dataset(g_flags);
    int large = ds && (g_flags & RANDOMX_FLAG_LARGE_PAGES);
    if (!ds && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
      ds = randomx_alloc_dataset((randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES));
    }
    if (ds) {
      if (large) g_ds_large_allocs++;
      else g_ds_plain_allocs++;
    }
#endif
  }
  if (!ds) {
    g_dataset_fail = 1;
    fprintf(stderr, "ShearK-Miner: dataset alloc failed\n");
    return -1;
  }
  *ds_out = ds;
  uint64_t t0 = shear_mono_ms();
  unsigned long n = randomx_dataset_item_count();
  int t = 4;
#if !defined(_WIN32)
  long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
  if (ncpu >= 2 && ncpu < t) t = (int)ncpu;
#endif
  if (t < 1) t = 1;
  if (t > 8) t = 8;
  pthread_t th[8];
  DsSlice sl[8];
  unsigned long chunk = (n + (unsigned long)t - 1) / (unsigned long)t;
  int launched = 0;
  /* A cancel seen inline stops launching and building, but the slice threads
   * already started are still joined below: the caller frees ds and cache
   * as soon as this returns, and sl[] lives in this frame. */
  int stopped = 0;
  for (int i = 0; i < t && !stopped; i++) {
    unsigned long start = (unsigned long)i * chunk;
    if (start >= n) break;
    unsigned long count = chunk;
    if (start + count > n) count = n - start;
    sl[i].ds = ds;
    sl[i].cache = cache;
    sl[i].start = start;
    sl[i].count = count;
    sl[i].cancel = cancel;
    int made;
#ifdef SHEAR_TEST_HOOKS
    if (i == shear_test_fail_slice_create) made = -1;
    else
#endif
      made = pthread_create(&th[launched], NULL, dataset_slice, &sl[i]);
    if (made == 0) launched++;
    else {
#ifdef SHEAR_TEST_HOOKS
      if (shear_test_inline_slice_hook) shear_test_inline_slice_hook();
#endif
      unsigned long off = 0;
      unsigned long step = count / 16;
      if (step < 1) step = count;
      while (off < count) {
        if (build_cancelled(cancel)) {
          stopped = 1;
          break;
        }
        unsigned long c = step;
        if (off + c > count) c = count - off;
        randomx_init_dataset(ds, cache, start + off, c);
        off += c;
      }
    }
  }
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_slice_join_hook) shear_test_slice_join_hook();
#endif
  for (int i = 0; i < launched; i++) pthread_join(th[i], NULL);
  if (stopped || build_cancelled(cancel)) return -1;
  g_dataset_init_ms = (long)(shear_mono_ms() - t0);
  return 0;
}

static int init_dataset_locked(void) {
  return init_dataset_on(g_cache, &g_dataset, NULL);
}

static void release_rx_pair(randomx_cache **c, randomx_dataset **d) {
  if (d && *d) {
    randomx_release_dataset(*d);
    *d = NULL;
  }
  if (c && *c) {
    randomx_release_cache(*c);
    *c = NULL;
  }
}

static randomx_vm *create_vm_locked(void) {
  randomx_dataset *ds = (g_flags & RANDOMX_FLAG_FULL_MEM) ? g_dataset : NULL;
  if ((g_flags & RANDOMX_FLAG_FULL_MEM) && !ds) return NULL;
  randomx_vm *vm = randomx_create_vm(g_flags, g_cache, ds);
  if (!vm && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
    vm = randomx_create_vm((randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES), g_cache, ds);
  }
  return vm;
}

static int init_cache_locked(const unsigned char k[32]);
static int backend_matches_selftest_locked(void);
static void rebind_vms_locked(void);

static void jit_failed_loud(const char *why) {
  fprintf(stderr,
          "ShearK-Miner: JIT FAILED (%s) — using the interpreter. "
          "fix: macOS needs MAP_JIT (allow-jit); Windows needs executable pages for the JIT compiler. "
          "The next start tries JIT again.\n",
          why);
}

static void restore_light_locked(const char **label) {
  g_flags = flags_jit_light();
  *label = "jit";
  g_cache = alloc_cache(g_flags);
  if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
    g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
    g_cache = alloc_cache(g_flags);
    fprintf(stderr, "ShearK-Miner: huge pages unavailable, using 4K pages\n");
  }
  if (!g_cache && (g_flags & RANDOMX_FLAG_JIT)) {
    g_flags = flags_interpreter();
    *label = "interpreter";
    g_cache = alloc_cache(g_flags);
    if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
      g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
      g_cache = alloc_cache(g_flags);
    }
    jit_failed_loud("light cache");
  }
}

int shear_hash_set_backend(const char *name) {
#ifdef SHEAR_HASH_INTERPRETER_ONLY
  /* The wallet's mobile build (wallet/native/build-android-shear-v3.sh):
   * light mode with the interpreter only. No JIT and no full dataset is
   * ever selected; any other request is refused and the backend stays. */
  if (!name || strcmp(name, "interpreter") != 0) {
    fprintf(stderr, "ShearHash: interpreter-only build refused backend %s\n", name ? name : "(null)");
    return -1;
  }
  randomx_flags next = flags_interpreter();
  const char *label = "interpreter";
  int want_full = 0;
#else
  randomx_flags next = flags_jit_light();
  const char *label = "jit";
  int want_full = 0;
  if (name && (strcmp(name, "jit") == 0 || strcmp(name, "auto") == 0)) {
    next = flags_jit_light();
    label = "jit";
  } else if (name && strcmp(name, "jit-full") == 0) {
    next = flags_jit_full();
    label = "jit-full";
    want_full = 1;
    fprintf(stderr, "ShearK-Miner: jit-full uses the full dataset (1 GB pages, then 2 MB, then normal); pool/node still light-verify (same digest)\n");
  } else if (name && strcmp(name, "interpreter") == 0) {
    next = flags_interpreter();
    label = "interpreter";
  }
#endif
  g_dataset_fail = 0;
  exclusive_begin();
  if (next != g_flags) {
    drop_cache_locked();
    g_flags = next;
  }
  if (!g_cache) {
    g_cache = alloc_cache(g_flags);
    if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
      g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
      g_cache = alloc_cache(g_flags);
      fprintf(stderr, "ShearK-Miner: huge pages unavailable, using 4K pages\n");
    }
    if (!g_cache && (g_flags & RANDOMX_FLAG_JIT)) {
      g_flags = flags_interpreter();
      label = "interpreter";
      g_cache = alloc_cache(g_flags);
      if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
        g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
        g_cache = alloc_cache(g_flags);
      }
      jit_failed_loud("cache alloc");
    }
  }
  if (g_cache && (g_flags & RANDOMX_FLAG_JIT)) {
    unsigned char header[SHEAR_HEADER_LEN];
    unsigned char k[32];
    memset(header, 0, SHEAR_HEADER_LEN);
    header[0] = 1;
    shear_key(header, k);
    if (init_cache_locked(k) != 0 && g_dataset_fail != 1) {
      drop_cache_locked();
      g_flags = flags_interpreter();
      label = "interpreter";
      g_cache = alloc_cache(g_flags);
      if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
        g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
        g_cache = alloc_cache(g_flags);
      }
      jit_failed_loud("cache init");
    }
    int skip_vm_probe = 0;
#ifdef SHEAR_TEST_HOOKS
    /* full-init fails later, inside the FULL_MEM block, not at the VM probe. */
    if (shear_test_fail("full-init")) skip_vm_probe = 1;
#endif
    if (g_dataset_fail != 1 && !skip_vm_probe) {
      randomx_vm *probe = g_cache ? create_vm_locked() : NULL;
      if (!probe && g_cache) {
        g_flags = (randomx_flags)(g_flags | RANDOMX_FLAG_SECURE);
        probe = create_vm_locked();
      }
      if (!probe) {
        drop_cache_locked();
        g_flags = flags_interpreter();
        label = "interpreter";
        g_cache = alloc_cache(g_flags);
        if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
          g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
          g_cache = alloc_cache(g_flags);
        }
        jit_failed_loud("VM create");
      } else {
        randomx_destroy_vm(probe);
      }
    }
  } else if (!(g_flags & RANDOMX_FLAG_LARGE_PAGES) && (next & RANDOMX_FLAG_LARGE_PAGES)) {
    /* cache already stood up without huge pages */
  }
  if ((next & RANDOMX_FLAG_FULL_MEM) && g_dataset_fail == 1) {
    shear_full_decision d = shear_decide_full_mode(SHEAR_PAGES_NONE, g_require_full);
    fputs(d.refuse ? SHEAR_REQUIRE_FULL_WARNING : SHEAR_LIGHT_FALLBACK_WARNING, stderr);
    drop_cache_locked();
    g_page_kind = SHEAR_PAGES_NONE;
    if (d.refuse) {
      g_flags = flags_interpreter();
      g_backend = "jit-full";
      rx_un();
      return 2;
    }
    restore_light_locked(&label);
  } else if (g_cache && (g_flags & RANDOMX_FLAG_FULL_MEM)) {
    shear_full_decision page = shear_decide_full_mode(g_page_kind, 0);
    unsigned char header[SHEAR_HEADER_LEN];
    unsigned char k[32];
    if (page.warning) fputs(page.warning, stderr);
    memset(header, 0, SHEAR_HEADER_LEN);
    header[0] = 1;
    shear_key(header, k);
    /* The JIT probe above has just built this key's pair with these flags
     * (cache and dataset). Build it again only if it did not. */
    pthread_mutex_lock(&g_prep_mu);
    int built = g_have && memcmp(g_k, k, 32) == 0;
    pthread_mutex_unlock(&g_prep_mu);
    int init_failed = !built && init_cache_locked(k) != 0;
    /* 1 match, -1 digest differs, 0 the check did not run. */
    int self = 1;
    if (!init_failed) self = backend_matches_selftest_locked();
    if (init_failed || self != 1) {
      int alloc_fail = g_dataset_fail == 1;
      int digest_bad = self < 0;
      drop_cache_locked();
      g_page_kind = SHEAR_PAGES_NONE;
      if (digest_bad) fputs(SHEAR_DIGEST_MISMATCH_WARNING, stderr);
      else if (alloc_fail) fputs(g_require_full ? SHEAR_REQUIRE_FULL_WARNING : SHEAR_LIGHT_FALLBACK_WARNING, stderr);
      else jit_failed_loud("dataset init");
      if (g_require_full) {
        if (digest_bad) {
          fprintf(stderr, "ShearK-Miner: --require-full refused to start. The full dataset digest does not match the light selftest vector.\n");
        } else if (!alloc_fail) {
          fputs(SHEAR_REQUIRE_FULL_WARNING, stderr);
        }
        g_flags = flags_interpreter();
        g_backend = "jit-full";
        rx_un();
        return 2;
      }
      restore_light_locked(&label);
    }
  }
  /* g_have and g_k describe g_cache as it is: the selftest key's pair after a
   * JIT path, nothing (g_have 0) after a drop, or the pair from before when
   * the flags did not change. That pair stays live, so the next hash of the
   * selftest key (--selftest, --bench) does not rebuild it. */
  /* With unchanged flags the JIT probe and the dataset check rebuild g_cache
   * (and g_dataset) in place, and VMs made before this call survive. A
   * light-JIT VM compiles its superscalar code for the cache key it was
   * bound to (randomx setCache), so every surviving VM is rebound to the
   * pair as it is now (randomx_vm_set_cache recompiles on a new key). */
  if (g_cache && g_have) rebind_vms_locked();
  g_backend = label;
  (void)want_full;
  /* Fail closed: --require-full does not start unless a full dataset is live,
   * including when JIT setup or the VM probe dropped us to the interpreter. */
  if (g_require_full && !((g_flags & RANDOMX_FLAG_FULL_MEM) && g_dataset)) {
    fputs(SHEAR_REQUIRE_FULL_WARNING, stderr);
    rx_un();
    return 2;
  }
  int ok = g_cache ? 0 : -1;
  rx_un();
  return ok;
}

const char *shear_hash_backend(void) {
  return g_backend;
}

unsigned shear_hash_key_builds(void) {
  return atomic_load_explicit(&g_key_builds, memory_order_seq_cst);
}

int shear_hash_huge_pages(void) {
  return (g_flags & RANDOMX_FLAG_LARGE_PAGES) ? 1 : 0;
}

int shear_hash_jit_on(void) {
  return (g_flags & RANDOMX_FLAG_JIT) ? 1 : 0;
}

int shear_hash_aes_on(void) {
  return (g_flags & RANDOMX_FLAG_HARD_AES) ? 1 : 0;
}

int shear_hash_full_mode(void) {
  return ((g_flags & RANDOMX_FLAG_FULL_MEM) && g_dataset) ? 1 : 0;
}

int shear_hash_dataset_page_kind(void) {
  return (int)g_page_kind;
}

long shear_hash_dataset_init_ms(void) {
  return g_dataset_init_ms;
}

void shear_hash_set_require_full(int on) {
  g_require_full = on ? 1 : 0;
}

unsigned long shear_host_ram_mib(void) {
#if defined(_WIN32)
  MEMORYSTATUSEX st;
  st.dwLength = sizeof st;
  if (!GlobalMemoryStatusEx(&st)) return 0;
  return (unsigned long)(st.ullTotalPhys / (1024ul * 1024ul));
#else
  long pages = sysconf(_SC_PHYS_PAGES);
  long psz = sysconf(_SC_PAGE_SIZE);
  if (pages < 0 || psz < 0) return 0;
  return (unsigned long)(((unsigned long long)pages * (unsigned long long)psz) / (1024ull * 1024ull));
#endif
}

void shear_hash_dataset_pages(unsigned long *large, unsigned long *plain) {
  if (large) *large = g_ds_large_allocs;
  if (plain) *plain = g_ds_plain_allocs;
}

static int init_cache_locked_run(const unsigned char k[32]) {
  if (!g_cache) {
    g_cache = alloc_cache(g_flags);
    if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
      g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
      g_cache = alloc_cache(g_flags);
      fprintf(stderr, "ShearK-Miner: huge pages unavailable, using 4K pages\n");
    }
    if (!g_cache && (g_flags & RANDOMX_FLAG_JIT)) {
      g_flags = flags_interpreter();
      g_backend = "interpreter";
      g_cache = alloc_cache(g_flags);
      if (!g_cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
        g_flags = (randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES);
        g_cache = alloc_cache(g_flags);
      }
    }
    if (!g_cache) return -1;
  }
  randomx_init_cache(g_cache, k, 32);
  atomic_fetch_add_explicit(&g_key_builds, 1, memory_order_seq_cst);
#ifdef SHEAR_TEST_HOOKS
  /* A second init of a pair that is already live is the in-place rebuild. */
  if (g_have) atomic_fetch_add_explicit(&g_live_rebuilds, 1, memory_order_seq_cst);
  if (shear_test_live_build_hook) shear_test_live_build_hook();
#endif
  if (g_flags & RANDOMX_FLAG_FULL_MEM) {
    if (init_dataset_locked() != 0) return -1;
  }
  pthread_mutex_lock(&g_prep_mu);
  memcpy(g_k, k, 32);
  g_have = 1;
  pthread_mutex_unlock(&g_prep_mu);
  atomic_fetch_add_explicit(&g_gen, 1, memory_order_seq_cst);
  return 0;
}

static int init_cache_locked(const unsigned char k[32]) {
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_fail("cache-init")) {
    g_dataset_init_ms = 12345;
    return -1;
  }
  if (shear_test_fail("vm-probe")) {
    g_dataset_init_ms = 12345;
    return 0;
  }
  if (shear_test_fail("full-init")) {
    g_full_init_calls++;
    if (g_full_init_calls > 1) {
      g_dataset_init_ms = 12345;
      return -1;
    }
    return 0;
  }
  atomic_fetch_add_explicit(&g_live_building, 1, memory_order_seq_cst);
  atomic_fetch_add_explicit(&g_cache_inits, 1, memory_order_seq_cst);
  int r = init_cache_locked_run(k);
  atomic_fetch_sub_explicit(&g_live_building, 1, memory_order_seq_cst);
  return r;
#else
  return init_cache_locked_run(k);
#endif
}

static int backend_matches_selftest_locked(void) {
  unsigned char header[SHEAR_HEADER_LEN];
  unsigned char hash[32];
  char hex[65];
  memset(header, 0, SHEAR_HEADER_LEN);
  header[0] = 1;
  randomx_vm *vm = create_vm_locked();
  if (!vm) {
    fprintf(stderr, "ShearK-Miner: dataset VM create failed flags=%u dataset=%p\n",
            (unsigned)g_flags, (void *)g_dataset);
    return 0;
  }
  randomx_calculate_hash(vm, header, SHEAR_HEADER_LEN, hash);
  randomx_destroy_vm(vm);
  shear_hash_hex(hash, hex);
  if (strcmp(hex, SHEAR_SELFTEST_HASH) != 0) {
    fprintf(stderr, "ShearK-Miner: dataset digest %s expected %s\n", hex, SHEAR_SELFTEST_HASH);
    return -1;
  }
  return 1;
}

static void prep_join_locked(void) {
  if (g_prep_join) {
    pthread_mutex_unlock(&g_prep_mu);
    pthread_join(g_prep_th, NULL);
    pthread_mutex_lock(&g_prep_mu);
    g_prep_join = 0;
  }
}

static void *prep_thread(void *arg) {
  (void)arg;
  if (g_build_thread_hook) g_build_thread_hook();
  unsigned char k[32];
  pthread_mutex_lock(&g_prep_mu);
  memcpy(k, g_prep_want_k, 32);
  pthread_mutex_unlock(&g_prep_mu);
  if (prep_cancelled()) {
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    return NULL;
  }
  randomx_cache *cache = alloc_cache(g_flags);
  if (!cache && (g_flags & RANDOMX_FLAG_LARGE_PAGES)) {
    cache = alloc_cache((randomx_flags)(g_flags & ~RANDOMX_FLAG_LARGE_PAGES));
  }
  if (!cache) {
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    return NULL;
  }
  randomx_init_cache(cache, k, 32);
  atomic_fetch_add_explicit(&g_key_builds, 1, memory_order_seq_cst);
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_prep_hook) shear_test_prep_hook();
#endif
  if (prep_cancelled()) {
    randomx_release_cache(cache);
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    return NULL;
  }
  randomx_dataset *ds = NULL;
  int dsr = init_dataset_on(cache, &ds, &g_prep_cancel);
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_dataset_done_hook) shear_test_dataset_done_hook();
#endif
  if (dsr != 0) {
    release_rx_pair(&cache, &ds);
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    return NULL;
  }
  pthread_mutex_lock(&g_prep_mu);
  if (prep_cancelled() || memcmp(k, g_prep_want_k, 32) != 0) {
    pthread_mutex_unlock(&g_prep_mu);
    release_rx_pair(&cache, &ds);
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    return NULL;
  }
  release_rx_pair(&g_prep_cache, &g_prep_dataset);
  g_prep_cache = cache;
  g_prep_dataset = ds;
  memcpy(g_prep_k, k, 32);
  atomic_store_explicit(&g_prep_state, 2, memory_order_seq_cst);
#ifdef SHEAR_TEST_HOOKS
  atomic_fetch_add_explicit(&g_prep_readies, 1, memory_order_seq_cst);
#endif
  pthread_mutex_unlock(&g_prep_mu);
  return NULL;
}

int shear_prepare(const unsigned char header[SHEAR_HEADER_LEN]) {
  unsigned char k[32];
  shear_key(header, k);
  pthread_mutex_lock(&g_prep_mu);
  if (g_have && memcmp(g_k, k, 32) == 0) {
    /* The live key is already current. Drop a prep of any other key. */
    atomic_store_explicit(&g_prep_cancel, 1, memory_order_seq_cst);
    if (atomic_load_explicit(&g_prep_state, memory_order_seq_cst) != 0 || g_prep_join)
      prep_join_locked();
    release_rx_pair(&g_prep_cache, &g_prep_dataset);
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    atomic_store_explicit(&g_prep_cancel, 0, memory_order_seq_cst);
    pthread_mutex_unlock(&g_prep_mu);
    return 0;
  }
  int st = atomic_load_explicit(&g_prep_state, memory_order_seq_cst);
  if (st == 2 && memcmp(g_prep_k, k, 32) == 0) {
    pthread_mutex_unlock(&g_prep_mu);
    return 0;
  }
  if (st == 1 && memcmp(g_prep_want_k, k, 32) == 0 && !prep_cancelled()) {
    pthread_mutex_unlock(&g_prep_mu);
    return 1;
  }
  memcpy(g_prep_want_k, k, 32);
  atomic_store_explicit(&g_prep_cancel, 1, memory_order_seq_cst);
  if (st == 1 || g_prep_join) prep_join_locked();
  atomic_store_explicit(&g_prep_cancel, 0, memory_order_seq_cst);
  release_rx_pair(&g_prep_cache, &g_prep_dataset);
  atomic_store_explicit(&g_prep_state, 1, memory_order_seq_cst);
  if (pthread_create(&g_prep_th, NULL, prep_thread, NULL) != 0) {
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    pthread_mutex_unlock(&g_prep_mu);
    return -1;
  }
  g_prep_join = 1;
  pthread_mutex_unlock(&g_prep_mu);
  return 1;
}

int shear_epoch_ready(const unsigned char header[SHEAR_HEADER_LEN]) {
  unsigned char k[32];
  shear_key(header, k);
  pthread_mutex_lock(&g_prep_mu);
  int live = g_have && memcmp(g_k, k, 32) == 0;
  int ready = atomic_load_explicit(&g_prep_state, memory_order_seq_cst) == 2
      && memcmp(g_prep_k, k, 32) == 0;
  pthread_mutex_unlock(&g_prep_mu);
  return (live || ready) ? 1 : 0;
}

static void rebind_vms_locked(void) {
  for (;;) {
    int nvm = atomic_load_explicit(&g_tid_n, memory_order_seq_cst);
    if (nvm > SHEAR_MAX_VM) nvm = SHEAR_MAX_VM;
    if (nvm < 0) nvm = 0;
    for (int i = 0; i < nvm; i++) {
      if (!g_vms[i]) continue;
      if (g_flags & RANDOMX_FLAG_FULL_MEM) randomx_vm_set_dataset(g_vms[i], g_dataset);
      else randomx_vm_set_cache(g_vms[i], g_cache);
    }
    int again = atomic_load_explicit(&g_tid_n, memory_order_seq_cst);
    if (again > SHEAR_MAX_VM) again = SHEAR_MAX_VM;
    if (again < 0) again = 0;
    if (again == nvm) break;
  }
}

int shear_commit_epoch(void) {
  /* rx_wr first, then prep_mu (the order of shear_bind and set_backend):
   * an in-place build under rx_wr and this swap exclude each other. */
  rx_wr();
  pthread_mutex_lock(&g_prep_mu);
  if (atomic_load_explicit(&g_prep_state, memory_order_seq_cst) != 2 || !g_prep_cache) {
    pthread_mutex_unlock(&g_prep_mu);
    rx_un();
    return -1;
  }
  if (g_have && memcmp(g_k, g_prep_k, 32) == 0) {
    release_rx_pair(&g_prep_cache, &g_prep_dataset);
    atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
    pthread_mutex_unlock(&g_prep_mu);
    rx_un();
    return 0;
  }
  unsigned char want[32];
  memcpy(want, g_prep_k, 32);
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_pre_drain_hook) shear_test_pre_drain_hook();
#endif
  /* Drain before the pointers move. prep_mu is held so shear_prepare cannot
   * free the live pair, and hashers do not take prep_mu while in-flight:
   * they release it before hash_enter. The gen bump makes a new hash_enter
   * fail and drop its count, so this wait ends. */
  atomic_fetch_add_explicit(&g_gen, 1, memory_order_seq_cst);
  wait_hash_idle();
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_at_swap_hook) shear_test_at_swap_hook();
#endif
  randomx_cache *retired_c = g_cache;
  randomx_dataset *retired_d = g_dataset;
  g_cache = g_prep_cache;
  g_dataset = g_prep_dataset;
  g_prep_cache = NULL;
  g_prep_dataset = NULL;
  memcpy(g_k, want, 32);
  g_have = 1;
  atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
  atomic_fetch_add_explicit(&g_epoch, 1, memory_order_seq_cst);
  rebind_vms_locked();
  /* Every VM points at the new pair and no hash is in flight: the retired
   * pair is freed here, before prep_mu is released. */
  release_rx_pair(&retired_c, &retired_d);
  pthread_mutex_unlock(&g_prep_mu);
  rx_un();
  return 0;
}


int shear_n1_share_kept(int share_gen, int live_gen, long long age_ms) {
  if (share_gen == live_gen) return 1;
  /* The pool credits the previous job while (now - at) < 12000 ms
   * (PREV_JOB_GRACE_MS, AC-GRACE). N-2 is not. */
  if (share_gen + 1 == live_gen && age_ms >= 0 && age_ms < SHEAR_N1_GRACE_MS) return 1;
  return 0;
}

int shear_hash_shutdown(void) {
  atomic_store_explicit(&g_prep_cancel, 1, memory_order_seq_cst);
  pthread_mutex_lock(&g_prep_mu);
  int had = atomic_load_explicit(&g_prep_state, memory_order_seq_cst) != 0;
  if (g_prep_join) {
    pthread_mutex_unlock(&g_prep_mu);
    pthread_join(g_prep_th, NULL);
    pthread_mutex_lock(&g_prep_mu);
    g_prep_join = 0;
  }
  release_rx_pair(&g_prep_cache, &g_prep_dataset);
  atomic_store_explicit(&g_prep_state, 0, memory_order_seq_cst);
  atomic_store_explicit(&g_prep_cancel, 0, memory_order_seq_cst);
  pthread_mutex_unlock(&g_prep_mu);
  return had ? 1 : 0;
}

/* Off by default: a verifier rebinds to any key it is given. The miner turns
 * it on so a header whose key is not live is refused, never rebuilt in place
 * under its running hashes (R46 round 1 P0). */
static atomic_int g_live_key_only;

void shear_set_live_key_only(int on) {
  atomic_store_explicit(&g_live_key_only, on ? 1 : 0, memory_order_seq_cst);
}

int shear_live_key_only(void) {
  return atomic_load_explicit(&g_live_key_only, memory_order_seq_cst);
}

int shear_bind(const unsigned char header[SHEAR_HEADER_LEN]) {
  unsigned char k[32];
  RxTls *tls = tls_slot();
  if (!tls) return -1;
  shear_key(header, k);
  pthread_mutex_lock(&g_prep_mu);
  int have = g_have;
  int same = have && memcmp(g_k, k, 32) == 0;
  unsigned epoch = atomic_load_explicit(&g_epoch, memory_order_seq_cst);
  pthread_mutex_unlock(&g_prep_mu);
  unsigned gen = atomic_load_explicit(&g_gen, memory_order_seq_cst);
  int tid = tls->tid;
  int live_only = atomic_load_explicit(&g_live_key_only, memory_order_seq_cst);
  if (have && !same && live_only) return SHEAR_KEY_NOT_LIVE;
  if (g_vms[tid] && same && tls->gen == gen && tls->epoch == epoch) {
    tls->vm = g_vms[tid];
    tls->primed = 0;
    return 0;
  }
#ifdef SHEAR_TEST_HOOKS
  if (shear_test_pre_bind_lock_hook) shear_test_pre_bind_lock_hook();
#endif
  rx_wr();
  pthread_mutex_lock(&g_prep_mu);
  have = g_have;
  same = have && memcmp(g_k, k, 32) == 0;
  if (have && !same && live_only) {
    pthread_mutex_unlock(&g_prep_mu);
    rx_un();
    return SHEAR_KEY_NOT_LIVE;
  }
  /* No pair yet, or (a verifier) another key: build this key in place.
   * rx_wr is held, and the gen bump with the drain below means no hash is
   * in flight while the pair is rewritten; a commit takes rx_wr first too,
   * so it cannot swap or free the pair being written. */
  if (!have || !same) {
    pthread_mutex_unlock(&g_prep_mu);
    atomic_fetch_add_explicit(&g_gen, 1, memory_order_seq_cst);
    wait_hash_idle();
    if (init_cache_locked(k) != 0) {
      rx_un();
      return -1;
    }
    rebind_vms_locked();
    pthread_mutex_lock(&g_prep_mu);
  }
  tid = tls->tid;
  if (!g_vms[tid]) g_vms[tid] = create_vm_locked();
  tls->vm = g_vms[tid];
  tls->gen = atomic_load_explicit(&g_gen, memory_order_seq_cst);
  tls->epoch = atomic_load_explicit(&g_epoch, memory_order_seq_cst);
  tls->primed = 0;
  pthread_mutex_unlock(&g_prep_mu);
  rx_un();
  return tls->vm ? 0 : -1;
}

static randomx_vm *hot_vm(RxTls *tls, unsigned *gen_out) {
  unsigned gen = atomic_load_explicit(&g_gen, memory_order_acquire);
  int tid = tls->tid;
  randomx_vm *vm = (tid >= 0 && tid < SHEAR_MAX_VM) ? g_vms[tid] : NULL;
  if (!vm || tls->gen != gen) return NULL;
  *gen_out = gen;
  return vm;
}

int shear_hash(const unsigned char header[SHEAR_HEADER_LEN], unsigned char out[32]) {
#ifdef SHEAR_TEST_HOOKS
  if (test_forced_failure()) {
    memset(out, 0, 32);
    return -1;
  }
#endif
  RxTls *tls = tls_slot();
  if (!tls) {
    memset(out, 0, 32);
    return -1;
  }
  for (;;) {
    int bound = shear_bind(header);
    if (bound != 0) {
      memset(out, 0, 32);
      return bound < 0 ? -1 : bound;
    }
#ifdef SHEAR_TEST_HOOKS
    if (shear_test_pre_enter_hook) shear_test_pre_enter_hook();
#endif
    unsigned gen = 0;
    randomx_vm *vm = hot_vm(tls, &gen);
    if (!vm) continue;
    if (hash_enter(gen, vm, tls->tid) != 0) continue;
#ifdef SHEAR_TEST_HOOKS
    if (shear_test_in_hash_hook) shear_test_in_hash_hook();
#endif
    randomx_calculate_hash(vm, header, SHEAR_HEADER_LEN, out);
    hash_leave();
    tls->primed = 0;
    return 0;
  }
}

int shear_hash_first(const unsigned char header[SHEAR_HEADER_LEN]) {
  RxTls *tls = tls_slot();
  if (!tls) return -1;
#ifdef SHEAR_TEST_HOOKS
  if (test_forced_failure()) {
    tls->primed = 0;
    return -1;
  }
  /* SHEAR_TEST_FAIL_FIRST=1: shear_hash_first alone fails, so a hash worker
   * takes its one-shot shear_hash path. */
  {
    const char *ff = getenv("SHEAR_TEST_FAIL_FIRST");
    if (ff && ff[0] == '1') {
      tls->primed = 0;
      return -1;
    }
  }
#endif
  if (shear_bind(header) != 0) return -1;
  unsigned gen = 0;
  randomx_vm *vm = hot_vm(tls, &gen);
  if (!vm) return -1;
  if (hash_enter(gen, vm, tls->tid) != 0) {
    tls->primed = 0;
    return -1;
  }
  randomx_calculate_hash_first(vm, header, SHEAR_HEADER_LEN);
  hash_leave();
  tls->primed = 1;
  return 0;
}

int shear_hash_next(const unsigned char header[SHEAR_HEADER_LEN], unsigned char out[32]) {
  RxTls *tls = tls_slot();
  if (!tls || !tls->primed) return -1;
#ifdef SHEAR_TEST_HOOKS
  if (test_forced_failure()) {
    tls->primed = 0;
    return -1;
  }
#endif
  unsigned char k[32];
  shear_key(header, k);
  pthread_mutex_lock(&g_prep_mu);
  int live = g_have && memcmp(g_k, k, 32) == 0;
  pthread_mutex_unlock(&g_prep_mu);
  if (!live) {
    tls->primed = 0;
    return SHEAR_KEY_NOT_LIVE;
  }
  unsigned gen = 0;
  randomx_vm *vm = hot_vm(tls, &gen);
  if (!vm) {
    tls->primed = 0;
    return -1;
  }
  if (hash_enter(gen, vm, tls->tid) != 0) {
    tls->primed = 0;
    return -1;
  }
  randomx_calculate_hash_next(vm, header, SHEAR_HEADER_LEN, out);
  hash_leave();
  tls->primed = 1;
  return 0;
}

static int shear_meets_lz(const unsigned char hash[32], int bits) {
  if (bits <= 0) return 1;
  if (bits > 256) bits = 256;
  int full = bits / 8;
  int rem = bits % 8;
  for (int i = 0; i < full; i++) {
    if (hash[i] != 0) return 0;
  }
  if (!rem) return 1;
  return hash[full] < (1 << (8 - rem));
}

void shear_note_commit(const unsigned char dest20[20], unsigned char out[32]) {
  static const char dst[] = "shear-note-commit-v1";
  unsigned char msg[sizeof(dst) - 1 + 20];
  memcpy(msg, dst, sizeof(dst) - 1);
  memcpy(msg + sizeof(dst) - 1, dest20, 20);
  shear_sha256(msg, sizeof(msg), out);
}

void shear_share_bind(const unsigned char rx[32], const unsigned char note_commit[32], unsigned char out[32]) {
  static const char dst[] = "shear-share-dest-v1";
  unsigned char msg[sizeof(dst) - 1 + 32 + 32];
  memcpy(msg, dst, sizeof(dst) - 1);
  memcpy(msg + sizeof(dst) - 1, rx, 32);
  memcpy(msg + sizeof(dst) - 1 + 32, note_commit, 32);
  shear_sha256(msg, sizeof(msg), out);
}

int shear_meets_target(const unsigned char hash[32], int bits) {
  /* Q16.16 packed work on the header after v4. Share bits stay 8–256.
   * The miner submits every shareBits hit; the node applies the fractional
   * target. Local packed check uses floor(LZ) so a share is never dropped. */
  if (bits >= 65536) {
    int lz = (int)((unsigned)bits / 65536u);
    return shear_meets_lz(hash, lz);
  }
  return shear_meets_lz(hash, bits);
}

static int parse_header_hex(const char *hex, unsigned char out[SHEAR_HEADER_LEN]) {
  if (!hex || strlen(hex) < SHEAR_HEADER_LEN * 2) return -1;
  for (int i = 0; i < SHEAR_HEADER_LEN; i++) {
    unsigned int b;
    if (sscanf(hex + i * 2, "%2x", &b) != 1) return -1;
    out[i] = (unsigned char)b;
  }
  return 0;
}

int shear_verify_header_hex(const char *header_hex, char digest_hex[65], char k_hex[65]) {
  unsigned char header[SHEAR_HEADER_LEN];
  unsigned char hash[32];
  unsigned char k[32];
  if (parse_header_hex(header_hex, header) != 0) return -1;
  shear_key(header, k);
  /* A failed hash leaves hash zeroed: no digest, never a zero digest. */
  if (shear_hash(header, hash) != 0) return 1;
  if (digest_hex) shear_hash_hex(hash, digest_hex);
  if (k_hex) shear_hash_hex(k, k_hex);
  return 0;
}

int shear_selftest(char got_hex[65]) {
  unsigned char header[SHEAR_HEADER_LEN];
  unsigned char hash[32];
  unsigned char k[32];
  memset(header, 0, SHEAR_HEADER_LEN);
  header[0] = 1;
  shear_key(header, k);
  shear_hash(header, hash);
  shear_hash_hex(hash, got_hex);
  if (strcmp(got_hex, V1_SELFTEST) == 0) return 0;
  if (strcmp(SHEAR_SELFTEST_HASH, "0000000000000000000000000000000000000000000000000000000000000000") == 0) {
    return 1;
  }
  if (strcmp(got_hex, SHEAR_SELFTEST_HASH) != 0) return 0;
  /* hash_next must equal shear_hash of the previous header. A mismatch is
   * the live pool's bad_hash: claimed digest is not ShearHash-v3(header). */
  {
    unsigned char h0[SHEAR_HEADER_LEN], h1[SHEAR_HEADER_LEN];
    unsigned char full[32], piped[32];
    memcpy(h0, header, SHEAR_HEADER_LEN);
    memcpy(h1, header, SHEAR_HEADER_LEN);
    shear_set_nonce(h0, 1);
    shear_set_nonce(h1, 2);
    shear_hash(h0, full);
    if (shear_hash_first(h0) != 0) return 0;
    if (shear_hash_next(h1, piped) != 0) return 0;
    if (memcmp(full, piped, 32) != 0) return 0;
  }
  return 1;
}
