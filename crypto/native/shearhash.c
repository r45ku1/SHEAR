#include <node_api.h>
#include <stdatomic.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#if defined(_WIN32)
#include <windows.h>
#endif
#include "randomx.h"
#include "configuration.h"
#include "shear_hash.h"
#include <errno.h>

/* The backend is process-wide. init runs once per JS environment, and every
   worker thread is a new environment, so the interpreter default is set once
   per process: a worker that loads the addon keeps the backend its process
   chose (a jit-full miner keeps its dataset; on Windows a second isolate that
   re-set it dropped the live cache and crashed the node). */
static atomic_flag backend_defaulted = ATOMIC_FLAG_INIT;

static napi_value hash_fn(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  void *data = NULL;
  size_t len = 0;
  if (napi_get_buffer_info(env, argv[0], &data, &len) != napi_ok || len != SHEAR_HEADER_LEN) {
    napi_throw_error(env, NULL, "header must be 128 bytes");
    return NULL;
  }
  unsigned char out[32];
  int rc = shear_hash((const unsigned char *)data, out);
  if (rc != 0) {
    /* No digest: out is zeros, which meets any target. Never return it. */
    char msg[64];
    snprintf(msg, sizeof msg, "shear_hash failed (%d): no digest", rc);
    napi_throw_error(env, "SHEAR_HASH_FAILED", msg);
    return NULL;
  }
  napi_value buf;
  napi_create_buffer_copy(env, 32, out, NULL, &buf);
  return buf;
}

static napi_value key_fn(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  void *data = NULL;
  size_t len = 0;
  if (napi_get_buffer_info(env, argv[0], &data, &len) != napi_ok || len != SHEAR_HEADER_LEN) {
    napi_throw_error(env, NULL, "header must be 128 bytes");
    return NULL;
  }
  unsigned char k[32];
  shear_key((const unsigned char *)data, k);
  napi_value buf;
  napi_create_buffer_copy(env, 32, k, NULL, &buf);
  return buf;
}

static napi_value backend_fn(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc >= 1) {
    size_t n = 0;
    char name[32];
    napi_get_value_string_utf8(env, argv[0], name, sizeof(name), &n);
    shear_hash_set_backend(name);
  }
  napi_value out;
  const char *b = shear_hash_backend();
  napi_create_string_utf8(env, b, NAPI_AUTO_LENGTH, &out);
  return out;
}

/* { requested, datasetLarge, datasetPlain }: large pages asked for, and the
   full-memory datasets the allocator actually placed on each page kind. */
static napi_value pages_fn(napi_env env, napi_callback_info info) {
  (void)info;
  unsigned long large = 0, plain = 0;
  shear_hash_dataset_pages(&large, &plain);
  napi_value out, v;
  napi_create_object(env, &out);
  napi_get_boolean(env, shear_hash_huge_pages() != 0, &v);
  napi_set_named_property(env, out, "requested", v);
  napi_create_double(env, (double)large, &v);
  napi_set_named_property(env, out, "datasetLarge", v);
  napi_create_double(env, (double)plain, &v);
  napi_set_named_property(env, out, "datasetPlain", v);
  return out;
}

/* hashBatch workers. Each worker owns a RandomX cache and VM and builds
 * them outside shear_hash's rx_wr() lock. hash() is unchanged: it still
 * calls shear_hash() on the calling thread and does not use this pool.
 *
 * hashBatch returns a Promise. One bad item rejects the whole batch and
 * yields no digests. Callers chunk at 256 and read digests from the
 * resolved value. The limit is 256.
 *
 * The pool has SHEAR_HASH_WORKERS_DEFAULT threads unless setHashWorkers names
 * another count, from 1 to SHEAR_HASH_WORKERS_MAX, before the first batch
 * starts the pool. The count only splits a batch among the threads: every
 * digest is the same on any count.
 */
#define SHEAR_HASH_WORKERS_DEFAULT 4
/* 256 is as far as this array and a batch of 256 headers can carry. Above 64,
 * Windows keeps a process in one processor group unless a thread is assigned
 * to another. pthread_create below sets no group, so those threads stay in
 * the process group. */
#define SHEAR_HASH_WORKERS_MAX 256
#define SHEAR_HASH_WORKERS_STR2(n) #n
#define SHEAR_HASH_WORKERS_STR(n) SHEAR_HASH_WORKERS_STR2(n)
#define SHEAR_HASH_BATCH_MAX 256
/* Cache (RANDOMX_ARGON_MEMORY is KiB) plus the VM scratchpad. */
#define SHEAR_HASH_WORKER_BYTES \
  ((uint64_t)RANDOMX_ARGON_MEMORY * 1024ull + (uint64_t)RANDOMX_SCRATCHPAD_L3)

typedef struct HashSearch HashSearch;

typedef struct {
  pthread_mutex_t mu;
  pthread_cond_t wake;
  pthread_cond_t done;
  pthread_t thread;
  int sync_ready;
  int started;
  int stop;
  int phase;
  const unsigned char *headers;
  const unsigned char *keys;
  unsigned char *outs;
  int *rcs;
  uint64_t *t0;
  uint64_t *t1;
  int *mine;
  int mine_n;
  int fail_at;
  HashSearch *search;
  uint64_t range_lo;
  uint64_t range_hi;
  int hashed;
  int job_rc;
  uint64_t self_id;
  char job_backend[16];
  randomx_cache *cache;
  randomx_vm *vm;
  randomx_flags flags;
  unsigned char key[32];
  int have_key;
  char bound_backend[16];
} ShearHashWorker;

static ShearHashWorker g_hash_workers[SHEAR_HASH_WORKERS_MAX];
static pthread_once_t g_hash_pool_once = PTHREAD_ONCE_INIT;
static int g_hash_pool_ready = 0;
static pthread_mutex_t g_hash_batch_mu = PTHREAD_MUTEX_INITIALIZER;
/* The pool's thread count. Written by setHashWorkers under g_hash_batch_mu
 * while g_hash_pool_begun is 0. The first batch or search sets that to 1,
 * and the count stays. */
static int g_hash_nworkers = SHEAR_HASH_WORKERS_DEFAULT;
static atomic_int g_hash_pool_begun = 0;
/* Serializes the making of a light-JIT VM only (the JIT compile). A worker's cache is
 * allocated without the JIT flag and set up outside it: the key set-up, which is nearly all
 * the cost of a header of a new key, runs on every worker at once. A light VM compiles its
 * own code from the cache's programs (CompiledLightVm::setCache) and never calls the
 * cache's own compiled code, which only a dataset build uses. */
static pthread_mutex_t g_jit_bind_mu = PTHREAD_MUTEX_INITIALIZER;
/* qsort comparator state. Touched only while g_hash_batch_mu is held, before workers run. */
static const unsigned char *g_sort_keys;

/* The Windows clock and the qpcToNs export both use this. freq 0 yields 0.
 * The product is 128-bit so a large counter cannot wrap before the divide. */
static uint64_t qpc_to_ns(uint64_t counter, uint64_t freq) {
  if (freq == 0) return 0;
  unsigned __int128 prod = (unsigned __int128)counter * 1000000000ull;
  return (uint64_t)(prod / freq);
}

#if defined(_WIN32)
static uint64_t g_qpc_freq = 0;
static pthread_once_t g_qpc_once = PTHREAD_ONCE_INIT;

static void qpc_freq_init(void) {
  LARGE_INTEGER freq;
  if (QueryPerformanceFrequency(&freq) && freq.QuadPart > 0) {
    g_qpc_freq = (uint64_t)freq.QuadPart;
  }
}
#endif

static uint64_t mono_ns(void) {
#if defined(_WIN32)
  pthread_once(&g_qpc_once, qpc_freq_init);
  LARGE_INTEGER c;
  QueryPerformanceCounter(&c);
  return qpc_to_ns((uint64_t)c.QuadPart, g_qpc_freq);
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
#endif
}

static int parse_u64_dec(const char *s, size_t n, uint64_t *out) {
  if (!s || n == 0) return -1;
  uint64_t v = 0;
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c < '0' || c > '9') return -1;
    uint64_t d = (uint64_t)(c - '0');
    if (v > (UINT64_MAX - d) / 10ull) return -1;
    v = v * 10ull + d;
  }
  *out = v;
  return 0;
}

static int env_index(const char *name) {
  const char *s = getenv(name);
  if (!s || !*s) return -1;
  char *end = NULL;
  errno = 0;
  long v = strtol(s, &end, 10);
  if (end == s || *end != '\0' || errno != 0 || v < 0 || v > 1000000) return -1;
  return (int)v;
}

static uint64_t this_thread_id(void) {
  pthread_t self = pthread_self();
  uint64_t id = 0;
  size_t n = sizeof(self) < sizeof(id) ? sizeof(self) : sizeof(id);
  memcpy(&id, &self, n);
  return id;
}

static const char *batch_mode(const char *backend) {
  if (backend && strncmp(backend, "jit", 3) == 0) return "jit";
  return "interpreter";
}

static randomx_flags flags_interpreter(void) {
  randomx_flags f = randomx_get_flags();
  f = (randomx_flags)(f & ~RANDOMX_FLAG_FULL_MEM);
  f = (randomx_flags)(f & ~RANDOMX_FLAG_JIT);
  f = (randomx_flags)(f | RANDOMX_FLAG_LARGE_PAGES);
  return f;
}

static randomx_flags flags_jit_light(void) {
  randomx_flags f = randomx_get_flags();
  f = (randomx_flags)(f & ~RANDOMX_FLAG_FULL_MEM);
  f = (randomx_flags)(f | RANDOMX_FLAG_JIT | RANDOMX_FLAG_HARD_AES | RANDOMX_FLAG_LARGE_PAGES);
  return f;
}

static void worker_drop_rx(ShearHashWorker *w) {
  if (w->vm) {
    randomx_destroy_vm(w->vm);
    w->vm = NULL;
  }
  if (w->cache) {
    randomx_release_cache(w->cache);
    w->cache = NULL;
  }
  w->have_key = 0;
  w->bound_backend[0] = 0;
}

static randomx_cache *alloc_cache_fallback(randomx_flags *flags) {
  randomx_cache *cache = randomx_alloc_cache(*flags);
  if (!cache && (*flags & RANDOMX_FLAG_LARGE_PAGES)) {
    *flags = (randomx_flags)(*flags & ~RANDOMX_FLAG_LARGE_PAGES);
    cache = randomx_alloc_cache(*flags);
  }
  if (!cache && (*flags & RANDOMX_FLAG_JIT)) {
    *flags = flags_interpreter();
    cache = randomx_alloc_cache(*flags);
    if (!cache && (*flags & RANDOMX_FLAG_LARGE_PAGES)) {
      *flags = (randomx_flags)(*flags & ~RANDOMX_FLAG_LARGE_PAGES);
      cache = randomx_alloc_cache(*flags);
    }
  }
  return cache;
}

static randomx_vm *create_vm_fallback(randomx_flags *flags, randomx_cache *cache) {
  randomx_vm *vm = randomx_create_vm(*flags, cache, NULL);
  if (!vm && (*flags & RANDOMX_FLAG_LARGE_PAGES)) {
    randomx_flags dropped = (randomx_flags)(*flags & ~RANDOMX_FLAG_LARGE_PAGES);
    vm = randomx_create_vm(dropped, cache, NULL);
    if (vm) *flags = dropped;
  }
  return vm;
}

static randomx_vm *create_vm_bound(randomx_flags *flags, randomx_cache *cache) {
  int jit = (*flags & RANDOMX_FLAG_JIT) != 0;
  if (jit) pthread_mutex_lock(&g_jit_bind_mu);
  randomx_vm *vm = create_vm_fallback(flags, cache);
  if (jit) pthread_mutex_unlock(&g_jit_bind_mu);
  return vm;
}

/* Rebuild this worker's private cache and VM. No dataset, no FULL_MEM, no shear_hash(). */
static int worker_bind_inner(ShearHashWorker *w, const unsigned char key[32], const char *backend) {
  const char *want = batch_mode(backend);
  randomx_flags flags = (strcmp(want, "jit") == 0) ? flags_jit_light() : flags_interpreter();
  int same_mode = w->cache && w->bound_backend[0] && strcmp(w->bound_backend, want) == 0;
  if (w->vm) {
    randomx_destroy_vm(w->vm);
    w->vm = NULL;
  }
  if (!same_mode && w->cache) {
    randomx_release_cache(w->cache);
    w->cache = NULL;
    w->have_key = 0;
  }
  if (!w->cache) {
    /* The cache itself never has the JIT flag (above); the VM keeps it. */
    randomx_flags got = (randomx_flags)(flags & ~RANDOMX_FLAG_JIT);
    w->cache = alloc_cache_fallback(&got);
    if (!w->cache) {
      w->have_key = 0;
      w->bound_backend[0] = 0;
      return -1;
    }
    flags = (randomx_flags)(got | (flags & RANDOMX_FLAG_JIT));
  } else {
    flags = w->flags;
  }
  randomx_init_cache(w->cache, key, 32);
  randomx_vm *vm = create_vm_bound(&flags, w->cache);
  if (!vm && (flags & RANDOMX_FLAG_JIT)) {
    randomx_release_cache(w->cache);
    flags = flags_interpreter();
    w->cache = alloc_cache_fallback(&flags);
    if (!w->cache) {
      w->have_key = 0;
      w->bound_backend[0] = 0;
      return -1;
    }
    randomx_init_cache(w->cache, key, 32);
    vm = create_vm_fallback(&flags, w->cache);
  }
  if (!vm) {
    if (w->cache) randomx_release_cache(w->cache);
    w->cache = NULL;
    w->have_key = 0;
    w->bound_backend[0] = 0;
    return -1;
  }
  w->vm = vm;
  w->flags = flags;
  memcpy(w->key, key, 32);
  w->have_key = 1;
  snprintf(w->bound_backend, sizeof w->bound_backend, "%s",
           (flags & RANDOMX_FLAG_JIT) ? "jit" : "interpreter");
  return 0;
}

static int worker_bind(ShearHashWorker *w, const unsigned char key[32], const char *backend) {
  return worker_bind_inner(w, key, backend);
}

static int worker_ensure(ShearHashWorker *w, const unsigned char key[32], const char *backend) {
  const char *want = batch_mode(backend);
  if (w->vm && w->cache && w->have_key &&
      strcmp(w->bound_backend, want) == 0 &&
      memcmp(w->key, key, 32) == 0) {
    return 0;
  }
  return worker_bind(w, key, backend);
}

static void hash_one(ShearHashWorker *w, int idx, const unsigned char *headers, unsigned char *outs,
                      int *rcs, uint64_t *t0, uint64_t *t1, int fail_at, int *hashed, int *job_rc) {
  if (fail_at == idx) {
    rcs[idx] = -1;
    memset(outs + (size_t)idx * 32, 0, 32);
    *job_rc = -1;
    return;
  }
  uint64_t a = mono_ns();
  randomx_calculate_hash(w->vm, headers + (size_t)idx * SHEAR_HEADER_LEN, SHEAR_HEADER_LEN,
                         outs + (size_t)idx * 32);
  uint64_t b = mono_ns();
  /* Leave a zero-width span as measured. Do not invent overlap by bumping b. */
  t0[idx] = a;
  t1[idx] = b;
  rcs[idx] = 0;
  (*hashed)++;
}

/* jit-full: this batch thread hashes through shear_hash, on the one shared dataset.
 * jit and the interpreter stay on the private light cache above. A failure leaves
 * no digest. */
static void hash_one_shared(int idx, const unsigned char *headers, unsigned char *outs,
                            int *rcs, uint64_t *t0, uint64_t *t1, int fail_at,
                            int *hashed, int *job_rc) {
  if (fail_at == idx) {
    rcs[idx] = -1;
    memset(outs + (size_t)idx * 32, 0, 32);
    *job_rc = -1;
    return;
  }
  uint64_t a = mono_ns();
  int rc = shear_hash(headers + (size_t)idx * SHEAR_HEADER_LEN, outs + (size_t)idx * 32);
  uint64_t b = mono_ns();
  t0[idx] = a;
  t1[idx] = b;
  if (rc != 0) {
    rcs[idx] = -1;
    memset(outs + (size_t)idx * 32, 0, 32);
    *job_rc = -1;
    return;
  }
  rcs[idx] = 0;
  (*hashed)++;
}

/* One search at a time. The coordinator holds g_hash_batch_mu until every
 * thread has stopped, and publishes this before it wakes them. */
struct HashSearch {
  unsigned char header[SHEAR_HEADER_LEN];
  unsigned char key[32];
  uint64_t start_nonce;
  uint64_t work;
  unsigned char *mark;
  size_t mark_len;
  _Atomic uint64_t hashed;
  _Atomic uint64_t next;
  uint64_t count;
  int peers;
  atomic_int won;
  atomic_int failed;
  uint64_t win_nonce;
  unsigned char win_digest[32];
};

static int digest_is_zero(const unsigned char d[32]) {
  unsigned char any = 0;
  for (int i = 0; i < 32; i++) any |= d[i];
  return any == 0;
}

/* hash * work < 2^256. work is at least 1 and fits in 64 bits. */
static int meets_work(const unsigned char hash[32], uint64_t work) {
  uint64_t limb[4];
  for (int i = 0; i < 4; i++) {
    uint64_t v = 0;
    for (int b = 0; b < 8; b++) v = (v << 8) | hash[i * 8 + b];
    limb[i] = v;
  }
  unsigned __int128 carry = 0;
  for (int i = 3; i >= 0; i--) {
    unsigned __int128 prod = (unsigned __int128)limb[i] * work + carry;
    carry = prod >> 64;
  }
  return carry == 0;
}

static uint64_t nonce_at(uint64_t start, uint64_t index) {
  const uint64_t low_mask = (1ull << 56) - 1ull;
  uint64_t high = start & ~low_mask;
  uint64_t low = ((start & low_mask) + index) & low_mask;
  return high | low;
}

static void write_u64_le(unsigned char *p, uint64_t v) {
  for (int i = 0; i < 8; i++) p[i] = (unsigned char)((v >> (8 * i)) & 0xff);
}

static uint64_t read_u64_le(const unsigned char *p) {
  uint64_t v = 0;
  for (int i = 0; i < 8; i++) v |= (uint64_t)p[i] << (8 * i);
  return v;
}

static void publish_finished(HashSearch *s) {
  if (s->mark == NULL || s->mark_len < 16) return;
  uint64_t n = atomic_load(&s->hashed);
  __atomic_store_n((uint64_t *)(void *)(s->mark + 8), n, __ATOMIC_RELAXED);
}

static void worker_search(ShearHashWorker *w, HashSearch *s, const char *backend) {
  /* A test can name one worker that cannot make its VM. It waits until another
   * worker has taken a nonce, then fails, so a share already in flight remains. */
  if (w->fail_at >= 0) {
    if (s->peers > 1) {
      while (atomic_load(&s->next) == 0 &&
             __atomic_load_n(s->mark, __ATOMIC_ACQUIRE) == 0) {
      }
    }
    atomic_store(&s->failed, 1);
    __atomic_store_n(s->mark, (unsigned char)1, __ATOMIC_RELEASE);
    publish_finished(s);
    return;
  }
  int shared = strcmp(backend, "jit-full") == 0;
  if (!shared && worker_ensure(w, s->key, backend) != 0) {
    atomic_store(&s->failed, 1);
    __atomic_store_n(s->mark, (unsigned char)1, __ATOMIC_RELEASE);
    publish_finished(s);
    return;
  }
  unsigned char hdr[SHEAR_HEADER_LEN];
  memcpy(hdr, s->header, SHEAR_HEADER_LEN);
  for (;;) {
    if (__atomic_load_n(s->mark, __ATOMIC_ACQUIRE) != 0) break;
    if (atomic_load(&s->won) != 0 || atomic_load(&s->failed) != 0) break;
    uint64_t index = atomic_fetch_add(&s->next, (uint64_t)1);
    if (index >= s->count) break;
    write_u64_le(hdr + 112, nonce_at(s->start_nonce, index));
    unsigned char dig[32];
    int rc = 0;
    if (shared) rc = shear_hash(hdr, dig);
    else randomx_calculate_hash(w->vm, hdr, SHEAR_HEADER_LEN, dig);
    uint64_t done = atomic_fetch_add(&s->hashed, (uint64_t)1) + 1;
    if ((done & 31ull) == 0) publish_finished(s);
    if (rc != 0 || digest_is_zero(dig)) {
      atomic_store(&s->failed, 1);
      __atomic_store_n(s->mark, (unsigned char)1, __ATOMIC_RELEASE);
      break;
    }
    if (meets_work(dig, s->work)) {
      int expected = 0;
      if (atomic_compare_exchange_strong(&s->won, &expected, 1)) {
        s->win_nonce = nonce_at(s->start_nonce, index);
        memcpy(s->win_digest, dig, 32);
        __atomic_store_n(s->mark, (unsigned char)1, __ATOMIC_RELEASE);
      }
      break;
    }
  }
  publish_finished(s);
}

static void *hash_worker_main(void *arg) {
  ShearHashWorker *w = (ShearHashWorker *)arg;
  pthread_mutex_lock(&w->mu);
  for (;;) {
    while (w->phase != 1 && !w->stop) pthread_cond_wait(&w->wake, &w->mu);
    if (w->stop) {
      pthread_mutex_unlock(&w->mu);
      return NULL;
    }
    const unsigned char *headers = w->headers;
    const unsigned char *keys = w->keys;
    unsigned char *outs = w->outs;
    int *rcs = w->rcs;
    uint64_t *t0 = w->t0;
    uint64_t *t1 = w->t1;
    int *mine = w->mine;
    int mine_n = w->mine_n;
    int fail_at = w->fail_at;
    HashSearch *search = w->search;
    char backend[16];
    snprintf(backend, sizeof backend, "%s", w->job_backend);
    pthread_mutex_unlock(&w->mu);

    int hashed = 0;
    int job_rc = 0;
    if (search) {
      worker_search(w, search, backend);
      pthread_mutex_lock(&w->mu);
      w->hashed = 0;
      w->job_rc = 0;
      w->self_id = this_thread_id();
      w->phase = 2;
      pthread_cond_signal(&w->done);
      continue;
    }
    int shared = strcmp(backend, "jit-full") == 0;
    int i = 0;
    while (i < mine_n && job_rc == 0) {
      int idx0 = mine[i];
      const unsigned char *key = keys + (size_t)idx0 * 32;
      int j = i + 1;
      while (j < mine_n && memcmp(keys + (size_t)mine[j] * 32, key, 32) == 0) j++;
      if (!shared && worker_ensure(w, key, backend) != 0) {
        job_rc = -1;
        for (int k = i; k < mine_n; k++) {
          int idx = mine[k];
          rcs[idx] = -1;
          memset(outs + (size_t)idx * 32, 0, 32);
        }
        break;
      }
      for (int k = i; k < j && job_rc == 0; k++) {
        if (shared) hash_one_shared(mine[k], headers, outs, rcs, t0, t1, fail_at, &hashed, &job_rc);
        else hash_one(w, mine[k], headers, outs, rcs, t0, t1, fail_at, &hashed, &job_rc);
      }
      i = j;
    }

    pthread_mutex_lock(&w->mu);
    w->hashed = hashed;
    w->job_rc = job_rc;
    w->self_id = this_thread_id();
    w->phase = 2;
    pthread_cond_signal(&w->done);
  }
}

static void worker_stop_join(ShearHashWorker *w) {
  if (w->started) {
    pthread_mutex_lock(&w->mu);
    w->stop = 1;
    pthread_cond_signal(&w->wake);
    pthread_mutex_unlock(&w->mu);
    pthread_join(w->thread, NULL);
    w->started = 0;
  }
  worker_drop_rx(w);
  if (w->sync_ready) {
    pthread_cond_destroy(&w->wake);
    pthread_cond_destroy(&w->done);
    pthread_mutex_destroy(&w->mu);
    w->sync_ready = 0;
  }
}

static void hash_pool_init(void) {
  int fail_create = env_index("SHEAR_HASH_POOL_FAIL_CREATE");
  int ready = 1;
  for (int i = 0; i < g_hash_nworkers; i++) {
    ShearHashWorker *w = &g_hash_workers[i];
    memset(w, 0, sizeof(*w));
    if (pthread_mutex_init(&w->mu, NULL) != 0) {
      ready = 0;
      break;
    }
    if (pthread_cond_init(&w->wake, NULL) != 0) {
      pthread_mutex_destroy(&w->mu);
      ready = 0;
      break;
    }
    if (pthread_cond_init(&w->done, NULL) != 0) {
      pthread_cond_destroy(&w->wake);
      pthread_mutex_destroy(&w->mu);
      ready = 0;
      break;
    }
    w->sync_ready = 1;
    int crc = (fail_create == i) ? EAGAIN : pthread_create(&w->thread, NULL, hash_worker_main, w);
    if (crc != 0) {
      ready = 0;
      break;
    }
    w->started = 1;
  }
  if (!ready) {
    for (int i = 0; i < g_hash_nworkers; i++) {
      ShearHashWorker *w = &g_hash_workers[i];
      if (w->started || w->sync_ready) worker_stop_join(w);
    }
    g_hash_pool_ready = 0;
    return;
  }
  g_hash_pool_ready = 1;
}

typedef struct {
  unsigned char *headers;
  unsigned char *keys;
  unsigned char *outs;
  int *rcs;
  uint64_t *t0;
  uint64_t *t1;
  uint64_t ids[SHEAR_HASH_WORKERS_MAX];
  int n;
  int workers;
} HashBatch;

static void hash_batch_free(HashBatch *b) {
  if (!b) return;
  free(b->headers);
  free(b->keys);
  free(b->outs);
  free(b->rcs);
  free(b->t0);
  free(b->t1);
  free(b);
}

static int cmp_key_idx(const void *pa, const void *pb) {
  int ia = *(const int *)pa;
  int ib = *(const int *)pb;
  int c = memcmp(g_sort_keys + (size_t)ia * 32, g_sort_keys + (size_t)ib * 32, 32);
  if (c != 0) return c;
  return (ia > ib) - (ia < ib);
}

static int hash_batch_run(HashBatch *b) {
  int *lists[SHEAR_HASH_WORKERS_MAX];
  int counts[SHEAR_HASH_WORKERS_MAX];
  memset(lists, 0, sizeof lists);
  memset(counts, 0, sizeof counts);
  pthread_mutex_lock(&g_hash_batch_mu);
  /* From here the count is fixed: setHashWorkers takes no other. */
  atomic_store(&g_hash_pool_begun, 1);
  pthread_once(&g_hash_pool_once, hash_pool_init);
  if (!g_hash_pool_ready) {
    pthread_mutex_unlock(&g_hash_batch_mu);
    return -2;
  }
  int use = b->n < g_hash_nworkers ? b->n : g_hash_nworkers;
  if (use < 1) {
    pthread_mutex_unlock(&g_hash_batch_mu);
    return -1;
  }
  int alloc_fail = 0;
  for (int i = 0; i < use; i++) {
    lists[i] = (int *)malloc((size_t)b->n * sizeof(int));
    if (!lists[i]) alloc_fail = 1;
  }
  if (alloc_fail) {
    for (int i = 0; i < use; i++) free(lists[i]);
    pthread_mutex_unlock(&g_hash_batch_mu);
    return -1;
  }
  for (int i = 0; i < b->n; i++) {
    int slot = i % use;
    lists[slot][counts[slot]++] = i;
  }
  g_sort_keys = b->keys;
  for (int i = 0; i < use; i++) {
    if (counts[i] > 1) qsort(lists[i], (size_t)counts[i], sizeof(int), cmp_key_idx);
  }
  g_sort_keys = NULL;

  const char *be = shear_hash_backend();
  char backend[16];
  snprintf(backend, sizeof backend, "%.15s", be ? be : "interpreter");
  int fail_at = env_index("SHEAR_HASH_BATCH_FAIL_AT");

  for (int i = 0; i < use; i++) {
    ShearHashWorker *w = &g_hash_workers[i];
    pthread_mutex_lock(&w->mu);
    w->headers = b->headers;
    w->keys = b->keys;
    w->outs = b->outs;
    w->rcs = b->rcs;
    w->t0 = b->t0;
    w->t1 = b->t1;
    w->mine = lists[i];
    w->mine_n = counts[i];
    w->search = NULL;
    w->fail_at = fail_at;
    w->hashed = 0;
    w->job_rc = 0;
    snprintf(w->job_backend, sizeof w->job_backend, "%s", backend);
    w->phase = 1;
    pthread_cond_signal(&w->wake);
    pthread_mutex_unlock(&w->mu);
  }
  b->workers = 0;
  int job_rc = 0;
  for (int i = 0; i < use; i++) {
    ShearHashWorker *w = &g_hash_workers[i];
    pthread_mutex_lock(&w->mu);
    while (w->phase != 2) pthread_cond_wait(&w->done, &w->mu);
    if (w->job_rc != 0 && job_rc == 0) job_rc = w->job_rc;
    if (w->hashed > 0) {
      int seen = 0;
      for (int k = 0; k < b->workers; k++) {
        if (b->ids[k] == w->self_id) seen = 1;
      }
      if (!seen && b->workers < SHEAR_HASH_WORKERS_MAX) {
        b->ids[b->workers] = w->self_id;
        b->workers++;
      }
    }
    w->phase = 0;
    w->mine = NULL;
    w->mine_n = 0;
    w->search = NULL;
    pthread_mutex_unlock(&w->mu);
    free(lists[i]);
    lists[i] = NULL;
  }
  pthread_mutex_unlock(&g_hash_batch_mu);
  if (job_rc != 0) return job_rc;
  for (int i = 0; i < b->n; i++) {
    if (b->rcs[i] != 0) return b->rcs[i];
  }
  return 0;
}

typedef struct {
  napi_async_work work;
  napi_deferred deferred;
  HashBatch *batch;
  int rc;
} HashAsync;

static napi_value promise_rejected(napi_env env, const char *code, const char *msg) {
  napi_deferred deferred;
  napi_value promise, err, msg_v, code_v;
  napi_create_promise(env, &deferred, &promise);
  napi_create_string_utf8(env, msg, NAPI_AUTO_LENGTH, &msg_v);
  if (code && code[0]) {
    napi_create_string_utf8(env, code, NAPI_AUTO_LENGTH, &code_v);
    napi_create_error(env, code_v, msg_v, &err);
  } else {
    napi_create_error(env, NULL, msg_v, &err);
  }
  napi_reject_deferred(env, deferred, err);
  return promise;
}

static void reject_deferred(napi_env env, napi_deferred deferred, const char *code, const char *msg) {
  napi_value err, msg_v, code_v;
  napi_create_string_utf8(env, msg, NAPI_AUTO_LENGTH, &msg_v);
  if (code && code[0]) {
    napi_create_string_utf8(env, code, NAPI_AUTO_LENGTH, &code_v);
    napi_create_error(env, code_v, msg_v, &err);
  } else {
    napi_create_error(env, NULL, msg_v, &err);
  }
  napi_reject_deferred(env, deferred, err);
}

static void hash_batch_execute(napi_env env, void *data) {
  (void)env;
  HashAsync *job = (HashAsync *)data;
  job->rc = hash_batch_run(job->batch);
}

static void hash_batch_complete(napi_env env, napi_status status, void *data) {
  HashAsync *job = (HashAsync *)data;
  HashBatch *b = job->batch;
  if (status != napi_ok) {
    reject_deferred(env, job->deferred, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
  } else if (job->rc == -2) {
    reject_deferred(env, job->deferred, NULL, "worker pool failed to start");
  } else if (job->rc != 0) {
    char msg[80];
    snprintf(msg, sizeof msg, "shear_hash failed (%d): no digest", job->rc);
    reject_deferred(env, job->deferred, "SHEAR_HASH_FAILED", msg);
  } else {
    napi_value out, digests, spans, ids, workers, mem;
    napi_create_object(env, &out);
    napi_create_array_with_length(env, (size_t)b->n, &digests);
    napi_create_array_with_length(env, (size_t)b->n, &spans);
    for (int i = 0; i < b->n; i++) {
      napi_value digest, span, s0, s1;
      char num[32];
      napi_create_buffer_copy(env, 32, b->outs + (size_t)i * 32, NULL, &digest);
      napi_set_element(env, digests, (uint32_t)i, digest);
      napi_create_object(env, &span);
      snprintf(num, sizeof num, "%" PRIu64, b->t0[i]);
      napi_create_string_utf8(env, num, NAPI_AUTO_LENGTH, &s0);
      snprintf(num, sizeof num, "%" PRIu64, b->t1[i]);
      napi_create_string_utf8(env, num, NAPI_AUTO_LENGTH, &s1);
      napi_set_named_property(env, span, "startNs", s0);
      napi_set_named_property(env, span, "endNs", s1);
      napi_set_element(env, spans, (uint32_t)i, span);
    }
    napi_create_array_with_length(env, (size_t)b->workers, &ids);
    for (int i = 0; i < b->workers; i++) {
      char hex[32];
      napi_value id;
      snprintf(hex, sizeof hex, "%" PRIx64, b->ids[i]);
      napi_create_string_utf8(env, hex, NAPI_AUTO_LENGTH, &id);
      napi_set_element(env, ids, (uint32_t)i, id);
    }
    napi_create_int32(env, b->workers, &workers);
    napi_create_double(env, (double)SHEAR_HASH_WORKER_BYTES, &mem);
    napi_set_named_property(env, out, "digests", digests);
    napi_set_named_property(env, out, "spans", spans);
    napi_set_named_property(env, out, "workerIds", ids);
    napi_set_named_property(env, out, "workers", workers);
    napi_set_named_property(env, out, "memoryPerWorker", mem);
    napi_resolve_deferred(env, job->deferred, out);
  }
  napi_delete_async_work(env, job->work);
  hash_batch_free(job->batch);
  free(job);
}

/* Returns a Promise. Validation failures reject that Promise; they do not throw
 * before the caller can observe it. One bad item rejects the whole batch and
 * yields no digests. Callers chunk at 256 and read digests from the resolved value. */
static napi_value hash_batch_fn(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1) {
    return promise_rejected(env, NULL, "headers must be an array of 128-byte buffers");
  }
  bool is_array = false;
  if (napi_is_array(env, argv[0], &is_array) != napi_ok || !is_array) {
    return promise_rejected(env, NULL, "headers must be an array of 128-byte buffers");
  }
  uint32_t n = 0;
  if (napi_get_array_length(env, argv[0], &n) != napi_ok) {
    return promise_rejected(env, NULL, "headers must be an array of 128-byte buffers");
  }
  if (n == 0) return promise_rejected(env, NULL, "header batch is empty");
  if (n > SHEAR_HASH_BATCH_MAX) {
    return promise_rejected(env, NULL, "header batch exceeds the limit of 256");
  }
  HashBatch *b = (HashBatch *)calloc(1, sizeof(*b));
  if (!b) return promise_rejected(env, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
  b->n = (int)n;
  b->headers = (unsigned char *)malloc((size_t)n * SHEAR_HEADER_LEN);
  b->keys = (unsigned char *)malloc((size_t)n * 32);
  b->outs = (unsigned char *)calloc((size_t)n, 32);
  b->rcs = (int *)malloc((size_t)n * sizeof(int));
  b->t0 = (uint64_t *)calloc((size_t)n, sizeof(uint64_t));
  b->t1 = (uint64_t *)calloc((size_t)n, sizeof(uint64_t));
  if (!b->headers || !b->keys || !b->outs || !b->rcs || !b->t0 || !b->t1) {
    hash_batch_free(b);
    return promise_rejected(env, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
  }
  for (uint32_t i = 0; i < n; i++) b->rcs[i] = -1;
  for (uint32_t i = 0; i < n; i++) {
    napi_value el;
    void *data = NULL;
    size_t len = 0;
    if (napi_get_element(env, argv[0], i, &el) != napi_ok ||
        napi_get_buffer_info(env, el, &data, &len) != napi_ok ||
        len != SHEAR_HEADER_LEN || !data) {
      hash_batch_free(b);
      return promise_rejected(env, NULL, "header must be 128 bytes");
    }
    memcpy(b->headers + (size_t)i * SHEAR_HEADER_LEN, data, SHEAR_HEADER_LEN);
    shear_key(b->headers + (size_t)i * SHEAR_HEADER_LEN, b->keys + (size_t)i * 32);
  }

  HashAsync *job = (HashAsync *)calloc(1, sizeof(*job));
  if (!job) {
    hash_batch_free(b);
    return promise_rejected(env, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
  }
  job->batch = b;
  napi_value promise, name;
  if (napi_create_promise(env, &job->deferred, &promise) != napi_ok) {
    hash_batch_free(b);
    free(job);
    return NULL;
  }
  napi_create_string_utf8(env, "shearhash.hashBatch", NAPI_AUTO_LENGTH, &name);
  if (napi_create_async_work(env, NULL, name, hash_batch_execute, hash_batch_complete, job, &job->work) != napi_ok ||
      napi_queue_async_work(env, job->work) != napi_ok) {
    if (job->work) napi_delete_async_work(env, job->work);
    reject_deferred(env, job->deferred, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
    hash_batch_free(b);
    free(job);
    return promise;
  }
  return promise;
}

/* hashBatchNow(headers): the same batch on the same workers, and it does not return until
 * the digests are made. It throws where hashBatch rejects: one bad item fails the whole
 * batch and yields no digests. Returns { digests, workers }. */
static napi_value hash_batch_now_fn(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  bool is_array = false;
  uint32_t n = 0;
  if (argc < 1 || napi_is_array(env, argv[0], &is_array) != napi_ok || !is_array ||
      napi_get_array_length(env, argv[0], &n) != napi_ok) {
    napi_throw_error(env, NULL, "headers must be an array of 128-byte buffers");
    return NULL;
  }
  if (n == 0) {
    napi_throw_error(env, NULL, "header batch is empty");
    return NULL;
  }
  if (n > SHEAR_HASH_BATCH_MAX) {
    napi_throw_error(env, NULL, "header batch exceeds the limit of 256");
    return NULL;
  }
  HashBatch *b = (HashBatch *)calloc(1, sizeof(*b));
  if (!b) {
    napi_throw_error(env, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
    return NULL;
  }
  b->n = (int)n;
  b->headers = (unsigned char *)malloc((size_t)n * SHEAR_HEADER_LEN);
  b->keys = (unsigned char *)malloc((size_t)n * 32);
  b->outs = (unsigned char *)calloc((size_t)n, 32);
  b->rcs = (int *)malloc((size_t)n * sizeof(int));
  b->t0 = (uint64_t *)calloc((size_t)n, sizeof(uint64_t));
  b->t1 = (uint64_t *)calloc((size_t)n, sizeof(uint64_t));
  if (!b->headers || !b->keys || !b->outs || !b->rcs || !b->t0 || !b->t1) {
    hash_batch_free(b);
    napi_throw_error(env, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
    return NULL;
  }
  for (uint32_t i = 0; i < n; i++) b->rcs[i] = -1;
  for (uint32_t i = 0; i < n; i++) {
    napi_value el;
    void *data = NULL;
    size_t len = 0;
    if (napi_get_element(env, argv[0], i, &el) != napi_ok ||
        napi_get_buffer_info(env, el, &data, &len) != napi_ok ||
        len != SHEAR_HEADER_LEN || !data) {
      hash_batch_free(b);
      napi_throw_error(env, NULL, "header must be 128 bytes");
      return NULL;
    }
    memcpy(b->headers + (size_t)i * SHEAR_HEADER_LEN, data, SHEAR_HEADER_LEN);
    shear_key(b->headers + (size_t)i * SHEAR_HEADER_LEN, b->keys + (size_t)i * 32);
  }
  int rc = hash_batch_run(b);
  if (rc == -2) {
    hash_batch_free(b);
    napi_throw_error(env, NULL, "worker pool failed to start");
    return NULL;
  }
  if (rc != 0) {
    /* No digest: outs may hold zeros, which meet any target. Never return them. */
    char msg[80];
    snprintf(msg, sizeof msg, "shear_hash failed (%d): no digest", rc);
    hash_batch_free(b);
    napi_throw_error(env, "SHEAR_HASH_FAILED", msg);
    return NULL;
  }
  napi_value out, digests, workers;
  napi_create_object(env, &out);
  napi_create_array_with_length(env, (size_t)b->n, &digests);
  for (int i = 0; i < b->n; i++) {
    napi_value digest;
    napi_create_buffer_copy(env, 32, b->outs + (size_t)i * 32, NULL, &digest);
    napi_set_element(env, digests, (uint32_t)i, digest);
  }
  napi_create_int32(env, b->workers, &workers);
  napi_set_named_property(env, out, "digests", digests);
  napi_set_named_property(env, out, "workers", workers);
  hash_batch_free(b);
  return out;
}

static napi_value qpc_to_ns_fn(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  char a[40], c[40];
  size_t na = 0, nc = 0;
  if (argc < 2 ||
      napi_get_value_string_utf8(env, argv[0], a, sizeof a, &na) != napi_ok ||
      napi_get_value_string_utf8(env, argv[1], c, sizeof c, &nc) != napi_ok ||
      na == 0 || na >= sizeof a - 1 || nc == 0 || nc >= sizeof c - 1) {
    napi_throw_error(env, NULL, "qpcToNs expects two decimal strings");
    return NULL;
  }
  uint64_t counter = 0, freq = 0;
  if (parse_u64_dec(a, na, &counter) != 0 || parse_u64_dec(c, nc, &freq) != 0) {
    napi_throw_error(env, NULL, "qpcToNs expects two decimal strings");
    return NULL;
  }
  char out[32];
  snprintf(out, sizeof out, "%" PRIu64, qpc_to_ns(counter, freq));
  napi_value v;
  napi_create_string_utf8(env, out, NAPI_AUTO_LENGTH, &v);
  return v;
}

/* setHashWorkers(n): the pool's thread count, a whole number from 1 to
 * SHEAR_HASH_WORKERS_MAX. true when taken; false once the first batch has
 * started the pool, which then keeps the count it started with. Any other
 * count throws. */
static napi_value set_hash_workers_fn(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  napi_valuetype t = napi_undefined;
  if (argc < 1 || napi_typeof(env, argv[0], &t) != napi_ok || t != napi_number) {
    napi_throw_type_error(env, NULL, "hash threads: give a whole number from 1 to " SHEAR_HASH_WORKERS_STR(SHEAR_HASH_WORKERS_MAX));
    return NULL;
  }
  double d = 0;
  napi_get_value_double(env, argv[0], &d);
  if (!(d >= 1 && d <= (double)SHEAR_HASH_WORKERS_MAX) || (double)(int)d != d) {
    napi_throw_range_error(env, NULL, "hash threads: give a whole number from 1 to " SHEAR_HASH_WORKERS_STR(SHEAR_HASH_WORKERS_MAX));
    return NULL;
  }
  bool taken = false;
  if (!atomic_load(&g_hash_pool_begun)) {
    pthread_mutex_lock(&g_hash_batch_mu);
    if (!atomic_load(&g_hash_pool_begun)) {
      g_hash_nworkers = (int)d;
      taken = true;
    }
    pthread_mutex_unlock(&g_hash_batch_mu);
  }
  napi_value v;
  napi_get_boolean(env, taken, &v);
  return v;
}

/* hashWorkers: the pool's thread count, as set, or the default. */
static napi_value hash_workers_get(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value v;
  napi_create_int32(env, g_hash_nworkers, &v);
  return v;
}

static napi_value pool_live_fn(napi_env env, napi_callback_info info) {
  (void)info;
  int live = 0;
  for (int i = 0; i < SHEAR_HASH_WORKERS_MAX; i++) {
    if (g_hash_workers[i].started) live++;
  }
  napi_value v;
  napi_create_int32(env, live, &v);
  return v;
}

/* How many times a RandomX key was set up (the cache built), ever. */
static napi_value key_builds_fn(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value v;
  napi_create_uint32(env, shear_hash_key_builds(), &v);
  return v;
}

/* hashSearch(header, workHex, count, stop): the threads share one nonce
 * counter. Each takes the next index, hashes it, then looks at stop. The
 * promise resolves to one nonce that met the target, or a count, and not
 * every digest. A taken index is always hashed, so none are skipped and
 * none are hashed twice. hashBatch is unchanged and still returns every
 * digest. */
static int parse_u64_hex(const char *s, size_t n, uint64_t *out) {
  if (n == 0 || n > 16) return -1;
  uint64_t v = 0;
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    unsigned d;
    if (c >= '0' && c <= '9') d = (unsigned)(c - '0');
    else if (c >= 'a' && c <= 'f') d = (unsigned)(c - 'a' + 10);
    else if (c >= 'A' && c <= 'F') d = (unsigned)(c - 'A' + 10);
    else return -1;
    v = (v << 4) | d;
  }
  *out = v;
  return 0;
}

/* A share already won is returned. The other thread's fault is told on the next search. */
static int g_pending_fail = 0;

static int hash_search_run(const unsigned char header[SHEAR_HEADER_LEN],
                           const unsigned char key[32],
                           uint64_t start_nonce,
                           uint64_t work,
                           uint64_t count,
                           unsigned char *mark,
                           size_t mark_len,
                           int *won,
                           uint64_t *nonce,
                           unsigned char digest[32],
                           uint64_t *hashes) {
  pthread_mutex_lock(&g_hash_batch_mu);
  atomic_store(&g_hash_pool_begun, 1);
  pthread_once(&g_hash_pool_once, hash_pool_init);
  if (!g_hash_pool_ready) {
    pthread_mutex_unlock(&g_hash_batch_mu);
    return -2;
  }
  if (g_pending_fail) {
    g_pending_fail = 0;
    pthread_mutex_unlock(&g_hash_batch_mu);
    return -3;
  }
  uint64_t use64 = count < (uint64_t)g_hash_nworkers ? count : (uint64_t)g_hash_nworkers;
  int use = (int)use64;
  if (use < 1) {
    pthread_mutex_unlock(&g_hash_batch_mu);
    return -1;
  }
  HashSearch s;
  memset(&s, 0, sizeof s);
  memcpy(s.header, header, SHEAR_HEADER_LEN);
  memcpy(s.key, key, 32);
  s.start_nonce = start_nonce;
  s.work = work;
  s.mark = mark;
  s.mark_len = mark_len;
  atomic_store(&s.hashed, 0);
  atomic_store(&s.next, 0);
  s.count = count;
  s.peers = use;
  atomic_store(&s.won, 0);
  atomic_store(&s.failed, 0);

  const char *be = shear_hash_backend();
  char backend[16];
  snprintf(backend, sizeof backend, "%.15s", be ? be : "interpreter");
  int fail_at = env_index("SHEAR_HASH_BATCH_FAIL_AT");
  for (int i = 0; i < use; i++) {
    ShearHashWorker *w = &g_hash_workers[i];
    pthread_mutex_lock(&w->mu);
    w->headers = NULL;
    w->keys = NULL;
    w->outs = NULL;
    w->rcs = NULL;
    w->t0 = NULL;
    w->t1 = NULL;
    w->mine = NULL;
    w->mine_n = 0;
    w->search = &s;
    w->range_lo = 0;
    w->range_hi = 0;
    w->fail_at = (fail_at == i) ? i : -1;
    w->hashed = 0;
    w->job_rc = 0;
    snprintf(w->job_backend, sizeof w->job_backend, "%s", backend);
    w->phase = 1;
    pthread_cond_signal(&w->wake);
    pthread_mutex_unlock(&w->mu);
  }
  for (int i = 0; i < use; i++) {
    ShearHashWorker *w = &g_hash_workers[i];
    pthread_mutex_lock(&w->mu);
    while (w->phase != 2) pthread_cond_wait(&w->done, &w->mu);
    w->phase = 0;
    w->mine = NULL;
    w->mine_n = 0;
    w->search = NULL;
    w->range_lo = 0;
    w->range_hi = 0;
    pthread_mutex_unlock(&w->mu);
  }
  int failed = atomic_load(&s.failed);
  *won = atomic_load(&s.won);
  *nonce = s.win_nonce;
  memcpy(digest, s.win_digest, 32);
  *hashes = atomic_load(&s.hashed);
  publish_finished(&s);
  int zero_win = *won && digest_is_zero(digest);
  if (*won && !zero_win && failed) g_pending_fail = 1;
  pthread_mutex_unlock(&g_hash_batch_mu);
  if (*won && !zero_win) return 0;
  if (failed || zero_win) return -3;
  *nonce = 0;
  memset(digest, 0, 32);
  return 0;
}

typedef struct {
  napi_async_work work;
  napi_deferred deferred;
  napi_ref mark_ref;
  unsigned char header[SHEAR_HEADER_LEN];
  unsigned char key[32];
  uint64_t start_nonce;
  uint64_t work_target;
  uint64_t count;
  unsigned char *mark;
  size_t mark_len;
  int rc;
  int won;
  uint64_t nonce;
  unsigned char digest[32];
  uint64_t hashes;
} HashSearchJob;

static void hash_search_execute(napi_env env, void *data) {
  (void)env;
  HashSearchJob *job = (HashSearchJob *)data;
  job->rc = hash_search_run(job->header, job->key, job->start_nonce, job->work_target,
                            job->count, job->mark, job->mark_len, &job->won, &job->nonce, job->digest,
                            &job->hashes);
}

static void hash_search_complete(napi_env env, napi_status status, void *data) {
  HashSearchJob *job = (HashSearchJob *)data;
  if (status != napi_ok || job->rc == -2) {
    reject_deferred(env, job->deferred, NULL, "worker pool failed to start");
  } else if (job->rc != 0) {
    reject_deferred(env, job->deferred, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
  } else {
    napi_value out, nonce_v, digest_v, hashes_v;
    napi_create_object(env, &out);
    if (job->won) {
      char num[32];
      snprintf(num, sizeof num, "%" PRIu64, job->nonce);
      napi_create_string_utf8(env, num, NAPI_AUTO_LENGTH, &nonce_v);
      napi_create_buffer_copy(env, 32, job->digest, NULL, &digest_v);
    } else {
      napi_get_null(env, &nonce_v);
      napi_get_null(env, &digest_v);
    }
    napi_create_double(env, (double)job->hashes, &hashes_v);
    napi_set_named_property(env, out, "nonce", nonce_v);
    napi_set_named_property(env, out, "digest", digest_v);
    napi_set_named_property(env, out, "hashes", hashes_v);
    napi_resolve_deferred(env, job->deferred, out);
  }
  if (job->mark_ref) napi_delete_reference(env, job->mark_ref);
  napi_delete_async_work(env, job->work);
  free(job);
}

static napi_value hash_search_fn(napi_env env, napi_callback_info info) {
  size_t argc = 4;
  napi_value argv[4];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 4) return promise_rejected(env, NULL, "header, target, count and stop mark are required");
  void *hdr = NULL;
  size_t hdr_len = 0;
  if (napi_get_buffer_info(env, argv[0], &hdr, &hdr_len) != napi_ok || hdr_len != SHEAR_HEADER_LEN || !hdr) {
    return promise_rejected(env, NULL, "header must be 128 bytes");
  }
  char hex[24];
  size_t hex_n = 0;
  if (napi_get_value_string_utf8(env, argv[1], hex, sizeof hex, &hex_n) != napi_ok || hex_n == 0 || hex_n > 16) {
    return promise_rejected(env, NULL, "work must be a hex target");
  }
  uint64_t work = 0;
  if (parse_u64_hex(hex, hex_n, &work) != 0 || work == 0) {
    return promise_rejected(env, NULL, "work must be a hex target");
  }
  napi_valuetype count_type = napi_undefined;
  double count_d = 0;
  if (napi_typeof(env, argv[2], &count_type) != napi_ok || count_type != napi_number ||
      napi_get_value_double(env, argv[2], &count_d) != napi_ok) {
    return promise_rejected(env, NULL, "nonce count must be a whole number from 1");
  }
  const double count_max = 9007199254740992.0;
  if (!(count_d >= 1.0 && count_d <= count_max)) {
    return promise_rejected(env, NULL, "nonce count must be a whole number from 1");
  }
  uint64_t count = (uint64_t)count_d;
  if ((double)count != count_d) {
    return promise_rejected(env, NULL, "nonce count must be a whole number from 1");
  }
  napi_typedarray_type mark_type = napi_uint8_array;
  size_t mark_len = 0;
  void *mark_data = NULL;
  napi_value mark_ab;
  size_t mark_off = 0;
  if (napi_get_typedarray_info(env, argv[3], &mark_type, &mark_len, &mark_data, &mark_ab, &mark_off) != napi_ok ||
      mark_type != napi_uint8_array || mark_data == NULL || mark_len < 1) {
    return promise_rejected(env, NULL, "stop mark must be a byte array");
  }
  HashSearchJob *job = (HashSearchJob *)calloc(1, sizeof(*job));
  if (!job) return promise_rejected(env, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
  memcpy(job->header, hdr, SHEAR_HEADER_LEN);
  shear_key(job->header, job->key);
  job->start_nonce = read_u64_le(job->header + 112);
  job->work_target = work;
  job->count = count;
  job->mark = (unsigned char *)mark_data;
  job->mark_len = mark_len;
  if (napi_create_reference(env, argv[3], 1, &job->mark_ref) != napi_ok) {
    free(job);
    return promise_rejected(env, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
  }
  napi_value promise, name;
  if (napi_create_promise(env, &job->deferred, &promise) != napi_ok) {
    napi_delete_reference(env, job->mark_ref);
    free(job);
    return NULL;
  }
  napi_create_string_utf8(env, "shearhash.hashSearch", NAPI_AUTO_LENGTH, &name);
  if (napi_create_async_work(env, NULL, name, hash_search_execute, hash_search_complete, job, &job->work) != napi_ok ||
      napi_queue_async_work(env, job->work) != napi_ok) {
    if (job->work) napi_delete_async_work(env, job->work);
    reject_deferred(env, job->deferred, "SHEAR_HASH_FAILED", "shear_hash failed (-1): no digest");
    napi_delete_reference(env, job->mark_ref);
    free(job);
    return promise;
  }
  return promise;
}

static napi_value init(napi_env env, napi_value exports) {
  if (!atomic_flag_test_and_set(&backend_defaulted)) shear_hash_set_backend("interpreter");
  napi_value h, k, b, p, batch, qpc, live, builds;
  napi_create_function(env, NULL, 0, hash_fn, NULL, &h);
  napi_create_function(env, NULL, 0, key_fn, NULL, &k);
  napi_create_function(env, NULL, 0, backend_fn, NULL, &b);
  napi_create_function(env, NULL, 0, hash_batch_fn, NULL, &batch);
  napi_create_function(env, NULL, 0, pages_fn, NULL, &p);
  napi_create_function(env, NULL, 0, qpc_to_ns_fn, NULL, &qpc);
  napi_create_function(env, NULL, 0, pool_live_fn, NULL, &live);
  napi_set_named_property(env, exports, "hash", h);
  napi_set_named_property(env, exports, "key", k);
  napi_set_named_property(env, exports, "backend", b);
  napi_set_named_property(env, exports, "hashBatch", batch);
  napi_set_named_property(env, exports, "pages", p);
  napi_set_named_property(env, exports, "qpcToNs", qpc);
  napi_set_named_property(env, exports, "poolLive", live);
  napi_create_function(env, NULL, 0, key_builds_fn, NULL, &builds);
  napi_set_named_property(env, exports, "keyBuilds", builds);
  napi_value batch_now, set_workers, worker_bytes, search;
  napi_create_function(env, NULL, 0, hash_batch_now_fn, NULL, &batch_now);
  napi_set_named_property(env, exports, "hashBatchNow", batch_now);
  napi_create_function(env, NULL, 0, hash_search_fn, NULL, &search);
  napi_set_named_property(env, exports, "hashSearch", search);
  napi_create_function(env, NULL, 0, set_hash_workers_fn, NULL, &set_workers);
  napi_set_named_property(env, exports, "setHashWorkers", set_workers);
  napi_property_descriptor workers_prop;
  memset(&workers_prop, 0, sizeof workers_prop);
  workers_prop.utf8name = "hashWorkers";
  workers_prop.getter = hash_workers_get;
  workers_prop.attributes = napi_enumerable;
  napi_define_properties(env, exports, 1, &workers_prop);
  napi_create_double(env, (double)SHEAR_HASH_WORKER_BYTES, &worker_bytes);
  napi_set_named_property(env, exports, "hashWorkerBytes", worker_bytes);
  return exports;
}

NAPI_MODULE(shearhash, init)
