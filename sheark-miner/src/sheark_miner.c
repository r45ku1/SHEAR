/*
 * ShearK-Miner — official SHE CPU miner for ShearHash-v3 (RandomX-lite).
 * Hashes the 128-byte Shear header. 1 hash = 1 tx.
 * Do not recut Shear-Miner 1.1 / 1.0.
 */
#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif
#endif
#include "shear_hash.h"
#include "dataset_mode.h"
#include "job_bits.h"
#include "stratum_tls.h"
#include "cb_check.h"
#include "phone_guard.h"
#include "../../crypto/share_stamp.h"
#include "sha256.h"

#include <openssl/evp.h>

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#if defined(__linux__)
#include <sched.h>
#endif

#if defined(_WIN32)
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <aclapi.h>
#define close_fd closesocket
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netdb.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#define close_fd close
#endif

#include "hash_prio.h"

#define DEFAULT_HOST "pool.shear.digital"
#define DEFAULT_PORT 443
#define LINE_CAP 8192
/* The connection buffer: one line may be a coinbase witness (R37), whose
 * canonical text grows with the coinbase rows. */
/* The longest line the miner holds. A coinbase witness of a large pool block
   is long (every payee row is in it); the server sends none longer
   (WITNESS_LINE_MAX). A longer line is dropped and its job refused. */
#define CONN_CAP (64 << 20)
#define HEX_CAP (SHEAR_HEADER_LEN * 2 + 16)
#define QCAP 8192
#define IN_FLIGHT_MAX 1
/* PSA-25: after a busy reply the queue waits before it sends again: the
 * shortest wait, doubled on each busy reply in a row up to the longest (the
 * pool's per-IP budget is counted over one second). A reply that is not busy
 * ends the run of busy replies. Read and written on the submit thread only. */
#define BUSY_BACKOFF_MIN_MS 100
#define BUSY_BACKOFF_MAX_MS 1000
static uint64_t g_busy_until_ms;
static uint64_t g_busy_backoff_ms;
#define DEFAULT_WORKER "worker"

static const char *g_user = NULL;
static char g_login[320];
static char g_dest[256];
/* R01a: the 128-byte mining-base certificate, as 256 lower-case hex (--mine-base). */
static char g_mine_base[257];
/* N5: the wallet's stats key (320 lower-case hex): the dest owner's 128-byte
 * delegation of a view key (ownerPub || viewPub || sig over
 * "shear-mine-view-deleg-v1" || lp(book) || dest20 || viewPub), then the
 * 32-byte view seed. It never goes on the command line, where ps shows it to
 * every user: it is read from a key file of this user at mode 0600 or
 * stricter (--view-key-file) or from SHEAR_VIEW_KEY. The login carries the
 * delegation; the seed signs only the pool's login challenge and is never
 * printed. It cannot spend. */
#define VIEW_DELEG_DOMAIN "shear-mine-view-deleg-v1"
#define VIEW_LOGIN_DOMAIN "shear-mine-view-login-v1"
#define VIEW_REQ_ID 4
static char g_view_deleg_hex[257];
static unsigned char g_view_deleg[128];
static unsigned char g_view_seed[32];
static int g_have_view = 0;
static int g_view_sent = 0;
/* N5: the pool fee dest this miner opted in to (--pool-fee-dest), or "" for
 * none. The view key signs a login challenge only when the pool states
 * exactly this fee dest. */
static char g_pool_fee_dest[200] = "";
/* R37: the coinbase check (cb_check.c). A job is hashed only after the
 * witness of its coinbase gives the header's merkle root and its rows pay
 * this miner (solo: a pot row; pool: no finder-fee row of another dest).
 * Rulings: Raskul, 12 Nov 2026 (R37 D1-D7): bytes only, no off switch. */
static int g_solo = 0;
static unsigned char g_cert[CB_CERT_LEN];
static char g_host_buf[256];
static const char *g_host = DEFAULT_HOST;
static int g_port = DEFAULT_PORT;
static int g_tls = 1;
static int g_require_tls = 0;
/* Default is stratum+ssl://pool.shear.digital:443. A tcp URL, a bare
   host:port, or --notls is cleartext and stays lab-only. */
static int g_cleartext_url = 0;
static const char *g_tls_ca = NULL;
static int g_threads = 0;
static int g_want_full = 1;
static int g_require_full = 0;
static int g_cpu_cores = 1;
static int g_cpu_threads = 1;
static volatile int g_stop = 0;
static atomic_uint_fast64_t g_hashes;
static uint64_t g_origin;

typedef struct {
  int gen;
  int share_bits;
  int block_bits;
  int height;
  char jobId[80];
  unsigned char header[SHEAR_HEADER_LEN];
  int have;
  /* The pool-view record of this jobId (0: not seen yet) and this header's
   * index among the headers the pool issued for it. */
  int rid;
  int stamp;
} JobSnap;

static pthread_mutex_t g_job_mu = PTHREAD_MUTEX_INITIALIZER;
static JobSnap g_main_job;
static JobSnap g_pending_job;
static int g_have_main = 0;
/* The pool's share-crediting state as the miner can know it, from the job
 * lines it receives (under g_job_mu). pool.js credits a submit when its
 * jobId is stored and
 *  - it is the pool's live job (the last base jobId the pool issued) or a
 *    finder job of it ("<live>.<n>", isLiveFinderJob), or
 *  - its job has the live job's parent (prevBlockHash: closedRound), or
 *  - it is prevJob (the base jobId issued before the live one) and
 *    now - prevJobAt < 12 s, prevJobAt being when the live one was issued
 *    (the issue path sets prevJob/prevJobAt only when the jobId changes;
 *    jobWithinGrace), or
 *  - the pool has no live job (freshTemplateState: an EVM mempool probe, a
 *    seal fault) and still holds the jobId (closedRound),
 * and its header is the job's current header or one of the
 * JOB_HEADER_HISTORY = 12 before it (candidateShareHeaders). A same-jobId
 * restamp adds a header and is not an issue; the pool aligns the live
 * job's finder jobs to each restamp (alignLiveFinderJobs), so they gain a
 * header too. The pool can also refuse what this view credits: it forgets
 * its jobs with no sign on the job lines (freshTemplateState,
 * forgetBatchJobs: seal faults, EVM mempool probes), and the store's block
 * path answers stale_job when its own record is gone. The stale reply is
 * the only sign. It retires the refused share's record and every record
 * that is not the live job; it does not retire the live job for good: the pool keeps a live jobId (restamps, new bits) and issues a new
 * one only on a block, so a later line for a retired jobId starts a fresh
 * record (the pool showing it live).
 *
 * A reconnect may reach a restarted pool. The store puts a per-process
 * nonce in every jobId, so no jobId is issued again: a jobId a new
 * connection shows is the same process's job, with its header history. So a
 * reconnect (clear_jobs) holds the kept queue until the new connection's
 * first job line, and credits a record only once a line of the new
 * connection shows it: the same jobId with the record's last header
 * confirms it with its history. The same jobId with another header means
 * restamps this view missed while away (their count unknown): it starts a
 * fresh record, so the old one's entries are dropped. A record no line of the new connection
 * shows is not credited. Every such drop is counted, and a block hit on the
 * live parent is a lost block (cause=reconnect). */
#define POOL_JOB_RING 64
#define POOL_HEADER_HISTORY 12
/* The pool's 12 s grace for prevJob (jobWithinGrace) starts when it issues
 * the job, before its template build (119-185 ms in the e2e) and the line's
 * trip here, and the submit's trip back adds to it; this view's clock starts
 * when the line arrives. An N-1 share is dropped this margin before the
 * bound, so it never reaches the pool past it (a loss only). */
#define SHEAR_N1_MARGIN_MS 1000
typedef struct {
  int rid;
  char jobId[80];
  unsigned char prev[32];
  unsigned char last[SHEAR_HEADER_LEN];
  int count;
  /* A stale reply refused a share of this record (see apply_ack). */
  int retired;
  /* A lost block hit of this record was logged (one line per record). */
  int lost_logged;
  /* The connection (g_pool_conn) whose job line last showed this record. */
  int conn;
  /* g_pool_ticks at its last header (its line, or a restamp counted on it). */
  unsigned tick;
} PoolJob;
static PoolJob g_pool_jobs[POOL_JOB_RING];
/* Bumped by every reconnect (clear_jobs). */
static int g_pool_conn = 0;
/* Set by a reconnect, cleared by the new connection's first job line: no
 * submit goes out meanwhile. */
static int g_pool_hold = 0;
static int g_pool_rid = 0;
static int g_pool_seq = 0;
/* Live headers seen: one per new live base and one per restamp of it. */
static unsigned g_pool_ticks = 0;
static char g_pool_live[80];
static unsigned char g_pool_live_prev[32];
static char g_pool_prev[80];
static uint64_t g_pool_live_at = 0;
/* The live base job's last header, to count its restamps. */
static unsigned char g_pool_live_header[SHEAR_HEADER_LEN];
static int g_pool_have_live_header = 0;
/* The timestamp and bits (header bytes 100..112) of the last line of the
 * live job or one of its finder jobs: a restamp moves them on every job of
 * the base (alignLiveFinderJobs copies them). */
static unsigned char g_pool_live_stamp[12];
static int g_pool_have_live_stamp = 0;

static void jobid_base(const char *id, char out[80]) {
  snprintf(out, 80, "%s", id);
  char *dot = strchr(out, '.');
  if (dot) *dot = 0;
}

static PoolJob *pool_find_locked(const char *jobId) {
  PoolJob *best = NULL;
  for (int i = 0; i < POOL_JOB_RING; i++) {
    PoolJob *r = &g_pool_jobs[i];
    if (r->rid > 0 && strcmp(r->jobId, jobId) == 0 && (!best || r->rid > best->rid)) best = r;
  }
  return best;
}

static PoolJob *pool_rec_locked(int rid) {
  if (rid <= 0) return NULL;
  PoolJob *r = &g_pool_jobs[rid % POOL_JOB_RING];
  return r->rid == rid ? r : NULL;
}
static uint64_t mono_ms(void);

/* A job line the pool issued (or, in tests, a job installed with no line).
 * Sets job->rid and job->stamp. Returns the retired record's rid when the
 * line revived one, else 0. */
static int pool_note_locked(JobSnap *job) {
  int revived = 0;
  uint64_t now = mono_ms();
  char base[80];
  /* The connection's first job line ends the reconnect hold. */
  g_pool_hold = 0;
  jobid_base(job->jobId, base);
  if (strcmp(base, g_pool_live) != 0) {
    if (g_pool_live[0]) snprintf(g_pool_prev, sizeof(g_pool_prev), "%s", g_pool_live);
    snprintf(g_pool_live, sizeof(g_pool_live), "%s", base);
    g_pool_live_at = now;
    g_pool_seq++;
    g_pool_ticks++;
    memcpy(g_pool_live_prev, job->header + 4, 32);
    g_pool_have_live_header = 0;
    g_pool_have_live_stamp = 0;
  }
  if (strcmp(base, job->jobId) == 0) {
    memcpy(g_pool_live_prev, job->header + 4, 32);
    /* Every restamp of the live job (a new header on its base jobId) is a
     * new header of each of its finder jobs: the pool aligns them to it
     * (alignLiveFinderJobs). Counted here, however the base's own record is
     * then found, made or revived. */
    if (g_pool_have_live_header && memcmp(g_pool_live_header, job->header, SHEAR_HEADER_LEN) != 0) {
      size_t bl = strlen(base);
      g_pool_ticks++;
      for (int i = 0; i < POOL_JOB_RING; i++) {
        PoolJob *f = &g_pool_jobs[i];
        if (f->rid > 0 && strncmp(f->jobId, base, bl) == 0 && f->jobId[bl] == '.') {
          f->count++;
          f->tick = g_pool_ticks;
        }
      }
    }
    memcpy(g_pool_live_header, job->header, SHEAR_HEADER_LEN);
    g_pool_have_live_header = 1;
  } else if (strcmp(base, g_pool_live) == 0 && g_pool_have_live_stamp
             && memcmp(g_pool_live_stamp, job->header + 100, 12) != 0) {
    /* A finder job of the live base with a new timestamp or bits: the pool
     * restamped the base (its history moved) and aligned every finder job.
     * A payout-aimed session gets each restamp only as its aimed line, so
     * this line is the base's restamp too: one header more for the base
     * record and for every other finder job of it (this line's own record
     * counts its new header below). */
    size_t bl = strlen(base);
    g_pool_ticks++;
    for (int i = 0; i < POOL_JOB_RING; i++) {
      PoolJob *f = &g_pool_jobs[i];
      if (f->rid <= 0 || strcmp(f->jobId, job->jobId) == 0) continue;
      if (strcmp(f->jobId, base) == 0 || (strncmp(f->jobId, base, bl) == 0 && f->jobId[bl] == '.')) {
        f->count++;
        f->tick = g_pool_ticks;
      }
    }
  }
  if (strcmp(base, g_pool_live) == 0) {
    memcpy(g_pool_live_stamp, job->header + 100, 12);
    g_pool_have_live_stamp = 1;
  }
  PoolJob *r = pool_find_locked(job->jobId);
  if (r && r->conn != g_pool_conn) {
    /* The first line of this jobId since a reconnect. The pool never issues
     * a jobId again (a per-process nonce in each), so the jobId is the same
     * process's job. The record's last header again: confirmed, with its
     * header history (the pool keeps it). Another header: restamps this
     * view missed while away, so its count is unknown; the record is
     * retired, its entries stay out and a fresh one starts below. */
    if (!r->retired && memcmp(r->last, job->header, SHEAR_HEADER_LEN) == 0) {
      r->conn = g_pool_conn;
    } else {
      r->retired = 1;
    }
  }
  if (r && r->retired) {
    /* The pool sent this jobId again: it is live there. A fresh record,
     * with the same header count; shares of the retired one stay out. */
    int count = r->count + (memcmp(r->last, job->header, SHEAR_HEADER_LEN) != 0 ? 1 : 0);
    revived = r->rid;
    g_pool_rid++;
    r = &g_pool_jobs[g_pool_rid % POOL_JOB_RING];
    memset(r, 0, sizeof(*r));
    r->rid = g_pool_rid;
    r->conn = g_pool_conn;
    snprintf(r->jobId, sizeof(r->jobId), "%s", job->jobId);
    memcpy(r->prev, job->header + 4, 32);
    memcpy(r->last, job->header, SHEAR_HEADER_LEN);
    r->count = count;
  } else if (r && memcmp(r->last, job->header, SHEAR_HEADER_LEN) != 0) {
    r->count++;
    memcpy(r->last, job->header, SHEAR_HEADER_LEN);
  } else if (!r) {
    g_pool_rid++;
    r = &g_pool_jobs[g_pool_rid % POOL_JOB_RING];
    memset(r, 0, sizeof(*r));
    r->rid = g_pool_rid;
    r->conn = g_pool_conn;
    snprintf(r->jobId, sizeof(r->jobId), "%s", job->jobId);
    memcpy(r->prev, job->header + 4, 32);
    memcpy(r->last, job->header, SHEAR_HEADER_LEN);
    r->count = 1;
  }
  r->tick = g_pool_ticks;
  job->rid = r->rid;
  job->stamp = r->count - 1;
  return revived;
}

/* 1 when share s is to be sent now (see the pool view above). Every share
 * sent is one the pool credits; not every share the pool would credit is
 * sent. A record the miner no longer holds is not submitted: a loss, never
 * a stale submit.
 * A job on the live parent that is not live (a forced reissue replaced it)
 * gets no restamps, so its history never trims it: the pool credits it at
 * any age (closedRound). With one submit in flight, a backlog of its shares
 * went out ahead of the live job's, and the live job's own shares aged out
 * of its 12-header history while they waited (the R46 stall). So the miner
 * DROPS such shares BY DESIGN once more than POOL_HEADER_HISTORY live
 * headers (about 130 s of restamps) came after the job's last header, the
 * same bound as the live job's own, although the pool would still credit
 * them: creditable old work is given up for live throughput. A block hit
 * (block) is never aged out and always sent; no share the pool would refuse
 * is ever sent. */
static int pool_credits_locked(int rid, int stamp, uint64_t now, int block) {
  PoolJob *r = pool_rec_locked(rid);
  if (!r || r->retired) return 0;
  /* Kept from before a reconnect, and no line of this connection showed it. */
  if (r->conn != g_pool_conn) return 0;
  if (r->count - 1 - stamp > POOL_HEADER_HISTORY) return 0;
  char base[80];
  jobid_base(r->jobId, base);
  if (strcmp(base, g_pool_live) == 0) return 1;
  if (memcmp(r->prev, g_pool_live_prev, 32) == 0
      && (block || g_pool_ticks - r->tick <= (unsigned)POOL_HEADER_HISTORY))
    return 1;
  int share_seq = strcmp(r->jobId, g_pool_prev) == 0 ? g_pool_seq - 1 : -1000;
  return shear_n1_share_kept(share_seq, g_pool_seq, (long long)(now - g_pool_live_at) + SHEAR_N1_MARGIN_MS);
}

static int g_have_pending = 0;
static int g_job_gen = 0;
static atomic_int g_job_seq;
static atomic_int g_share_bits_live;
static atomic_int g_block_bits_live;
static atomic_int g_share_bind_dest;
static unsigned char g_note_commit[32];
static unsigned char g_dest20[20];
static char g_dest20_hex[41];
static int g_have_note = 0;
/* Bumped only when the live header restamps. Workers copy under the mutex
 * on that change, not on every nonce. */
static atomic_uint g_stamp_seq;

typedef struct {
  char jobId[80];
  uint64_t nonce;
  int share_bits;
  int gen;
  int rid;
  int stamp;
  /* The digest meets the full block target of the header it hashed (the
   * pool's and node's block rule: block_hit_exact). */
  int block;
  /* That header's parent: a dropped block hit is a lost block only while
   * this is still the live parent. */
  unsigned char prev[32];
  char hash[65];
  /* The header it was hashed on (its nonce set), named in the submit: the
   * pool hashes that one only (each eased restamp is another key). */
  unsigned char header[SHEAR_HEADER_LEN];
  /* The digest itself: a block entry whose parent dies before it is sent is
   * judged again against its share width (PSA-28). */
  unsigned char digest[32];
} Share;

static pthread_mutex_t g_q_mu = PTHREAD_MUTEX_INITIALIZER;
static Share g_q[QCAP];
static int g_qhead = 0;
static int g_qtail = 0;
static uint64_t g_meets = 0;
static int g_accepted = 0;
static int g_rejected = 0;
static int g_stale = 0;
static int g_blocks = 0;
static int g_color = 1;

#define C_RST "\033[0m"
#define C_DIM "\033[2m"
#define C_GRN "\033[1;92m"
#define C_YEL "\033[1;93m"
#define C_RED "\033[1;91m"
#define C_CYN "\033[1;96m"
#define C_MAG "\033[1;95m"
#define C_WHT "\033[1;97m"


static atomic_int g_inflight = 0;
static Share g_sent;
static int g_have_sent = 0;
static int enqueue_front(const Share *s);
static void note_dropped_block_locked(const Share *s, const char *cause);
/* Bumped by every hash worker, enqueue_share_at and flush_shares. */
static atomic_uint_fast64_t g_dropped;
/* Block hits on the live parent that were dropped: lost blocks. */
static atomic_uint_fast64_t g_block_lost;
static uint64_t g_submitted = 0;
static uint64_t g_round0 = 0;
static double g_smooth_hs = 0;
static uint64_t g_rate_h0 = 0;
static time_t g_rate_t0 = 0;
#define RATE_MIN_DT 2
#define RATE_HOLD_FRAC 0.9
static int g_height = 0;
static char g_last_job[80];
static uint64_t g_last_nonce = 0;
static char g_last_hash[65];
static char g_last_ack_hash[65];
static time_t g_t0;
static int g_cpu_map[256];
static int g_cpu_map_n = 0;

static void fmt_hashrate(double hs, char *buf, size_t n);

/* The N-1 grace is the pool's rule in ms ((now - at) < 12000), so the switch
 * time is a monotonic clock in ms, not whole seconds. */
#ifdef SHEAR_TEST_HOOKS
/* Tests only: added to the clock, so a test can step time without sleeping. */
static int64_t g_test_clock_ms = 0;
#endif

static uint64_t mono_ms(void) {
  uint64_t ms;
#if defined(_WIN32)
  ms = (uint64_t)GetTickCount64();
#else
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  ms = (uint64_t)t.tv_sec * 1000u + (uint64_t)(t.tv_nsec / 1000000);
#endif
#ifdef SHEAR_TEST_HOOKS
  ms += (uint64_t)g_test_clock_ms;
#endif
  return ms;
}

typedef struct {
  int fd;
  char buf[CONN_CAP];
  int buflen;
  int skip;   /* a line longer than CONN_CAP is being dropped, up to its newline */
} Conn;

static void on_line_overflow(Conn *c);

static void on_sig(int s) {
  (void)s;
  g_stop = 1;
}

static void usage(FILE *out) {
  fprintf(out,
          "ShearK-Miner %s\n"
          "Shares are built by the lock-book miner entry. This program does not log in.\n\n"
          "  --user NAME                 worker name, 1 to 32 letters, digits, _ or -\n"
          "  --backend interpreter\n"
          "  --selftest\n"
          "  --verify HEADERHEX\n"
          "  --print-config\n"
          "  --bench [SECONDS]\n"
          "  --help\n",
          SHEAR_VERSION);
}

static int hex_nibble(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static int parse_header_hex(const char *hex, unsigned char out[SHEAR_HEADER_LEN]) {
  if (!hex || strlen(hex) < SHEAR_HEADER_LEN * 2) return -1;
  for (int i = 0; i < SHEAR_HEADER_LEN; i++) {
    int a = hex_nibble(hex[i * 2]);
    int b = hex_nibble(hex[i * 2 + 1]);
    if (a < 0 || b < 0) return -1;
    out[i] = (unsigned char)((a << 4) | b);
  }
  return 0;
}

static int valid_worker(const char *w) {
  size_t n = strlen(w);
  if (n < 1 || n > 32) return 0;
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)w[i];
    if (!(isalnum(c) || c == '_' || c == '-')) return 0;
  }
  return 1;
}

static int build_login(const char *user) {
  size_t n, i;
  int hex;
  if (!user || !valid_worker(user)) return 0;
  if (strncmp(user, "she1", 4) == 0 || strncmp(user, "shear1", 6) == 0 || strncmp(user, "ssa1", 4) == 0) return 0;
  n = strlen(user);
  if (n == 32) {
    hex = 1;
    for (i = 0; i < n; i++) if (hex_nibble(user[i]) < 0) { hex = 0; break; }
    if (hex) return 0;
  }
  snprintf(g_login, sizeof(g_login), "%s", user);
  g_user = g_login;
  return 1;
}

static const char BECH32_CS[] = "qpzry9x8gf2tvdw0s3jn54khce6mua7l";

static uint32_t bech32_polymod(const unsigned char *v, size_t n) {
  static const uint32_t gens[5] = { 0x3b6a57b2u, 0x26508e6du, 0x1ea119fau, 0x3d4233ddu, 0x2a1462b3u };
  uint32_t chk = 1;
  for (size_t i = 0; i < n; i++) {
    uint32_t b = chk >> 25;
    chk = ((chk & 0x1ffffffu) << 5) ^ v[i];
    for (int j = 0; j < 5; j++) if ((b >> j) & 1) chk ^= gens[j];
  }
  return chk;
}

/* user dest20. Copy dest is dest20||B (body ~91). Take first 20 payload bytes. */
static int dest20_from_user(const char *addr, unsigned char out[20]) {
  if (!addr || strncmp(addr, "user", 4) != 0) return -1;
  const char *body = addr + 4;
  size_t blen = strlen(body);
  if (blen < 7 || blen > 160) return -1;
  unsigned char vals[168];
  for (size_t i = 0; i < blen; i++) {
    const char *p = strchr(BECH32_CS, body[i]);
    if (!p) return -1;
    vals[i] = (unsigned char)(p - BECH32_CS);
  }
  unsigned char chkbuf[8 + 168];
  size_t n = 0;
  const char *hrp = "ssa";
  for (size_t i = 0; hrp[i]; i++) chkbuf[n++] = (unsigned char)(hrp[i] >> 5);
  chkbuf[n++] = 0;
  for (size_t i = 0; hrp[i]; i++) chkbuf[n++] = (unsigned char)(hrp[i] & 31);
  memcpy(chkbuf + n, vals, blen);
  n += blen;
  if (bech32_polymod(chkbuf, n) != 1) return -1;
  size_t data_n = blen - 6;
  if (data_n < 2) return -1;
  unsigned acc = 0, bits = 0, got = 0;
  for (size_t i = 1; i < data_n; i++) {
    acc = (acc << 5) | vals[i];
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      if (got < 20) out[got++] = (unsigned char)((acc >> bits) & 0xff);
    }
  }
  if (got != 20) return -1;
  return 0;
}

static void init_note_commit(void) {
  char addr[320];
  const char *src = g_dest[0] ? g_dest : g_login;
  snprintf(addr, sizeof(addr), "%s", src ? src : "");
  char *dot = strchr(addr, '.');
  if (dot) *dot = 0;
  unsigned char d20[20];
  if (dest20_from_user(addr, d20) != 0) {
    g_have_note = 0;
    g_dest20_hex[0] = 0;
    return;
  }
  memcpy(g_dest20, d20, 20);
  static const char *hx = "0123456789abcdef";
  for (int i = 0; i < 20; i++) {
    g_dest20_hex[i * 2] = hx[d20[i] >> 4];
    g_dest20_hex[i * 2 + 1] = hx[d20[i] & 0xf];
  }
  g_dest20_hex[40] = 0;
  shear_note_commit(d20, g_note_commit);
  g_have_note = 1;
}

/* Credited width is the LE high byte. The clamp lives in share_stamp.h. */
static uint64_t stamp_share_nonce(uint64_t n) {
  int sb = atomic_load_explicit(&g_share_bits_live, memory_order_relaxed);
  return shear_stamp_share_nonce(n, sb);
}

static int credit_bits_of_nonce(uint64_t nonce) {
  return shear_credit_bits_of_nonce(nonce);
}

/* The share target alone: the credit width in this nonce, dest-bound when
 * the job says shareBind=dest. */
static int share_target_hit(const unsigned char hash[32], uint64_t nonce) {
  int sb = credit_bits_of_nonce(nonce);
  /* Share credit is the byte in this nonce, not a later vardiff dial.
   * dest-bound submit only when the job says shareBind=dest. */
  if (sb < 0) return 0;
  if (atomic_load_explicit(&g_share_bind_dest, memory_order_relaxed) && g_have_note) {
    unsigned char bound[32];
    shear_share_bind(hash, g_note_commit, bound);
    return shear_meets_target(bound, sb);
  }
  return shear_meets_target(hash, sb);
}

static int share_or_block_hit(const unsigned char hash[32], uint64_t nonce) {
  int bb = atomic_load_explicit(&g_block_bits_live, memory_order_relaxed);
  if (bb > 0 && shear_meets_target(hash, bb)) return 1;
  return share_target_hit(hash, nonce);
}

static void device_inventory(void) {
#if defined(__APPLE__)
  FILE *fp = popen("sysctl -n hw.physicalcpu hw.logicalcpu", "r");
  if (fp) {
    int p = 0, l = 0;
    if (fscanf(fp, "%d %d", &p, &l) == 2) {
      if (p > 0) g_cpu_cores = p;
      if (l > 0) g_cpu_threads = l;
    }
    pclose(fp);
  }
#elif defined(_WIN32)
  SYSTEM_INFO si;
  GetSystemInfo(&si);
  g_cpu_threads = (int)si.dwNumberOfProcessors;
  g_cpu_cores = g_cpu_threads;
#else
  long n = sysconf(_SC_NPROCESSORS_ONLN);
  if (n > 0) g_cpu_threads = (int)n;
  g_cpu_cores = g_cpu_threads;
#if defined(__linux__)
  {
    int cpus[256], cores[256], seen[256], nn = 0, m = 0;
    memset(seen, 0, sizeof(seen));
    for (int cpu = 0; cpu < 256; cpu++) {
      char path[96];
      snprintf(path, sizeof(path), "/sys/devices/system/cpu/cpu%d/topology/core_id", cpu);
      FILE *f = fopen(path, "r");
      if (!f) break;
      int core = 0;
      if (fscanf(f, "%d", &core) != 1) {
        fclose(f);
        break;
      }
      fclose(f);
      cpus[nn] = cpu;
      cores[nn] = core;
      nn++;
    }
    for (int i = 0; i < nn; i++) {
      int c = cores[i] & 255;
      if (seen[c]) continue;
      seen[c] = 1;
      g_cpu_map[m++] = cpus[i];
    }
    for (int i = 0; i < nn; i++) {
      int already = 0;
      for (int j = 0; j < m; j++) if (g_cpu_map[j] == cpus[i]) already = 1;
      if (!already) g_cpu_map[m++] = cpus[i];
    }
    g_cpu_map_n = m;
    if (m > 0) {
      int uniq = 0;
      memset(seen, 0, sizeof(seen));
      for (int i = 0; i < nn; i++) {
        int c = cores[i] & 255;
        if (!seen[c]) {
          seen[c] = 1;
          uniq++;
        }
      }
      if (uniq > 0) g_cpu_cores = uniq;
    }
  }
#endif
#endif
  if (g_cpu_threads < 1) g_cpu_threads = 1;
  if (g_cpu_cores < 1) g_cpu_cores = 1;
}

static int tcp_connect(const char *host, int port) {
  char portstr[16];
  snprintf(portstr, sizeof(portstr), "%d", port);
  struct addrinfo hints, *res = NULL;
  memset(&hints, 0, sizeof(hints));
  hints.ai_socktype = SOCK_STREAM;
  if (getaddrinfo(host, portstr, &hints, &res) != 0) return -1;
  int fd = -1;
  for (struct addrinfo *p = res; p; p = p->ai_next) {
    fd = (int)socket(p->ai_family, p->ai_socktype, p->ai_protocol);
    if (fd < 0) continue;
    if (connect(fd, p->ai_addr, p->ai_addrlen) == 0) break;
    close_fd(fd);
    fd = -1;
  }
  freeaddrinfo(res);
  return fd;
}

static void conn_close(Conn *c) {
  if (!c) return;
  if (stratum_tls_active()) stratum_tls_close();
  if (c->fd >= 0) {
    close_fd(c->fd);
    c->fd = -1;
  }
  c->buflen = 0;
  c->skip = 0;
}

static int set_nonblock(int fd) {
#if defined(_WIN32)
  u_long n = 1;
  return ioctlsocket(fd, FIONBIO, &n) == 0 ? 0 : -1;
#else
  int fl = fcntl(fd, F_GETFL, 0);
  if (fl < 0) return -1;
  return fcntl(fd, F_SETFL, fl | O_NONBLOCK);
#endif
}

static int conn_open(Conn *c, const char *host, int port) {
  memset(c, 0, sizeof(*c));
  c->fd = -1;
  c->fd = tcp_connect(host, port);
  if (c->fd < 0) return -1;
  if (g_tls) {
    char err[160];
    err[0] = 0;
    if (stratum_tls_handshake(c->fd, host, g_tls_ca, NULL, err, sizeof(err)) != 0) {
      fprintf(stderr, "tls failed %s\n", err[0] ? err : "handshake");
      conn_close(c);
      return -1;
    }
  }
  if (set_nonblock(c->fd) != 0) {
    conn_close(c);
    return -1;
  }
  return 0;
}

static int conn_write(Conn *c, const char *buf, int n) {
  if (!c || c->fd < 0) return -1;
  if (stratum_tls_active()) return stratum_tls_write(buf, n);
  int w = (int)send(c->fd, buf, (size_t)n, 0);
  if (w == n) return 0;
#if defined(_WIN32)
  if (w < 0 && WSAGetLastError() == WSAEWOULDBLOCK) return 1;
#else
  if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 1;
#endif
  return -1;
}

static int conn_read(Conn *c) {
  if (!c || c->fd < 0) return -1;
  if (c->buflen >= CONN_CAP - 1) {
    /* A line longer than the miner holds: drop it to its newline, and refuse
       the job it answers (a witness) rather than wait for it for ever. */
    c->buflen = 0;
    if (!c->skip) {
      c->skip = 1;
      on_line_overflow(c);
    }
  }
  int space = CONN_CAP - 1 - c->buflen;
  if (stratum_tls_active()) {
    int n = stratum_tls_read(c->buf + c->buflen, space);
    if (n > 0) {
      c->buflen += n;
      c->buf[c->buflen] = 0;
      return n;
    }
    return n;
  }
  int n = (int)recv(c->fd, c->buf + c->buflen, (size_t)space, 0);
  if (n > 0) {
    c->buflen += n;
    c->buf[c->buflen] = 0;
    return n;
  }
  if (n == 0) return -1;
#if defined(_WIN32)
  if (WSAGetLastError() == WSAEWOULDBLOCK) return 0;
#else
  if (errno == EAGAIN || errno == EWOULDBLOCK) return 0;
#endif
  return -1;
}

static const char *json_colon(const char *json, const char *key) {
  char pat[80];
  snprintf(pat, sizeof(pat), "\"%s\"", key);
  const char *p = json;
  size_t plen = strlen(pat);
  while ((p = strstr(p, pat))) {
    const char *q = p + plen;
    while (*q && isspace((unsigned char)*q)) q++;
    if (*q == ':') return q + 1;
    p++;
  }
  return NULL;
}

static int json_token(const char *json, const char *key, char *out, size_t cap) {
  const char *v = json_colon(json, key);
  if (!v || cap < 2) return 0;
  while (*v && isspace((unsigned char)*v)) v++;
  if (*v == '"') {
    v++;
    size_t n = 0;
    while (*v && *v != '"' && n + 1 < cap) {
      if (*v == '\\' && v[1]) v++;
      out[n++] = *v++;
    }
    out[n] = 0;
    return 1;
  }
  size_t n = 0;
  while (*v && *v != ',' && *v != '}' && *v != ']' && !isspace((unsigned char)*v) && n + 1 < cap) {
    out[n++] = *v++;
  }
  out[n] = 0;
  return n > 0;
}

static int json_int(const char *json, const char *key, int *out) {
  char tok[32];
  if (!json_token(json, key, tok, sizeof(tok))) return 0;
  *out = atoi(tok);
  return 1;
}

static void identity_json(char *out, size_t cap, const char *login, int threads) {
  unsigned long long hashes = (unsigned long long)atomic_load_explicit(&g_hashes, memory_order_relaxed);
  double elapsed = (double)(time(NULL) - (g_t0 ? g_t0 : time(NULL)));
  if (elapsed < 1) elapsed = 1;
  double hs = g_smooth_hs > 0 ? g_smooth_hs : (double)hashes / elapsed;
  snprintf(out, cap,
           "\"login\":\"%s\",\"threads\":%d,\"cpuCores\":%d,\"cpuThreads\":%d,"
           "\"name\":\"%s\",\"client\":\"%s\",\"version\":\"%s\",\"algorithm\":\"%s\","
           "\"hashes\":%llu,\"hashrate\":%.0f",
           login, threads, g_cpu_cores, g_cpu_threads,
           SHEAR_MINER_NAME, SHEAR_CLIENT, SHEAR_VERSION, SHEAR_ALGO,
           hashes, hs);
}

/* P7 (c1120 round 3): the stats delegation goes out, and a stats challenge
 * or key is taken, only over TLS or on a line to this machine (a loopback
 * host). Over cleartext to another host the 30-day key would cross the
 * network in clear. A host name other than localhost counts as another
 * host, whatever it resolves to. */
static int view_host_loopback(const char *h) {
  if (!h) return 0;
  if (strcmp(h, "localhost") == 0 || strcmp(h, "::1") == 0 || strcmp(h, "[::1]") == 0) return 1;
  if (strncmp(h, "127.", 4) != 0) return 0;
  int dots = 0;
  for (const char *p = h + 4; *p; p++) {
    if (*p == '.') dots++;
    else if (*p < '0' || *p > '9') return 0;
  }
  return dots == 2;
}

static int view_wire_private(void) {
  return g_tls || view_host_loopback(g_host);
}

static int send_login(Conn *c, const char *login, int threads) {
  char ident[1800], line[4200];
  identity_json(ident, sizeof(ident), login, threads);
  g_view_sent = 0;
  int n = snprintf(line, sizeof(line),
                   "{\"id\":1,\"method\":\"login\",\"params\":{%s}}\n", ident);
  if (n < 0 || n >= (int)sizeof(line)) return -1;
  return conn_write(c, line, n) == 0 ? 0 : -1;
}

static int send_stats(Conn *c, const char *login, int threads) {
  char ident[1800], line[3800];
  identity_json(ident, sizeof(ident), login, threads);
  int n = snprintf(line, sizeof(line),
                   "{\"id\":3,\"method\":\"stats\",\"params\":{%s},%s}\n", ident, ident);
  return conn_write(c, line, n);
}

static int send_submit(Conn *c, const char *login, int threads, const char *jobId, uint64_t nonce, const char *hash,
                       const unsigned char *header) {
  char ident[1800], line[3800];
  /* The header it hashed (its nonce set): the pool hashes that one only,
   * and refuses a submit whose header is not one of the job's. */
  char hhex[SHEAR_HEADER_LEN * 2 + 1];
  if (!header) return -1;
  for (int i = 0; i < SHEAR_HEADER_LEN; i++) snprintf(hhex + i * 2, 3, "%02x", header[i]);
  identity_json(ident, sizeof(ident), login, threads);
  int n = snprintf(line, sizeof(line),
                   "{\"id\":2,\"method\":\"submit\",\"params\":{%s,\"jobId\":\"%s\",\"nonce\":\"%llu\",\"hash\":\"%s\","
                   "\"header\":\"%s\"}}\n",
                   ident, jobId, (unsigned long long)nonce, hash, hhex);
  if (n < 0 || n >= (int)sizeof(line)) return -1;
  return conn_write(c, line, n);
}

static void promote_pending_job(void);

static void apply_job(const char *line) {
  char method[32] = "";
  json_token(line, "method", method, sizeof(method));
  char header_hex[HEX_CAP];
  int has_header = json_token(line, "header", header_hex, sizeof(header_hex));
  int is_job = strcmp(method, "job") == 0 || has_header;
  if (!is_job) return;
  JobSnap job;
  memset(&job, 0, sizeof(job));
  if (!json_token(line, "jobId", job.jobId, sizeof(job.jobId))) {
    json_token(line, "id", job.jobId, sizeof(job.jobId));
  }
  if (!has_header || parse_header_hex(header_hex, job.header) != 0) return;
  int sb = 0, bb = 0, bits = 0;
  int has_sb = json_int(line, "shareBits", &sb);
  int has_bb = json_int(line, "blockBits", &bb);
  int has_bits = json_int(line, "bits", &bits);
  json_int(line, "height", &job.height);
  if (!shear_job_widths(has_sb, sb, has_bb, bb, has_bits, bits, &job.share_bits, &job.block_bits)) return;
  {
    char bind[16] = "";
    json_token(line, "shareBind", bind, sizeof(bind));
    atomic_store_explicit(&g_share_bind_dest, strcmp(bind, "dest") == 0, memory_order_release);
  }
  if (!job.jobId[0]) snprintf(job.jobId, sizeof(job.jobId), "job");
  if (job.height > g_height) {
    g_height = job.height;
    g_round0 = (uint64_t)atomic_load_explicit(&g_hashes, memory_order_relaxed);
  }
  pthread_mutex_lock(&g_job_mu);
  int revived = pool_note_locked(&job);
  if (revived) {
    /* The main and pending jobs may hash a header of the revived jobId (one
     * the pool keeps in its history: the stamps carry over with the count).
     * They move to the fresh record, and the hash workers re-read it through
     * g_stamp_seq; on the retired one their shares would all be dropped. */
    if (g_have_main && g_main_job.rid == revived) {
      g_main_job.rid = job.rid;
      atomic_fetch_add_explicit(&g_stamp_seq, 1, memory_order_release);
    }
    if (g_have_pending && g_pending_job.rid == revived) g_pending_job.rid = job.rid;
  }
  if (g_have_main && g_main_job.have
      && memcmp(g_main_job.header, job.header, SHEAR_HEADER_LEN) == 0) {
    /* The same header under a new jobId (a reissue whose stamp and body did
     * not move): the workers re-read the jobId and record now. */
    int newid = job.jobId[0] && strcmp(g_main_job.jobId, job.jobId) != 0;
    g_main_job.rid = job.rid;
    g_main_job.stamp = job.stamp;
    g_main_job.share_bits = job.share_bits;
    g_main_job.block_bits = job.block_bits;
    if (job.height > 0) g_main_job.height = job.height;
    if (job.jobId[0]) snprintf(g_main_job.jobId, sizeof(g_main_job.jobId), "%s", job.jobId);
    atomic_store_explicit(&g_share_bits_live, job.share_bits, memory_order_release);
    atomic_store_explicit(&g_block_bits_live, job.block_bits, memory_order_release);
    if (newid) atomic_fetch_add_explicit(&g_stamp_seq, 1, memory_order_release);
    pthread_mutex_unlock(&g_job_mu);
    return;
  }
  /* Same RandomX K as the live job (timestamp/nonce restamp). */
  if (g_have_main && g_main_job.have
      && memcmp(g_main_job.header, job.header, 100) == 0
      && memcmp(g_main_job.header + 108, job.header + 108, 4) == 0) {
    if (strcmp(g_main_job.jobId, job.jobId) == 0) {
      /* The pool's restamp (JOB_RESTAMP_MS): same jobId, new timestamp.
       * Not a new job: the gen stays, and queued shares are judged by the
       * pool view (the header history bounds how far back). Workers move to
       * the new header through g_stamp_seq, dropping a primed pair. */
      job.gen = g_main_job.gen;
      job.have = 1;
      g_main_job = job;
      atomic_store_explicit(&g_share_bits_live, job.share_bits, memory_order_release);
      atomic_store_explicit(&g_block_bits_live, job.block_bits, memory_order_release);
      atomic_fetch_add_explicit(&g_stamp_seq, 1, memory_order_release);
      pthread_mutex_unlock(&g_job_mu);
      return;
    }
    /* A new jobId on the same key is a new issue (the pool view moved
     * prevJob). Dropped shares are g_dropped, never g_rejected
     * (aborted_stale). */
    g_job_gen++;
    job.gen = g_job_gen;
    job.have = 1;
    g_main_job = job;
    atomic_store_explicit(&g_share_bits_live, job.share_bits, memory_order_release);
    atomic_store_explicit(&g_block_bits_live, job.block_bits, memory_order_release);
    atomic_store_explicit(&g_job_seq, g_job_gen, memory_order_release);
    atomic_fetch_add_explicit(&g_stamp_seq, 1, memory_order_release);
    pthread_mutex_unlock(&g_job_mu);
    return;
  }
  if (g_have_pending
      && memcmp(g_pending_job.header, job.header, 100) == 0
      && memcmp(g_pending_job.header + 108, job.header + 108, 4) == 0) {
    memcpy(g_pending_job.header, job.header, SHEAR_HEADER_LEN);
    g_pending_job.rid = job.rid;
    g_pending_job.stamp = job.stamp;
    g_pending_job.share_bits = job.share_bits;
    g_pending_job.block_bits = job.block_bits;
    if (job.height > 0) g_pending_job.height = job.height;
    if (job.jobId[0]) snprintf(g_pending_job.jobId, sizeof(g_pending_job.jobId), "%s", job.jobId);
    pthread_mutex_unlock(&g_job_mu);
    return;
  }
  /* New RandomX K: keep hashing the live job while the next epoch inits. */
  g_pending_job = job;
  g_have_pending = 1;
  pthread_mutex_unlock(&g_job_mu);
  if (shear_prepare(job.header) == 0) promote_pending_job();
}

static void install_live_job_locked(JobSnap job) {
  g_job_gen++;
  /* A job from a pool line is in the pool view since its line arrived (the
   * pool issued it then, not when its dataset prep finished). */
  if (job.rid == 0) pool_note_locked(&job);
  job.gen = g_job_gen;
  job.have = 1;
  g_main_job = job;
  g_have_main = 1;
  atomic_store_explicit(&g_share_bits_live, job.share_bits, memory_order_release);
  atomic_store_explicit(&g_block_bits_live, job.block_bits, memory_order_release);
  atomic_store_explicit(&g_job_seq, g_job_gen, memory_order_release);
}

static void promote_pending_job(void) {
  pthread_mutex_lock(&g_job_mu);
  if (!g_have_pending) {
    pthread_mutex_unlock(&g_job_mu);
    return;
  }
  JobSnap job = g_pending_job;
  pthread_mutex_unlock(&g_job_mu);
  if (!shear_epoch_ready(job.header)) return;
  if (shear_commit_epoch() != 0 && !shear_epoch_ready(job.header)) return;
  pthread_mutex_lock(&g_job_mu);
  if (!g_have_pending) {
    pthread_mutex_unlock(&g_job_mu);
    return;
  }
  job = g_pending_job;
  g_have_pending = 0;
  install_live_job_locked(job);
  pthread_mutex_unlock(&g_job_mu);
  if (g_color) {
    printf(C_CYN "job %s" C_RST " height=" C_CYN "%d" C_RST " shareBits=%d blockBits=%d algo=%s workers=%d backend=%s cpuCores=%d cpuThreads=%d\n",
           job.jobId, job.height, job.share_bits, job.block_bits, SHEAR_ALGO, g_threads,
           shear_hash_backend(), g_cpu_cores, g_cpu_threads);
  } else {
    printf("job %s height=%d shareBits=%d blockBits=%d algo=%s workers=%d backend=%s cpuCores=%d cpuThreads=%d\n",
           job.jobId, job.height, job.share_bits, job.block_bits, SHEAR_ALGO, g_threads,
           shear_hash_backend(), g_cpu_cores, g_cpu_threads);
  }
  fflush(stdout);
}

/* N5: the pool answers a login with the miner's own view key and page
 * ("viewKey": 64 lower-case hex, "viewPage": "/miner/m" + 8 hex). Print the
 * page link with the key in the URL fragment (#k=...): a browser never sends
 * a fragment, so the key stays out of every server log. The stats behind it
 * are this miner's alone; anyone holding the link sees them. */
static int view_lower_hex(const char *s, size_t n) {
  if (strlen(s) != n) return 0;
  for (const char *p = s; *p; p++) {
    if (!((*p >= '0' && *p <= '9') || (*p >= 'a' && *p <= 'f'))) return 0;
  }
  return 1;
}

static void print_view_link(const char *line) {
  char key[96] = "";
  char page[64] = "";
  if (!view_wire_private()) return;
  json_token(line, "viewKey", key, sizeof(key));
  json_token(line, "viewPage", page, sizeof(page));
  if (!view_lower_hex(key, 64)) return;
  if (strlen(page) != 16 || strncmp(page, "/miner/m", 8) != 0 || !view_lower_hex(page + 8, 8)) return;
  printf("your miner stats (private link, do not share): %s://%s%s#k=%s\n",
         g_tls ? "https" : "http", g_host, page, key);
  fflush(stdout);
}

/* ---- N5: the signed login ---- */

static void view_wipe(char *buf, size_t n) {
  volatile char *p = buf;
  while (n--) *p++ = 0;
}

#if defined(_WIN32)
/* P6 (c1120 round 3): the Windows form of the 0600 rule. The key file must
 * be owned by this user, and no allow entry that applies to the file may let
 * anyone but this user, SYSTEM or the Administrators read it or change its
 * access. Q6 (c1120 round 4): nor write, append, delete it or change its
 * attributes, as 0600 refuses group and other write. A NULL access list
 * lets everyone in. An allow entry of another form (callback, object) is
 * not read here, so it is refused. The reasons name the rule, never the
 * path. */
static int view_key_file_acl_ok(const char *path) {
  PSECURITY_DESCRIPTOR sd = NULL;
  PSID owner = NULL;
  PACL dacl = NULL;
  if (GetNamedSecurityInfoA(path, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                            &owner, NULL, &dacl, NULL, &sd) != ERROR_SUCCESS) {
    fprintf(stderr, "--view-key-file cannot be opened: its access list cannot be read\n");
    return -1;
  }
  HANDLE tok = NULL;
  /* TOKEN_USER holds a pointer: the buffer is aligned for it. */
  union {
    TOKEN_USER tu;
    BYTE raw[256];
  } ubuf;
  DWORD ulen = 0;
  PSID user = NULL;
  if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &tok)
      && GetTokenInformation(tok, TokenUser, &ubuf, sizeof(ubuf), &ulen)) {
    user = ubuf.tu.User.Sid;
  }
  const DWORD refused_bits = FILE_READ_DATA | GENERIC_READ | GENERIC_ALL | WRITE_DAC | WRITE_OWNER
                             | FILE_WRITE_DATA | FILE_APPEND_DATA | GENERIC_WRITE | DELETE
                             | FILE_WRITE_ATTRIBUTES | FILE_WRITE_EA;
  int ok = -1;
  if (!user || !owner || !EqualSid(owner, user)) {
    fprintf(stderr, "--view-key-file is not owned by this user: the stats key file must be yours, readable by you only\n");
  } else if (dacl == NULL) {
    fprintf(stderr, "--view-key-file has no access list, so other users can read it: let only your user read it\n");
  } else {
    ok = 0;
    for (DWORD i = 0; i < dacl->AceCount && ok == 0; i++) {
      ACE_HEADER *hdr = NULL;
      if (!GetAce(dacl, i, (LPVOID *)&hdr) || !hdr) {
        ok = -1;
        break;
      }
      if (hdr->AceFlags & INHERIT_ONLY_ACE) continue;
      if (hdr->AceType == ACCESS_DENIED_ACE_TYPE) continue;
      if (hdr->AceType != ACCESS_ALLOWED_ACE_TYPE) {
        ok = -1;
        break;
      }
      ACCESS_ALLOWED_ACE *ace = (ACCESS_ALLOWED_ACE *)hdr;
      if (!(ace->Mask & refused_bits)) continue;
      PSID sid = (PSID)&ace->SidStart;
      if (EqualSid(sid, user) || IsWellKnownSid(sid, WinLocalSystemSid)
          || IsWellKnownSid(sid, WinBuiltinAdministratorsSid)) {
        continue;
      }
      ok = -1;
    }
    if (ok != 0) {
      fprintf(stderr, "--view-key-file is open: other users can read or change it; let only your user read it "
                      "(icacls FILE /inheritance:r /grant:r %%USERNAME%%:F)\n");
    }
  }
  if (tok) CloseHandle(tok);
  LocalFree(sd);
  return ok;
}
#endif

/* The key file: a regular file owned by this user, mode 0600 or stricter
 * (on Windows: owned by this user and readable by no other user, P6).
 * The reasons name the rule, never the path or the contents. */
static int view_key_read_file(const char *path, char *buf, size_t cap, size_t *len) {
  *len = 0;
#if defined(_WIN32)
  if (view_key_file_acl_ok(path) != 0) return -1;
  FILE *f = fopen(path, "rb");
  if (!f) {
    fprintf(stderr, "--view-key-file cannot be opened: %s\n", strerror(errno));
    return -1;
  }
  *len = fread(buf, 1, cap - 1, f);
  fclose(f);
#else
  int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) {
    fprintf(stderr, "--view-key-file cannot be opened: %s\n", strerror(errno));
    return -1;
  }
  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
    fprintf(stderr, "--view-key-file is not a regular file\n");
    close(fd);
    return -1;
  }
  if (st.st_uid != geteuid()) {
    fprintf(stderr, "--view-key-file is not owned by this user: the stats key file must be yours, at mode 0600\n");
    close(fd);
    return -1;
  }
  if ((st.st_mode & 07177) != 0) {
    fprintf(stderr, "--view-key-file must be mode 0600 or stricter (it is %04o): chmod 600 it\n",
            (unsigned)(st.st_mode & 07777));
    close(fd);
    return -1;
  }
  while (*len < cap - 1) {
    ssize_t r = read(fd, buf + *len, cap - 1 - *len);
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) break;
    *len += (size_t)r;
  }
  close(fd);
#endif
  buf[*len] = 0;
  return 0;
}

/* N5: the stats key from --view-key-file or SHEAR_VIEW_KEY (one, not both).
 * 0 when there is none or it parsed; -1 (reason printed, key not) otherwise. */
static int view_key_load(const char *path) {
  const char *env = getenv("SHEAR_VIEW_KEY");
  int have_env = env && env[0];
  if (!path && !have_env) return 0;
  if (path && have_env) {
    fprintf(stderr, "the stats key comes from --view-key-file or SHEAR_VIEW_KEY, not both\n");
    return -1;
  }
  char buf[400];
  size_t n = 0;
  if (path) {
    if (view_key_read_file(path, buf, sizeof(buf), &n) != 0) {
      view_wipe(buf, sizeof(buf));
      return -1;
    }
  } else {
    n = strlen(env);
    if (n > sizeof(buf) - 1) n = sizeof(buf) - 1;
    memcpy(buf, env, n);
    buf[n] = 0;
  }
  while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ' || buf[n - 1] == '\t')) buf[--n] = 0;
  int ok = n == 320;
  for (size_t k = 0; ok && k < n; k++) {
    char ch = buf[k];
    ok = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f');
  }
  if (!ok) {
    view_wipe(buf, sizeof(buf));
    fprintf(stderr, "%s does not hold the wallet's stats key as 320 lower-case hex characters\n",
            path ? "--view-key-file" : "SHEAR_VIEW_KEY");
    return -1;
  }
  for (int k = 0; k < 128; k++) {
    g_view_deleg[k] = (unsigned char)((hex_nibble(buf[k * 2]) << 4) | hex_nibble(buf[k * 2 + 1]));
  }
  for (int k = 0; k < 32; k++) {
    g_view_seed[k] = (unsigned char)((hex_nibble(buf[256 + k * 2]) << 4) | hex_nibble(buf[256 + k * 2 + 1]));
  }
  memcpy(g_view_deleg_hex, buf, 256);
  g_view_deleg_hex[256] = 0;
  view_wipe(buf, sizeof(buf));
  g_have_view = 1;
  return 0;
}

static void view_put_lp(unsigned char *buf, size_t *n, const char *s) {
  size_t len = strlen(s);
  buf[(*n)++] = (unsigned char)(len & 0xff);
  buf[(*n)++] = (unsigned char)((len >> 8) & 0xff);
  buf[(*n)++] = (unsigned char)((len >> 16) & 0xff);
  buf[(*n)++] = (unsigned char)((len >> 24) & 0xff);
  memcpy(buf + *n, s, len);
  *n += len;
}

static int view_ed_sign(const unsigned char seed[32], const unsigned char *msg, size_t n, unsigned char sig[64]) {
  EVP_PKEY *pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seed, 32);
  if (!pk) return -1;
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  size_t sl = 64;
  int ok = ctx && EVP_DigestSignInit(ctx, NULL, NULL, NULL, pk) == 1
           && EVP_DigestSign(ctx, sig, &sl, msg, n) == 1 && sl == 64;
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(pk);
  return ok ? 0 : -1;
}

static int view_ed_verify(const unsigned char pub[32], const unsigned char *msg, size_t n, const unsigned char sig[64]) {
  EVP_PKEY *pk = EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, NULL, pub, 32);
  if (!pk) return 0;
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  int ok = ctx && EVP_DigestVerifyInit(ctx, NULL, NULL, NULL, pk) == 1
           && EVP_DigestVerify(ctx, sig, 64, msg, n) == 1;
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(pk);
  return ok;
}

static int view_ed_pub(const unsigned char seed[32], unsigned char pub[32]) {
  EVP_PKEY *pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seed, 32);
  if (!pk) return -1;
  size_t len = 32;
  int ok = EVP_PKEY_get_raw_public_key(pk, pub, &len) == 1 && len == 32;
  EVP_PKEY_free(pk);
  return ok ? 0 : -1;
}

/* At start: the delegation's owner key hashes to this dest's dest20, it is
 * signed for this book, and the seed is the delegated view key. */
static int view_key_check(void) {
  unsigned char buf[16 + 32];
  unsigned char d[32];
  memcpy(buf, "shear-silent-v1", 15);
  memcpy(buf + 15, g_view_deleg, 32);
  shear_sha256(buf, 15 + 32, d);
  if (memcmp(d, g_dest20, 20) != 0) return -1;
  unsigned char pub[32];
  if (view_ed_pub(g_view_seed, pub) != 0 || memcmp(pub, g_view_deleg + 32, 32) != 0) return -1;
  unsigned char msg[128];
  size_t n = 0;
  memcpy(msg, VIEW_DELEG_DOMAIN, strlen(VIEW_DELEG_DOMAIN));
  n += strlen(VIEW_DELEG_DOMAIN);
  view_put_lp(msg, &n, SHEAR_MAGIC);
  memcpy(msg + n, g_dest20, 20);
  n += 20;
  memcpy(msg + n, g_view_deleg + 32, 32);
  n += 32;
  return view_ed_verify(g_view_deleg, msg, n, g_view_deleg + 64) ? 0 : -1;
}

/* The pool's login reply offers a challenge, its fee dest and the tag; the
 * view key signs "shear-mine-view-login-v1" || lp(book) || lp(fee dest) ||
 * lp(tag) || challenge and the answer goes as "view" (id 4). */
static void send_view_answer(Conn *c, const char *line) {
  if (!g_have_view || !view_wire_private()) return;
  char err[16] = "";
  if (json_token(line, "error", err, sizeof(err)) && err[0]) return;
  char ch_hex[80] = "";
  char tag[32] = "";
  char fee[200] = "";
  if (!json_token(line, "viewChallenge", ch_hex, sizeof(ch_hex))) return;
  json_token(line, "viewTag", tag, sizeof(tag));
  json_token(line, "poolFeeDest", fee, sizeof(fee));
  if (!view_lower_hex(ch_hex, 64)) return;
  if (strlen(tag) != 9 || tag[0] != 'm' || !view_lower_hex(tag + 1, 8)) return;
  for (const char *p = fee; *p; p++) {
    if (!isalnum((unsigned char)*p)) return;
  }
  /* The view key signs only the fee dest this miner opted in to, or none.
   * The reason names no dest and no key; mining goes on either way. */
  if (strcmp(fee, g_pool_fee_dest) != 0) {
    fputs(g_pool_fee_dest[0]
              ? "not signing the stats login: the pool's fee dest is not the --pool-fee-dest you set; mining goes on without a stats link\n"
              : "not signing the stats login: the pool states a fee dest and no --pool-fee-dest is set; mining goes on without a stats link\n",
          stderr);
    return;
  }
  unsigned char ch[32];
  for (int k = 0; k < 32; k++) {
    ch[k] = (unsigned char)((hex_nibble(ch_hex[k * 2]) << 4) | hex_nibble(ch_hex[k * 2 + 1]));
  }
  unsigned char msg[512];
  size_t n = 0;
  memcpy(msg, VIEW_LOGIN_DOMAIN, strlen(VIEW_LOGIN_DOMAIN));
  n += strlen(VIEW_LOGIN_DOMAIN);
  view_put_lp(msg, &n, SHEAR_MAGIC);
  view_put_lp(msg, &n, fee);
  view_put_lp(msg, &n, tag);
  memcpy(msg + n, ch, 32);
  n += 32;
  unsigned char sig[64];
  if (view_ed_sign(g_view_seed, msg, n, sig) != 0) {
    fprintf(stderr, "stats key: signing the login challenge failed\n");
    return;
  }
  static const char *hx = "0123456789abcdef";
  char sig_hex[129];
  for (int k = 0; k < 64; k++) {
    sig_hex[k * 2] = hx[sig[k] >> 4];
    sig_hex[k * 2 + 1] = hx[sig[k] & 0xf];
  }
  sig_hex[128] = 0;
  char out[256];
  int len = snprintf(out, sizeof(out), "{\"id\":%d,\"method\":\"view\",\"params\":{\"sig\":\"%s\"}}\n",
                     VIEW_REQ_ID, sig_hex);
  if (len > 0 && len < (int)sizeof(out) && conn_write(c, out, len) == 0) g_view_sent = 1;
}

/* The pool's answer to "view": the link only after a signed answer. */
static void on_view_answer(const char *line) {
  if (!g_view_sent) return;
  g_view_sent = 0;
  char err[80] = "";
  json_token(line, "error", err, sizeof(err));
  if (err[0]) {
    for (char *p = err; *p; p++) {
      if (!isalnum((unsigned char)*p) && *p != '_') *p = '?';
    }
    fprintf(stderr, "pool gave no stats link: %s\n", err);
    return;
  }
  print_view_link(line);
}

static void apply_ack(const char *line) {
  int msgid = 0;
  json_int(line, "id", &msgid);
  char status[80] = "";
  json_token(line, "status", status, sizeof(status));
  char err[160] = "";
  json_token(line, "error", err, sizeof(err));
  char note[200] = "";
  json_token(line, "message", note, sizeof(note));
  char low[160];
  snprintf(low, sizeof(low), "%s", err[0] ? err : status);
  for (char *p = low; *p; p++) *p = (char)tolower((unsigned char)*p);
  int inflight = atomic_load(&g_inflight);
  /* Login replies (id 1) with status=OK. Only a submit ACK (id 2, the
   * in-flight share) counts: a login reply is never one, also when a submit
   * is in flight (one can go out before the login reply comes). */
  if (msgid == 1) {
    if (err[0] || note[0]) {
      fprintf(stderr, "pool refused login: %s\n", note[0] ? note : err);
      return;
    }
    /* N5: a login reply carries no stats link; it follows a signed answer. */
    return;
  }
  /* A submit reply that is not busy ends a run of busy replies (PSA-25). */
  if (!strstr(low, "busy")) g_busy_backoff_ms = 0;
  if (strstr(low, "ok") && !err[0]) {
    if (inflight > 0) {
      g_accepted++;
      g_have_sent = 0;
      atomic_fetch_sub(&g_inflight, 1);
      char blk[16] = "";
      json_token(line, "block", blk, sizeof(blk));
      json_token(line, "hash", g_last_ack_hash, sizeof(g_last_ack_hash));
      if (strcmp(blk, "true") == 0 || strcmp(blk, "1") == 0) {
        g_blocks++;
        uint64_t h = (uint64_t)atomic_load_explicit(&g_hashes, memory_order_relaxed);
        uint64_t round = h >= g_round0 ? h - g_round0 : h;
        g_round0 = h;
        double elapsed = (double)(time(NULL) - (g_t0 ? g_t0 : time(NULL)));
        if (elapsed < 1) elapsed = 1;
        char rate[32];
        fmt_hashrate(g_smooth_hs > 0 ? g_smooth_hs : (double)h / elapsed, rate, sizeof(rate));
        int height = g_height, sb = 0, bb = 0;
        char jobId[80];
        snprintf(jobId, sizeof(jobId), "%s", g_last_job[0] ? g_last_job : "-");
        pthread_mutex_lock(&g_job_mu);
        if (g_have_main && g_main_job.have) {
          if (g_main_job.height > 0) height = g_main_job.height;
          sb = g_main_job.share_bits;
          bb = g_main_job.block_bits;
          if (!g_last_job[0]) snprintf(jobId, sizeof(jobId), "%s", g_main_job.jobId);
        }
        pthread_mutex_unlock(&g_job_mu);
        char linebuf[768];
        snprintf(linebuf, sizeof(linebuf),
                 "BLOCKFOUND!!!  *** SHEAR BLOCK SEALED ***  height=%d job=%s nonce=%llu hash=%s "
                 "shareBits=%d blockBits=%d hashes=%llu round=%llu hashrate=%s accepted=%d rejected=%d "
                 "submitted=%llu blocks=%d dropped=%llu blockLost=%llu threads=%d cpuCores=%d cpuThreads=%d "
                 "backend=%s user=%s pool=%s:%d elapsed=%.0fs\n",
                 height, jobId, (unsigned long long)g_last_nonce,
                 g_last_ack_hash[0] ? g_last_ack_hash : (g_last_hash[0] ? g_last_hash : "-"),
                 sb, bb, (unsigned long long)h, (unsigned long long)round,
                 rate, g_accepted, g_rejected, (unsigned long long)g_submitted, g_blocks,
                 (unsigned long long)atomic_load_explicit(&g_dropped, memory_order_relaxed),
                 (unsigned long long)atomic_load_explicit(&g_block_lost, memory_order_relaxed), g_threads, g_cpu_cores,
                 g_cpu_threads,
                 shear_hash_backend(), g_login, g_host, g_port, elapsed);
        if (g_color) {
          fputs("\033[1;91m\033[1;93m\033[1;92m", stdout);
          fputs(linebuf, stdout);
          fputs(C_RST, stdout);
          fflush(stdout);
        } else {
          fputs(linebuf, stdout);
          fflush(stdout);
        }
      } else if (g_color) {
        fprintf(stderr, C_GRN "accept" C_RST "\n");
      }
    }
    return;
  }
  if (strstr(low, "busy")) {
    if (inflight > 0) atomic_fetch_sub(&g_inflight, 1);
    /* The entry is queued again, not in flight: one entry, one copy (a
     * reconnect puts back only what is in flight). */
    if (g_have_sent) enqueue_front(&g_sent);
    g_have_sent = 0;
    /* PSA-25: and the queue waits before it sends again. Sent again at once,
     * the refused entry came back busy about a thousand times a second, and
     * the credited shares behind it waited (q8r8: 24383 submits for 509
     * accepted, no stale reply). */
    g_busy_backoff_ms = g_busy_backoff_ms ? g_busy_backoff_ms * 2 : BUSY_BACKOFF_MIN_MS;
    if (g_busy_backoff_ms > BUSY_BACKOFF_MAX_MS) g_busy_backoff_ms = BUSY_BACKOFF_MAX_MS;
    g_busy_until_ms = mono_ms() + g_busy_backoff_ms;
    return;
  }
  if (strstr(low, "stale")) {
    if (inflight > 0) {
      g_stale++;
      atomic_fetch_sub(&g_inflight, 1);
    }
    if (g_have_sent) {
      /* The pool refused what the pool view credited (see the pool view).
       * Retire the refused share's record and every record that is not the
       * live job (the pool may have forgotten them all); the live job stays,
       * and a later line for a retired jobId revives it. */
      pthread_mutex_lock(&g_job_mu);
      /* A refused block hit on the live parent is a lost block. */
      note_dropped_block_locked(&g_sent, err[0] ? err : "stale");
      PoolJob *x = pool_rec_locked(g_sent.rid);
      if (x) {
        for (int i = 0; i < POOL_JOB_RING; i++) {
          PoolJob *f = &g_pool_jobs[i];
          if (f->rid <= 0) continue;
          char fb[80];
          jobid_base(f->jobId, fb);
          if (f->rid == x->rid || strcmp(fb, g_pool_live) != 0) f->retired = 1;
        }
      }
      pthread_mutex_unlock(&g_job_mu);
    }
    g_have_sent = 0;
    if (g_color) fprintf(stderr, C_YEL "stale %s" C_RST "\n", err[0] ? err : (low[0] ? low : "stale"));
    else fprintf(stderr, "stale %s\n", err[0] ? err : (low[0] ? low : "stale"));
    return;
  }
  if (err[0] || strstr(low, "error") || strstr(low, "refus")) {
    if (inflight > 0) {
      g_rejected++;
      atomic_fetch_sub(&g_inflight, 1);
    }
    /* A refused block hit on the live parent (bad_hash, ...) is a lost
     * block. A duplicate_share reply is not: it refuses a resent copy, and
     * the first copy may have sealed the block. */
    if (g_have_sent && !strstr(low, "duplicate")) {
      pthread_mutex_lock(&g_job_mu);
      note_dropped_block_locked(&g_sent, err[0] ? err : (low[0] ? low : "reject"));
      pthread_mutex_unlock(&g_job_mu);
    }
    g_have_sent = 0;
    if (g_color) fprintf(stderr, C_RED "reject %s" C_RST "\n", err[0] ? err : (low[0] ? low : "unknown"));
    else fprintf(stderr, "reject %s\n", err[0] ? err : (low[0] ? low : "unknown"));
    if (strstr(low, "old_miner") || strstr(low, "client")) {
      fprintf(stderr, "pool refused this client — use ShearHash\n");
    }
  }
}

/* ---- R37: the job gate ----
 * A job line names its coinbase leaf (cb). The miner asks the server for the
 * witness of that job once ({"method":"coinbase","params":{"cb","jobId"}},
 * with an id of its own at or above CB_REQ_BASE) and hashes the job only when
 * cb_check_job passes on the header it would hash. A restamp (same jobId,
 * same merkle root) is already checked. A refused job is not hashed: the
 * miner prints the reason, tells the server ("refuse"), and its workers stop
 * until a checked job is live. */
#define CB_REQ_BASE 1000
#define CB_BRANCH_MAX 64
static char *g_held_line = NULL;   /* the newest job line waiting for its witness */
static char g_held_job[80];
static unsigned char g_held_merkle[32];
static int g_held_req = 0;         /* the request id asked for it */
static int g_req_seq = 0;
static char g_ok_job[80];          /* the last job that passed */
static unsigned char g_ok_merkle[32];
static int g_have_ok = 0;
static unsigned long long g_refused = 0;
static char g_idle_reason[32] = "";

static void held_clear(void) {
  free(g_held_line);
  g_held_line = NULL;
  g_held_job[0] = 0;
  g_held_req = 0;
}

static void refuse_job(Conn *c, const char *jobId, const char *reason) {
  g_refused++;
  snprintf(g_idle_reason, sizeof(g_idle_reason), "%s", reason);
  fprintf(stderr, "refuse job=%s reason=%s refused=%llu\n", jobId[0] ? jobId : "-", reason, g_refused);
  char msg[320];
  int n = snprintf(msg, sizeof(msg), "{\"id\":5,\"method\":\"refuse\",\"params\":{\"jobId\":\"%s\",\"reason\":\"%s\"}}\n",
                   jobId, reason);
  if (n > 0 && n < (int)sizeof(msg)) (void)conn_write(c, msg, n);
  /* No checked job is live: the workers stop until one is. */
  pthread_mutex_lock(&g_job_mu);
  g_have_main = 0;
  g_have_pending = 0;
  pthread_mutex_unlock(&g_job_mu);
  atomic_fetch_add_explicit(&g_stamp_seq, 1, memory_order_release);
}

/* A JSON string at p (its opening quote) into a new buffer, unescaped. Only
 * ASCII comes out; anything else is refused (the coinbase text is printable
 * ASCII, and cb_check refuses what is not). */
static char *json_string_dup(const char *p, size_t *out_len) {
  if (!p || *p != '"') return NULL;
  p++;
  size_t cap = strlen(p) + 1;
  char *out = malloc(cap);
  if (!out) return NULL;
  size_t n = 0;
  while (*p && *p != '"') {
    char ch = *p++;
    if (ch == '\\') {
      char e = *p++;
      switch (e) {
        case '"': ch = '"'; break;
        case '\\': ch = '\\'; break;
        case '/': ch = '/'; break;
        case 'b': ch = '\b'; break;
        case 'f': ch = '\f'; break;
        case 'n': ch = '\n'; break;
        case 'r': ch = '\r'; break;
        case 't': ch = '\t'; break;
        case 'u': {
          int v = 0;
          for (int k = 0; k < 4; k++) {
            int d = hex_nibble(p[k]);
            if (d < 0) { free(out); return NULL; }
            v = (v << 4) | d;
          }
          p += 4;
          if (v > 0x7f) { free(out); return NULL; }
          ch = (char)v;
          break;
        }
        default: free(out); return NULL;
      }
    }
    out[n++] = ch;
  }
  if (*p != '"') { free(out); return NULL; }
  out[n] = 0;
  if (out_len) *out_len = n;
  return out;
}

/* The witness reply for the held job: check it, then hash or refuse. */
static void on_witness(Conn *c, const char *line, int id) {
  if (!g_held_line || id != g_held_req) return;   /* a reply for a job since replaced */
  char jobId[80];
  snprintf(jobId, sizeof(jobId), "%s", g_held_job);
  const char *res = json_colon(line, "result");
  if (!res) {
    /* The server's reason when it is one the miner names; else no proof. */
    char err[40] = "";
    json_token(line, "error", err, sizeof(err));
    refuse_job(c, jobId, strcmp(err, "witness_too_large") == 0 ? "witness_too_large" : "no_coinbase_proof");
    held_clear();
    return;
  }
  unsigned char header[SHEAR_HEADER_LEN];
  char hhex[HEX_CAP];
  if (!json_token(g_held_line, "header", hhex, sizeof(hhex)) || parse_header_hex(hhex, header) != 0) {
    held_clear();
    return;
  }
  char core[80] = "";
  const char *core_v = json_colon(res, "core");
  if (core_v) json_token(res, "core", core, sizeof(core));
  size_t body_len = 0;
  char *body = NULL;
  const char *bv = json_colon(res, "body");
  if (bv) {
    while (*bv && isspace((unsigned char)*bv)) bv++;
    body = json_string_dup(bv, &body_len);
  }
  char *branch[CB_BRANCH_MAX];
  size_t branch_n = 0;
  int has_branch = 0, branch_ok = 1;
  const char *br = json_colon(res, "branch");
  if (br) {
    while (*br && isspace((unsigned char)*br)) br++;
    if (*br == '[') {
      has_branch = 1;
      br++;
      for (;;) {
        while (*br && (isspace((unsigned char)*br) || *br == ',')) br++;
        if (*br == ']' || !*br) break;
        if (branch_n >= CB_BRANCH_MAX) { branch_ok = 0; break; }
        char *s = json_string_dup(br, NULL);
        if (!s) { branch_ok = 0; break; }
        branch[branch_n++] = s;
        br++;
        while (*br && *br != '"') { if (*br == '\\' && br[1]) br++; br++; }
        if (*br == '"') br++;
      }
    }
  }
  cb_verdict v;
  if (!core_v || !body || !has_branch || !branch_ok) {
    v = CB_NO_PROOF;
  } else {
    cb_job job;
    memset(&job, 0, sizeof(job));
    job.header = header;
    job.header_len = SHEAR_HEADER_LEN;
    job.core_hex = core;
    job.body = body;
    job.body_len = body_len;
    job.branch_hex = (const char *const *)branch;
    job.branch_n = branch_n;
    job.has_branch = 1;
    job.dest20 = g_dest20;
    job.note_commit = g_note_commit;
    job.cert = g_cert;
    job.cert_len = CB_CERT_LEN;
    job.solo = g_solo;
    v = cb_check_job(&job);
  }
  free(body);
  for (size_t i = 0; i < branch_n; i++) free(branch[i]);
  if (v != CB_OK) {
    refuse_job(c, jobId, cb_verdict_name(v));
    held_clear();
    return;
  }
  snprintf(g_ok_job, sizeof(g_ok_job), "%s", jobId);
  memcpy(g_ok_merkle, g_held_merkle, 32);
  g_have_ok = 1;
  g_idle_reason[0] = 0;
  printf("coinbase ok job=%s\n", jobId);
  fflush(stdout);
  char *line_ok = g_held_line;
  g_held_line = NULL;
  held_clear();
  apply_job(line_ok);
  free(line_ok);
}

/* A job line: hash it when it is the job already checked, else ask for its witness. */
static void gate_job(Conn *c, const char *line) {
  char hhex[HEX_CAP];
  unsigned char header[SHEAR_HEADER_LEN];
  if (!json_token(line, "header", hhex, sizeof(hhex)) || parse_header_hex(hhex, header) != 0) {
    apply_job(line);   /* not a job: apply_job leaves it */
    return;
  }
  char jobId[80] = "";
  if (!json_token(line, "jobId", jobId, sizeof(jobId))) json_token(line, "id", jobId, sizeof(jobId));
  const unsigned char *merkle = header + 36;
  if (g_have_ok && strcmp(g_ok_job, jobId) == 0 && memcmp(g_ok_merkle, merkle, 32) == 0) {
    apply_job(line);   /* the checked job, restamped or sent again */
    return;
  }
  char cb[80] = "";
  json_token(line, "cb", cb, sizeof(cb));
  int cb_ok = strlen(cb) == 64;
  for (size_t i = 0; cb_ok && i < 64; i++) cb_ok = hex_nibble(cb[i]) >= 0;
  if (!cb_ok || !jobId[0] || strchr(jobId, '"') || strchr(jobId, '\\')) {
    held_clear();
    refuse_job(c, jobId, "no_coinbase_proof");
    return;
  }
  if (g_held_line && strcmp(g_held_job, jobId) == 0 && memcmp(g_held_merkle, merkle, 32) == 0) {
    char *keep = strdup(line);   /* the same job again: keep the newest line, the request stands */
    if (keep) { free(g_held_line); g_held_line = keep; }
    return;
  }
  held_clear();
  g_held_line = strdup(line);
  if (!g_held_line) return;
  snprintf(g_held_job, sizeof(g_held_job), "%s", jobId);
  memcpy(g_held_merkle, merkle, 32);
  g_req_seq = (g_req_seq + 1) % 1000000;
  g_held_req = CB_REQ_BASE + g_req_seq;
  char req[320];
  int n = snprintf(req, sizeof(req), "{\"id\":%d,\"method\":\"coinbase\",\"params\":{\"cb\":\"%s\",\"jobId\":\"%s\"}}\n",
                   g_held_req, cb, jobId);
  if (n <= 0 || n >= (int)sizeof(req) || conn_write(c, req, n) < 0) {
    held_clear();
    refuse_job(c, jobId, "no_coinbase_proof");
  }
}

static void on_line_overflow(Conn *c) {
  if (!g_held_line) return;
  char jobId[80];
  snprintf(jobId, sizeof(jobId), "%s", g_held_job);
  refuse_job(c, jobId, "witness_too_large");
  held_clear();
}

static void handle_line(Conn *c, const char *line) {
  if (!line || !line[0]) return;
  int id = 0;
  if (json_int(line, "id", &id) && id >= CB_REQ_BASE) {
    on_witness(c, line, id);
    return;
  }
  char method[32] = "";
  json_token(line, "method", method, sizeof(method));
  if (id == VIEW_REQ_ID && strcmp(method, "job") != 0) {
    on_view_answer(line);
    return;
  }
  gate_job(c, line);
  if (strcmp(method, "job") != 0) {
    if (id == 1) send_view_answer(c, line);
    apply_ack(line);
  }
}

static void drain_lines(Conn *c) {
  char *start = c->buf;
  int remain = c->buflen;
  if (c->skip) {
    char *end = memchr(start, '\n', (size_t)remain);
    if (!end) {
      c->buflen = 0;
      c->buf[0] = 0;
      return;
    }
    c->skip = 0;
    remain -= (int)(end + 1 - start);
    start = end + 1;
  }
  for (;;) {
    char *nl = memchr(start, '\n', (size_t)remain);
    if (!nl) break;
    *nl = 0;
    if (start[0]) handle_line(c, start);
    remain -= (int)(nl + 1 - start);
    start = nl + 1;
  }
  if (start != c->buf && remain > 0) memmove(c->buf, start, (size_t)remain);
  c->buflen = remain;
  c->buf[c->buflen] = 0;
}

static int copy_main_job(JobSnap *out) {
  pthread_mutex_lock(&g_job_mu);
  int ok = g_have_main;
  if (ok) *out = g_main_job;
  pthread_mutex_unlock(&g_job_mu);
  return ok;
}

/* The block rule of the pool and the node, exactly: a block is a digest
 * below the full target that the hashed header itself names (pool.js
 * judgeShare: blockOk = meetsTarget(hash, headerWorkBits(header)); chain.js
 * seals on meetsTarget(hash, decoded.bits)). The header's bits (bytes
 * 108..112) are packed Q16.16; headerWorkBits takes only a real block width,
 * packed 4.0 to 256.0 (realBlockBits: LIVE_MIN_BITS, MAX_BITS). The target is
 * crypto/shear_hash.js targetFromBitsFp: exp = 256 - bits/65536, i =
 * floor(exp), num = round(2^(exp-i) * 2^48), target = floor(2^i * num /
 * 2^48). shear_meets_target's floor(LZ) is a wider pre-filter (it keeps
 * every block); it is not the block rule: on regtest a share of width 8 meets
 * floor(LZ) of every block width, so it flagged every share a block. */
#define BLOCK_BITS_FP 65536u
#define BLOCK_BITS_MIN (4u * BLOCK_BITS_FP)
#define BLOCK_BITS_MAX (256u * BLOCK_BITS_FP)
static int block_hit_exact(const unsigned char hash[32], const unsigned char *hdr) {
  if (!hdr) return 0;
  uint32_t bits = (uint32_t)hdr[108] | ((uint32_t)hdr[109] << 8) | ((uint32_t)hdr[110] << 16)
                  | ((uint32_t)hdr[111] << 24);
  if (bits < BLOCK_BITS_MIN || bits > BLOCK_BITS_MAX) return 0;
  double exp_ = 256.0 - (double)bits / (double)BLOCK_BITS_FP;
  unsigned char t[32];
  memset(t, 0, sizeof(t));
  if (exp_ <= 0) {
    t[31] = 1;
  } else {
    int i = (int)floor(exp_);
    double f = exp_ - (double)i;
    uint64_t num = (uint64_t)llround(pow(2.0, f) * 281474976710656.0);
    /* Bit k of num is bit k + i - 48 of the target; lower bits fall off
     * (the floor of the division). */
    for (int k = 0; k < 64; k++) {
      if (!((num >> k) & 1u)) continue;
      int b = k + i - 48;
      if (b >= 0 && b < 256) t[31 - b / 8] |= (unsigned char)(1u << (b % 8));
    }
  }
  return memcmp(hash, t, 32) < 0;
}

/* Under g_job_mu. A dropped block hit is a lost block only while the parent
 * of the header it hashed is still the live parent (the chain has not moved
 * past it); a hit of a height the chain has left is a routine drop. Every
 * lost block is counted (g_block_lost, also on the status lines). The line
 * is printed once per pool job record, so the log cannot flood: it has at
 * most one line per jobId the pool issued. A record the miner no longer
 * holds is counted, not printed. */
static void note_dropped_block_locked(const Share *s, const char *cause) {
  if (!s->block || memcmp(s->prev, g_pool_live_prev, 32) != 0) return;
  unsigned long long lost = (unsigned long long)atomic_fetch_add_explicit(&g_block_lost, 1, memory_order_relaxed) + 1;
  PoolJob *r = pool_rec_locked(s->rid);
  if (!r || r->lost_logged) return;
  r->lost_logged = 1;
  fprintf(stderr, "drop block_hit job=%s nonce=%llu cause=%s lost=%llu\n", s->jobId, (unsigned long long)s->nonce,
          cause, lost);
}

/* The queue holds its block hits first: from the head, every block hit,
 * then every share. Block hits go in at the head, shares at the tail, and a
 * share put back (enqueue_front) goes behind the block hits. So the newest
 * entry (tail-1) is the newest share, or the oldest block hit when the
 * queue holds no share.
 *
 * Under g_q_mu, on a full queue, for an incoming block hit: drop the newest
 * entry (counted) and copy it to *ev. Returns 1 when the dropped entry was a
 * block hit: the caller reports it (note_evicted_block) once g_q_mu is
 * released, so g_q_mu and g_job_mu are never held together here. */
static int make_room_locked(Share *ev) {
  atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
  g_qtail = (g_qtail + QCAP - 1) % QCAP;
  *ev = g_q[g_qtail];
  return ev->block;
}

static void note_evicted_block(const Share *ev) {
  pthread_mutex_lock(&g_job_mu);
  note_dropped_block_locked(ev, "queue_full");
  pthread_mutex_unlock(&g_job_mu);
}

/* A block hit goes to the head of the queue, ahead of every queued share.
 * With one submit in flight a FIFO block hit waits behind the share backlog;
 * once its header is more than POOL_HEADER_HISTORY restamps back the pool
 * view drops it, and the block is lost. A full queue drops a share (counted);
 * for a block hit it makes room by dropping the newest entry. hdr is the
 * header that was hashed. */
static int enqueue_share_at(const char *jobId, uint64_t nonce, const unsigned char hash[32],
                            const unsigned char *hdr, int gen, int rid, int stamp) {
  int block = block_hit_exact(hash, hdr);
  if (block) {
    /* PSA-21: a block hit on a parent the pool has left can never seal (the
     * pool takes it as a closed-round hit). It does not jump the queue ahead
     * of credited shares: it goes in as a share when it is one, else not at
     * all, and it is no lost block. No caller holds g_job_mu here. */
    pthread_mutex_lock(&g_job_mu);
    int parent_live = memcmp(hdr + 4, g_pool_live_prev, 32) == 0;
    pthread_mutex_unlock(&g_job_mu);
    if (!parent_live) {
      if (!share_target_hit(hash, nonce)) return 0;
      block = 0;
    }
  }
  Share ev;
  int lost = 0;
  pthread_mutex_lock(&g_q_mu);
  if ((g_qtail + 1) % QCAP == g_qhead) {
    if (!block) {
      atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
      pthread_mutex_unlock(&g_q_mu);
      return 0;
    }
    lost = make_room_locked(&ev);
  }
  g_meets++;
  Share *s;
  if (block) {
    g_qhead = (g_qhead + QCAP - 1) % QCAP;
    s = &g_q[g_qhead];
  } else {
    s = &g_q[g_qtail];
  }
  s->block = block;
  snprintf(s->jobId, sizeof(s->jobId), "%s", jobId);
  s->nonce = nonce;
  s->gen = gen;
  s->rid = rid;
  s->stamp = stamp;
  s->share_bits = credit_bits_of_nonce(nonce);
  memcpy(s->prev, hdr + 4, 32);
  memcpy(s->header, hdr, SHEAR_HEADER_LEN);
  memcpy(s->digest, hash, 32);
  shear_hash_hex(hash, s->hash);
  snprintf(g_last_job, sizeof(g_last_job), "%s", jobId);
  g_last_nonce = nonce;
  snprintf(g_last_hash, sizeof(g_last_hash), "%s", s->hash);
  if (!block) g_qtail = (g_qtail + 1) % QCAP;
  pthread_mutex_unlock(&g_q_mu);
  if (lost) note_evicted_block(&ev);
  return 1;
}

static int dequeue_share(Share *out) {
  pthread_mutex_lock(&g_q_mu);
  if (g_qhead == g_qtail) {
    pthread_mutex_unlock(&g_q_mu);
    return 0;
  }
  *out = g_q[g_qhead];
  g_qhead = (g_qhead + 1) % QCAP;
  pthread_mutex_unlock(&g_q_mu);
  return 1;
}

/* Puts a dequeued entry back (a submit in flight, a write that would block,
 * a busy reply). A block hit goes to the head; a share goes behind every
 * queued block hit, so a block hit queued meanwhile still goes first. On a
 * full queue a share is dropped (counted, returns 0); a block hit makes room
 * as in enqueue_share_at. */
static int enqueue_front(const Share *s) {
  Share ev;
  int lost = 0;
  pthread_mutex_lock(&g_q_mu);
  if ((g_qhead + QCAP - 1) % QCAP == g_qtail) {
    if (!s->block) {
      atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
      pthread_mutex_unlock(&g_q_mu);
      return 0;
    }
    lost = make_room_locked(&ev);
  }
  int at = (g_qhead + QCAP - 1) % QCAP;
  if (!s->block) {
    /* Shift the block hits one slot toward the new head. */
    int i = g_qhead;
    while (i != g_qtail && g_q[i].block) {
      g_q[at] = g_q[i];
      at = i;
      i = (i + 1) % QCAP;
    }
  }
  g_q[at] = *s;
  g_qhead = (g_qhead + QCAP - 1) % QCAP;
  pthread_mutex_unlock(&g_q_mu);
  if (lost) note_evicted_block(&ev);
  return 1;
}

#ifdef SHEAR_TEST_HOOKS
/* Tests only: runs in a worker between a hash_next hit and its re-check. */
static void (*g_test_hit_hook)(void) = NULL;
#endif

/* Hash threads that asked for the lowest priority, and those the OS then
 * reported at it. */
static void build_thread_lowest(void) { (void)shear_prio_lower_self(); }

static atomic_int g_prio_seen = 0;
static atomic_int g_prio_low = 0;

static void *hash_worker(void *arg) {
  int tid = (int)(intptr_t)arg;
  /* This thread only (hash_prio.h). The main thread stays as it is. */
  if (shear_prio_lower_self() == 0 && shear_prio_self_is_lowest() == 1)
    atomic_fetch_add_explicit(&g_prio_low, 1, memory_order_relaxed);
  atomic_fetch_add_explicit(&g_prio_seen, 1, memory_order_release);
#if defined(__linux__)
  {
    cpu_set_t set;
    CPU_ZERO(&set);
    int cpu = tid;
    if (g_cpu_map_n > 0) cpu = g_cpu_map[tid % g_cpu_map_n];
    else {
      long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
      if (ncpu < 1) ncpu = 1;
      cpu = tid % (int)ncpu;
    }
    CPU_SET((unsigned)cpu, &set);
    pthread_setaffinity_np(pthread_self(), sizeof(set), &set);
  }
#endif
  uint64_t n = g_origin + (uint64_t)tid;
  JobSnap job;
  memset(&job, 0, sizeof(job));
  int last_gen = -1;
  unsigned last_stamp = 0;
  unsigned char header[SHEAR_HEADER_LEN];
  unsigned char primed_hdr[SHEAR_HEADER_LEN];
  int primed = 0;
  uint64_t primed_n = 0;
  while (!g_stop) {
    int seq = atomic_load_explicit(&g_job_seq, memory_order_acquire);
    unsigned stamp = atomic_load_explicit(&g_stamp_seq, memory_order_acquire);
    if (seq != last_gen || !job.have) {
      primed = 0;
      if (!copy_main_job(&job)) {
        usleep(10000);
        continue;
      }
      last_gen = job.gen;
      last_stamp = atomic_load_explicit(&g_stamp_seq, memory_order_acquire);
      memcpy(header, job.header, SHEAR_HEADER_LEN);
      shear_bind(header);
      n = g_origin + (uint64_t)tid;
    } else if (stamp != last_stamp) {
      unsigned char live[SHEAR_HEADER_LEN];
      pthread_mutex_lock(&g_job_mu);
      int have_live = g_have_main && g_main_job.have;
      if (have_live) {
        memcpy(live, g_main_job.header, SHEAR_HEADER_LEN);
        job.rid = g_main_job.rid;
        job.stamp = g_main_job.stamp;
        /* The jobId too: a new jobId on the live header (then its restamp)
         * moves rid and stamp to the new record; shares under the old jobId
         * with the new header were bad_hash. */
        snprintf(job.jobId, sizeof(job.jobId), "%s", g_main_job.jobId);
      }
      pthread_mutex_unlock(&g_job_mu);
      if (!have_live) {
        usleep(10000);
        continue;
      }
      last_stamp = stamp;
      /* hash_next returns the previous header's digest. Any restamp (even
       * same K / timestamp-only) must drop the in-flight pair. Submitting
       * that digest against the live header is pool bad_hash. */
      primed = 0;
      memcpy(header, live, SHEAR_HEADER_LEN);
    }
    uint64_t stamped = stamp_share_nonce(n);
    shear_set_nonce(header, stamped);
    if (!primed) {
      if (shear_hash_first(header) != 0) {
        unsigned char hash[32];
        int hr = shear_hash(header, hash);
        int nonzero = 0;
        for (int zi = 0; zi < 32; zi++) if (hash[zi]) nonzero = 1;
        if (hr != 0 || !nonzero) {
          atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
          n += (uint64_t)g_threads;
          continue;
        }
        atomic_fetch_add_explicit(&g_hashes, 1, memory_order_relaxed);
        if (atomic_load_explicit(&g_job_seq, memory_order_acquire) == last_gen
            && share_or_block_hit(hash, stamped)) {
          enqueue_share_at(job.jobId, stamped, hash, header, job.gen, job.rid, job.stamp);
        }
        n += (uint64_t)g_threads;
        continue;
      }
      primed = 1;
      primed_n = stamped;
      memcpy(primed_hdr, header, SHEAR_HEADER_LEN);
      n += (uint64_t)g_threads;
      continue;
    }
    unsigned char hash[32];
    if (shear_hash_next(header, hash) != 0) {
      primed = 0;
      continue;
    }
    atomic_fetch_add_explicit(&g_hashes, 1, memory_order_relaxed);
    if (atomic_load_explicit(&g_job_seq, memory_order_acquire) == last_gen
        && share_or_block_hit(hash, primed_n)) {
#ifdef SHEAR_TEST_HOOKS
      if (g_test_hit_hook) g_test_hit_hook();
#endif
      unsigned char check[32];
      int hr = shear_hash(primed_hdr, check);
      int nonzero = 0;
      for (int zi = 0; zi < 32; zi++) if (check[zi]) nonzero = 1;
      if (hr != 0 || !nonzero) {
        atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
        primed = 0;
        continue;
      }
      if (memcmp(hash, check, 32) != 0) {
        memcpy(hash, check, 32);
        if (!share_or_block_hit(hash, primed_n)) {
          atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
          primed_n = stamped;
          memcpy(primed_hdr, header, SHEAR_HEADER_LEN);
          n += (uint64_t)g_threads;
          continue;
        }
      }
      enqueue_share_at(job.jobId, primed_n, hash, primed_hdr, job.gen, job.rid, job.stamp);
    }
    primed_n = stamped;
    memcpy(primed_hdr, header, SHEAR_HEADER_LEN);
    n += (uint64_t)g_threads;
  }
  return NULL;
}

static void seed_origin(void) {
#if defined(__APPLE__)
  arc4random_buf(&g_origin, sizeof(g_origin));
#else
  FILE *ur = fopen("/dev/urandom", "rb");
  if (!ur || fread(&g_origin, sizeof(g_origin), 1, ur) != 1) {
    g_origin = ((uint64_t)time(NULL) << 16) ^ (uint64_t)getpid();
  }
  if (ur) fclose(ur);
#endif
}

static void clear_jobs(void) {
  pthread_mutex_lock(&g_job_mu);
  g_have_main = 0;
  g_have_pending = 0;
  atomic_store_explicit(&g_job_seq, 0, memory_order_release);
  /* The new connection may reach another pool process (a restart): hold
   * the queue until its first job line, and credit only records a line of
   * it shows (see the pool view). */
  g_pool_conn++;
  g_pool_hold = 1;
  pthread_mutex_unlock(&g_job_mu);
  /* A witness asked on the old socket never comes: the new connection's job
   * lines ask again (R37). */
  held_clear();
  /* The queue is kept across the reconnect: one pool process holds its jobs
   * in one store for every connection (store.jobs) and credits a submit by
   * its jobId, whatever connection sent it. After the new connection's
   * first job line the pool view judges each entry (a lost block is
   * counted there), and block hits go first. */
  /* The in-flight submit's reply went with the old socket: nothing is in
   * flight on the new one, so the next submit does not wait for a reply
   * that cannot come. A block hit in flight goes back to the head (the pool
   * may never have read it; a second copy costs one duplicate reply). A
   * share in flight is not resubmitted: the pool may have credited it. */
  if (g_have_sent && g_sent.block) enqueue_front(&g_sent);
  g_have_sent = 0;
  atomic_store(&g_inflight, 0);
}

/* Submits the queue head first while the pool view credits it. A write
 * that fails (the pool end is gone, a short write) puts the entry back and
 * closes the connection: mine_once reconnects, and the queue, block hits
 * first, goes out on the new one after its first job line. */
static void flush_shares(Conn *mainc) {
  Share s;
  /* After a reconnect nothing goes out before the first job line. */
  pthread_mutex_lock(&g_job_mu);
  int hold = g_pool_hold;
  pthread_mutex_unlock(&g_job_mu);
  if (hold) return;
  /* After a busy reply nothing goes out until the backoff has passed (PSA-25). */
  if (g_busy_until_ms && mono_ms() < g_busy_until_ms) return;
  while (dequeue_share(&s)) {
    /* PSA-28: a block entry whose parent the pool has left since it was
     * queued (a job on a new parent came in) can never seal. It is judged as
     * a new hit is (enqueue_share_at): put back as a share, behind every live
     * block hit, when it is one; else dropped. Neither is a lost block. */
    if (s.block) {
      pthread_mutex_lock(&g_job_mu);
      int dead = memcmp(s.prev, g_pool_live_prev, 32) != 0;
      pthread_mutex_unlock(&g_job_mu);
      if (dead) {
        if (share_target_hit(s.digest, s.nonce)) {
          s.block = 0;
          enqueue_front(&s);
        } else {
          atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
        }
        continue;
      }
    }
    /* Submit only what the pool would credit now (the pool view). */
    pthread_mutex_lock(&g_job_mu);
    int credit = pool_credits_locked(s.rid, s.stamp, mono_ms(), s.block);
    /* A lost block is the one drop a log must show. */
    if (!credit) {
      PoolJob *r = pool_rec_locked(s.rid);
      note_dropped_block_locked(&s, r && r->conn != g_pool_conn ? "reconnect" : "pool_view");
    }
    pthread_mutex_unlock(&g_job_mu);
    if (!credit) {
      atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
      continue;
    }
    int live = atomic_load_explicit(&g_share_bits_live, memory_order_relaxed);
    /* A block hit seals at any share width. */
    if (!s.block && live > s.share_bits && s.share_bits > 0) {
      atomic_fetch_add_explicit(&g_dropped, 1, memory_order_relaxed);
      continue;
    }
    if (atomic_load_explicit(&g_inflight, memory_order_acquire) >= IN_FLIGHT_MAX) {
      enqueue_front(&s);
      return;
    }
    int wr = send_submit(mainc, g_login, g_threads, s.jobId, s.nonce, s.hash, s.header);
    if (wr == 1) {
      enqueue_front(&s);
      return;
    }
    if (wr != 0) {
      enqueue_front(&s);
      conn_close(mainc);
      return;
    }
    g_sent = s;
    g_have_sent = 1;
    atomic_fetch_add_explicit(&g_inflight, 1, memory_order_relaxed);
    g_submitted++;
  }
}

static void fmt_hashrate(double hs, char *buf, size_t n) {
  static const char *units[] = {
    "R/s", "kR/s", "mR/s", "gR/s", "tR/s", "pR/s", "eR/s", "zR/s",
  };
  int i = 0;
  if (!(hs > 0.0)) {
    snprintf(buf, n, "0.0 R/s");
    return;
  }
  while (hs >= 1000.0 && i < 7) {
    hs /= 1000.0;
    i += 1;
  }
  if (i == 0) snprintf(buf, n, "%.1f %s", hs, units[i]);
  else snprintf(buf, n, "%.2f %s", hs, units[i]);
}

static void print_startup(const char *hex, int ok) {
  shear_startup_info info;
  char buf[1200];
  int threads = g_threads >= 1 ? g_threads : (g_cpu_cores > 0 ? g_cpu_cores : 1);
  memset(&info, 0, sizeof info);
  info.full = shear_hash_full_mode();
  info.pages = (shear_page_kind)shear_hash_dataset_page_kind();
  info.jit = shear_hash_jit_on();
  info.jit_platform = shear_jit_platform();
  info.threads = threads;
  info.affinity = g_cpu_map_n > 0 ? g_cpu_map : NULL;
  info.affinity_n = 0;
  if (g_cpu_map_n > 0) {
    info.affinity_n = g_cpu_map_n;
    if (g_threads >= 1 && g_threads < info.affinity_n) info.affinity_n = g_threads;
    if (info.affinity_n > 16) info.affinity_n = 16;
  }
  info.dataset_init_ms = shear_hash_dataset_init_ms();
  info.selftest_ok = ok;
  info.selftest_hex = hex ? hex : "";
  info.ram_mib = shear_host_ram_mib();
  info.aes = shear_hash_aes_on();
  info.want_full = g_want_full;
  shear_format_startup(&info, buf, sizeof buf);
  fputs(buf, stdout);
  fflush(stdout);
}

static void print_config(void) {
  printf("{\"name\":\"%s\",\"client\":\"%s\",\"algorithm\":\"%s\",\"personalisation\":\"%s\","
         "\"version\":\"%s\",\"clientLogin\":\"direct\",\"feePct\":0,"
         "\"pool\":\"%s:%d\",\"headerBytes\":%d,\"magic\":\"%s\","
         "\"rxMode\":\"%s\",\"datasetPages\":\"%s\",\"jit\":%s,\"rxCacheMiB\":%d,\"hugePages\":%s,"
         "\"threads\":%d,\"backend\":\"%s\",\"destBound\":%s,\"dest20\":\"%s\",\"tls\":%s,"
         "\"liveKeyOnly\":%s}\n",
         SHEAR_MINER_NAME, SHEAR_CLIENT, SHEAR_ALGO, SHEAR_PERSONAL,
         SHEAR_VERSION, g_host, g_port, SHEAR_HEADER_LEN, SHEAR_MAGIC,
         shear_hash_full_mode() ? "full" : "light",
         shear_page_kind_name((shear_page_kind)shear_hash_dataset_page_kind()),
         shear_hash_jit_on() ? "true" : "false",
         SHEAR_RX_CACHE_MIB,
         shear_pages_are_huge((shear_page_kind)shear_hash_dataset_page_kind()) ? "true" : "false",
         g_threads, shear_hash_backend(),
         g_have_note ? "true" : "false",
         g_have_note ? g_dest20_hex : "",
         g_tls ? "true" : "false",
         shear_live_key_only() ? "true" : "false");
}

static int mine_once(void) {
  /* Static: CONN_CAP is too large for a thread stack (Windows gives 1 MiB). */
  static Conn mainc;
  memset(&mainc, 0, sizeof(mainc));
  mainc.fd = -1;
  clear_jobs();
  if (conn_open(&mainc, g_host, g_port) != 0) {
    fprintf(stderr, "connect failed %s:%d\n", g_host, g_port);
    return -1;
  }
  if (send_login(&mainc, g_login, g_threads) != 0) {
    fprintf(stderr, "pool login failed\n");
    conn_close(&mainc);
    return -1;
  }
  time_t started = time(NULL);
  g_t0 = started;
  time_t last_stats = started;
  for (;;) {
    fd_set rfds;
    FD_ZERO(&rfds);
    int maxfd = -1;
    if (mainc.fd >= 0) {
      FD_SET(mainc.fd, &rfds);
      if (mainc.fd > maxfd) maxfd = mainc.fd;
    }
    struct timeval tv;
    tv.tv_sec = 0;
    tv.tv_usec = 50000;
    if (maxfd >= 0) select(maxfd + 1, &rfds, NULL, NULL, &tv);
    else usleep(50000);

    if (mainc.fd >= 0) {
      int r = conn_read(&mainc);
      if (r < 0) {
        fprintf(stderr, "main socket closed\n");
        break;
      }
      if (r > 0) drain_lines(&mainc);
    }
    promote_pending_job();
    flush_shares(&mainc);
    if (mainc.fd < 0) {
      fprintf(stderr, "main socket write failed\n");
      break;
    }
    time_t now = time(NULL);
    if (now != last_stats) {
      (void)send_stats(&mainc, g_login, g_threads);
      last_stats = now;
      uint64_t h = atomic_load_explicit(&g_hashes, memory_order_relaxed);
      if (g_rate_t0 == 0) {
        g_rate_h0 = h;
        g_rate_t0 = now;
      }
      double dt = (double)(now - g_rate_t0);
      if (dt >= RATE_MIN_DT) {
        if (h > g_rate_h0) {
          double inst = (double)(h - g_rate_h0) / dt;
          if (g_smooth_hs > 0 && inst < g_smooth_hs * RATE_HOLD_FRAC) {
            /* Blockfound RandomX K pause / between-block quiet — hold paint. */
            g_rate_h0 = h;
            g_rate_t0 = now;
          } else {
            if (g_smooth_hs <= 0) g_smooth_hs = inst;
            else {
              double alpha = 1.0 - exp(-dt / 8.0);
              g_smooth_hs += alpha * (inst - g_smooth_hs);
            }
            g_rate_h0 = h;
            g_rate_t0 = now;
          }
        }
        /* No hashes this tick: do not reset t0 (that makes the next 2s a burst). */
      }
      char rate[32];
      fmt_hashrate(g_smooth_hs, rate, sizeof(rate));
      char jobId[80] = "-";
      int sb = 0, bb = 0, height = g_height;
      pthread_mutex_lock(&g_job_mu);
      if (g_have_main && g_main_job.have) {
        snprintf(jobId, sizeof(jobId), "%s", g_main_job.jobId);
        sb = g_main_job.share_bits;
        bb = g_main_job.block_bits;
        if (g_main_job.height > 0) height = g_main_job.height;
      }
      pthread_mutex_unlock(&g_job_mu);
      uint64_t round = h >= g_round0 ? h - g_round0 : h;
      double elapsed = (double)(now - (g_t0 ? g_t0 : now));
      if (elapsed < 1) elapsed = 1;
      if (g_color) {
        printf("hashes=" C_DIM "%llu" C_RST " round=" C_CYN "%llu" C_RST " hashrate=" C_WHT "%s" C_RST
               " accepted=" C_GRN "%d" C_RST " rejected=" C_RED "%d" C_RST
               " submitted=" C_DIM "%llu" C_RST " blocks=" C_MAG "%d" C_RST " dropped=" C_YEL "%llu" C_RST
               " blockLost=%llu threads=%d cpuCores=%d cpuThreads=%d "
               "job=" C_CYN "%s" C_RST " height=" C_CYN "%d" C_RST " shareBits=%d blockBits=%d backend=%s user=%s pool=%s:%d elapsed=%.0fs inflight=%d\n",
               (unsigned long long)h, (unsigned long long)round, rate, g_accepted, g_rejected,
               (unsigned long long)g_submitted, g_blocks, (unsigned long long)atomic_load_explicit(&g_dropped, memory_order_relaxed),
               (unsigned long long)atomic_load_explicit(&g_block_lost, memory_order_relaxed),
               g_threads, g_cpu_cores, g_cpu_threads, jobId, height, sb, bb,
               shear_hash_backend(), g_login, g_host, g_port, elapsed,
               atomic_load(&g_inflight));
        fflush(stdout);
      } else {
        printf("hashes=%llu round=%llu hashrate=%s accepted=%d rejected=%d submitted=%llu blocks=%d dropped=%llu "
               "blockLost=%llu threads=%d cpuCores=%d cpuThreads=%d job=%s height=%d shareBits=%d blockBits=%d "
               "backend=%s user=%s pool=%s:%d elapsed=%.0fs inflight=%d\n",
               (unsigned long long)h, (unsigned long long)round, rate, g_accepted, g_rejected,
               (unsigned long long)g_submitted, g_blocks, (unsigned long long)atomic_load_explicit(&g_dropped, memory_order_relaxed),
               (unsigned long long)atomic_load_explicit(&g_block_lost, memory_order_relaxed),
               g_threads, g_cpu_cores, g_cpu_threads, jobId, height, sb, bb,
               shear_hash_backend(), g_login, g_host, g_port, elapsed,
               atomic_load(&g_inflight));
        fflush(stdout);
      }
    }
    if (g_stop) break;
  }
  conn_close(&mainc);
  return 0;
}

int main(int argc, char **argv) {
  {
    /* Section 8: local phone check before help, pool login, solo, or hashing. */
    ShearkHostFacts phone_facts;
    sheark_read_local_facts(&phone_facts);
    if (sheark_refuse_phone(&phone_facts, stderr)) return 1;
  }
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--stamp") == 0 && i + 1 < argc) {
      int bits = atoi(argv[++i]);
      unsigned long long low = (i + 1 < argc) ? strtoull(argv[++i], NULL, 0) : 1ull;
      uint64_t stamped = shear_stamp_share_nonce(low, bits);
      printf("%llu %d\n", (unsigned long long)stamped, shear_credit_bits_of_nonce(stamped));
      return 0;
    }
  }
  int do_selftest = 0;
  int do_cfg = 0;
  int bench_secs = 0;
  const char *backend_arg = "jit-full";
  const char *verify_hex = NULL;
  const char *view_key_path = NULL;
  int want_help = 0;
  device_inventory();
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--backend") == 0 && i + 1 < argc) {
      backend_arg = argv[++i];
      g_want_full = strcmp(backend_arg, "jit-full") == 0;
    }
    if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) want_help = 1;
  }
  if (want_help) {
    usage(stdout);
    return 0;
  }
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--selftest") == 0) do_selftest = 1;
    else if (strcmp(argv[i], "--print-config") == 0) do_cfg = 1;
    else if (strcmp(argv[i], "--verify") == 0 && i + 1 < argc) verify_hex = argv[++i];
    else if (strcmp(argv[i], "--bench") == 0) {
      bench_secs = 1;
      if (i + 1 < argc && argv[i + 1][0] >= '1' && argv[i + 1][0] <= '9')
        bench_secs = atoi(argv[++i]);
    } else if (strcmp(argv[i], "--pool") == 0 && i + 1 < argc) {
      const char *spec = argv[++i];
      if (strncmp(spec, "stratum+ssl://", 14) == 0) {
        g_tls = 1;
        g_cleartext_url = 0;
        spec += 14;
      } else if (strncmp(spec, "stratum+tcp://", 14) == 0) {
        g_tls = 0;
        g_cleartext_url = 1;
        spec += 14;
      } else {
        g_tls = 0;
        g_cleartext_url = 1;
      }
      snprintf(g_host_buf, sizeof(g_host_buf), "%s", spec);
      char *colon = strrchr(g_host_buf, ':');
      if (colon && colon != g_host_buf && *(colon + 1)) {
        *colon = 0;
        g_port = atoi(colon + 1);
      }
      g_host = g_host_buf;
    } else if (strcmp(argv[i], "--tls") == 0) {
      g_tls = 1;
      g_cleartext_url = 0;
    } else if (strcmp(argv[i], "--require-tls") == 0) {
      g_require_tls = 1;
      g_tls = 1;
    } else if (strcmp(argv[i], "--tls-ca") == 0 && i + 1 < argc) {
      g_tls_ca = argv[++i];
    } else if (strcmp(argv[i], "--tls-pin") == 0) {
      fprintf(stderr, "tls pin refused\n");
      return 2;
    } else if (strcmp(argv[i], "--user") == 0 && i + 1 < argc) {
      g_user = argv[++i];
    } else if (strcmp(argv[i], "--dest") == 0 && i + 1 < argc) {
      snprintf(g_dest, sizeof(g_dest), "%s", argv[++i]);
    } else if (strcmp(argv[i], "--mine-base") == 0 && i + 1 < argc) {
      const char *hex = argv[++i];
      size_t n = strlen(hex);
      int ok = n == 256;
      for (size_t k = 0; ok && k < n; k++) {
        char ch = hex[k];
        ok = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f');
      }
      if (!ok) {
        fprintf(stderr, "--mine-base takes the 128-byte certificate as 256 lower-case hex characters\n");
        return 2;
      }
      snprintf(g_mine_base, sizeof(g_mine_base), "%s", hex);
    } else if (strcmp(argv[i], "--view-key-file") == 0 && i + 1 < argc) {
      view_key_path = argv[++i];
    } else if (strcmp(argv[i], "--pool-fee-dest") == 0 && i + 1 < argc) {
      const char *fd = argv[++i];
      size_t n = strlen(fd);
      int ok = n > 4 && n < sizeof(g_pool_fee_dest) && strncmp(fd, "user", 4) == 0;
      for (size_t k = 0; ok && k < n; k++) ok = isalnum((unsigned char)fd[k]) != 0;
      if (!ok) {
        fprintf(stderr, "--pool-fee-dest takes the pool's fee dest (user..., letters and digits)\n");
        return 2;
      }
      snprintf(g_pool_fee_dest, sizeof(g_pool_fee_dest), "%s", fd);
    } else if (strcmp(argv[i], "--view-key") == 0) {
      /* N5: the stats key never goes on the command line (ps shows it to
       * every user). The value is not read and never echoed. */
      fprintf(stderr, "--view-key is gone: the stats key never goes on the command line. Save it to a file only you "
                      "can read (chmod 600) and pass --view-key-file <file>, or set SHEAR_VIEW_KEY\n");
      return 2;
    } else if (strcmp(argv[i], "--solo") == 0) {
      g_solo = 1;
    } else if (strcmp(argv[i], "--threads") == 0 && i + 1 < argc) {
      g_threads = atoi(argv[++i]);
      if (g_threads < 1) g_threads = 1;
    } else if (strcmp(argv[i], "--backend") == 0 && i + 1 < argc) {
      i++;
    } else if (strcmp(argv[i], "--require-full") == 0) {
      g_require_full = 1;
    } else if (strcmp(argv[i], "--notls") == 0) {
      g_cleartext_url = 1;
      g_tls = 0;
    }
  }
  if (view_key_load(view_key_path) != 0) return 2;
  if (g_require_full) {
    backend_arg = "jit-full";
    g_want_full = 1;
    shear_hash_set_require_full(1);
  }
  /* Flag order must not matter. Refuse before the dataset alloc so a bad URL
     does not spend seconds on jit-full. print-config exits before mining. */
  if (!do_selftest && !verify_hex && g_require_tls && (g_cleartext_url || !g_tls)) {
    fprintf(stderr, "requireTls: refusing cleartext\n");
    return 2;
  }
  /* The dataset and cache builds are the miner's hash work too: lowest
   * priority on those threads, set by each one on itself. */
  shear_hash_set_build_thread_hook(build_thread_lowest);
  {
    int br = shear_hash_set_backend(backend_arg);
    if (br == 2) {
      print_startup("", 0);
      return 1;
    }
    if (br != 0) {
      fprintf(stderr, "unknown or unavailable --backend %s; using %s\n", backend_arg,
              shear_hash_backend());
    }
  }
  if (do_selftest) {
    char hex[65];
    unsigned char header[SHEAR_HEADER_LEN];
    unsigned char k[32];
    char khex[65];
    memset(header, 0, SHEAR_HEADER_LEN);
    header[0] = 1;
    int ok = shear_selftest(hex);
    print_startup(hex, ok);
    shear_key(header, k);
    shear_hash_hex(k, khex);
    printf("selftest %s %s backend=%s\n", ok ? "ok" : "fail", hex, shear_hash_backend());
    printf("k %s\n", khex);
    printf("client=%s algorithm=%s personalisation=%s\n", SHEAR_CLIENT, SHEAR_ALGO, SHEAR_PERSONAL);
    if (strcmp(hex, "5d00a24233609829e59d6e83d9fcd2f262c4014e772a23024fd3db4e66ee2066") == 0) {
      ok = 0;
    }
    return ok ? 0 : 1;
  }
  if (verify_hex) {
    char digest[65];
    char khex[65];
    int vr = shear_verify_header_hex(verify_hex, digest, khex);
    if (vr < 0) {
      fprintf(stderr, "bad header hex\n");
      return 1;
    }
    if (vr != 0) {
      /* No digest line: a caller (crypto/shear_hash.js hashViaMiner) must
       * never read a failed hash as a digest. */
      fprintf(stderr, "hash failed: no digest\n");
      return 1;
    }
    printf("digest %s\nk %s\n", digest, khex);
    return 0;
  }
  /* Mining: a header whose key is not the live dataset is refused (NOT_LIVE),
   * never rebuilt under running hashes. --verify and --selftest above hash
   * any key, as the node addon does. */
  shear_set_live_key_only(1);
  if (g_threads < 1) g_threads = g_cpu_cores > 0 ? g_cpu_cores : 1;
  if (do_cfg) {
    if (g_user && build_login(g_user)) init_note_commit();
    print_config();
    return 0;
  }
  if (bench_secs > 0) {
    unsigned char header[SHEAR_HEADER_LEN];
    unsigned char hash[32];
    char hex[65];
    int ok = shear_selftest(hex);
    print_startup(hex, ok);
    if (!ok) {
      fprintf(stderr, "ShearK-Miner: hash selftest failed against %s. Refusing to mine.\n", SHEAR_SELFTEST_VECTOR);
      return 1;
    }
    memset(header, 0, SHEAR_HEADER_LEN);
    header[0] = 1;
    time_t t0 = time(NULL);
    uint64_t n = 0, h = 0;
    int primed = 0;
    while (time(NULL) - t0 < bench_secs) {
      shear_set_nonce(header, n);
      if (!primed) {
        if (shear_hash_first(header) != 0) {
          if (shear_hash(header, hash) != 0) {
            fprintf(stderr, "bench: hash failed\n");
            return 1;
          }
          h += 1;
          n += 1;
          continue;
        }
        primed = 1;
        n += 1;
        continue;
      }
      if (shear_hash_next(header, hash) != 0) {
        primed = 0;
        continue;
      }
      h += 1;
      n += 1;
    }
    double secs = (double)bench_secs;
    printf("bench hashes=%llu rate=%.0f R/s backend=%s (%.0fs)\n",
           (unsigned long long)h, (double)h / secs, shear_hash_backend(), secs);
    return 0;
  }
  if (g_require_tls && !g_tls) {
    fprintf(stderr, "requireTls: refusing cleartext\n");
    return 2;
  }
  if (!g_user) {
    usage(stderr);
    return 2;
  }
  if (!build_login(g_user)) {
    fprintf(stderr, "user must be a worker name: 1 to 32 letters, digits, underscores, or hyphens\n");
    return 2;
  }
  fprintf(stderr, "this program does not log in. Shares are built by the lock-book miner entry.\n");
  return 2;
#if defined(_WIN32)
  {
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
      fprintf(stderr, "WSAStartup failed\n");
      return 3;
    }
  }
#endif
  signal(SIGINT, on_sig);
#ifndef _WIN32
  signal(SIGTERM, on_sig);
  signal(SIGPIPE, SIG_IGN);
#endif
  seed_origin();
  {
    const char *term = getenv("TERM");
    if (getenv("NO_COLOR") || (term && strcmp(term, "dumb") == 0)) g_color = 0;
  }
  setvbuf(stdout, NULL, _IOLBF, 0);
#if defined(_WIN32)
  {
    HANDLE hout = GetStdHandle(STD_OUTPUT_HANDLE);
    DWORD mode = 0;
    if (hout && GetConsoleMode(hout, &mode))
      SetConsoleMode(hout, mode | 0x0004);
  }
#endif
  {
    char hex[65];
    int ok = shear_selftest(hex);
    print_startup(hex, ok);
    if (!ok) {
      fprintf(stderr, "ShearK-Miner: hash selftest failed against %s. Refusing to mine.\n", SHEAR_SELFTEST_VECTOR);
      return 1;
    }
  }
  printf("ShearK-Miner %s (ShearHash-v3 %s)\n", SHEAR_VERSION,
         shear_hash_full_mode() ? "full" : "light");
  printf("%s://%s:%d user=%s dest=%s threads=%d coin=SHE algo=%s backend=%s hugePages=%s\n",
         g_tls ? "stratum+ssl" : "stratum+tcp",
         g_host, g_port, g_login, g_dest[0] ? g_dest : "-", g_threads, SHEAR_ALGO,
         shear_hash_backend(), shear_hash_huge_pages() ? "yes" : "no");
  printf("device cpuCores=%d cpuThreads=%d", g_cpu_cores, g_cpu_threads);
  if (g_cpu_map_n > 0) {
    printf(" pin=");
    int show = g_threads < g_cpu_map_n ? g_threads : g_cpu_map_n;
    if (show > 16) show = 16;
    for (int i = 0; i < show; i++) printf("%s%d", i ? "," : "", g_cpu_map[i]);
  }
  printf("\n");
  fflush(stdout);
  int n = g_threads;
  pthread_t *th = calloc((size_t)n, sizeof(pthread_t));
  if (!th) return 1;
  for (int i = 0; i < n; i++) {
    if (pthread_create(&th[i], NULL, hash_worker, (void *)(intptr_t)i) != 0) {
      fprintf(stderr, "thread start failed\n");
      g_stop = 1;
      n = i;
      break;
    }
  }
  {
    /* Each hash thread sets its priority first thing; half a second is far
     * more than that takes. */
    for (int w = 0; w < 500 && atomic_load_explicit(&g_prio_seen, memory_order_acquire) < n; w++) usleep(1000);
    int low = atomic_load_explicit(&g_prio_low, memory_order_relaxed);
    if (low == n) printf("hash threads priority=lowest (%s) %d/%d\n", SHEAR_PRIO_LABEL, low, n);
    else printf("hash threads priority=lowest on %d/%d only\n", low, n);
    fflush(stdout);
  }
  while (!g_stop) {
    mine_once();
    if (g_stop) break;
    printf("reconnect in 2s %s %d\n", g_host, g_port);
    fflush(stdout);
#if defined(_WIN32)
    Sleep(2000);
#else
    sleep(2);
#endif
  }
  g_stop = 1;
  for (int i = 0; i < n; i++) pthread_join(th[i], NULL);
  free(th);
  /* An epoch prep for the next key may still be building its dataset. Stop
   * and join it before main returns, so no build runs on while the process
   * tears down. */
  int prep = shear_hash_shutdown();
  printf("shutdown prep=%s\n", prep > 0 ? "stopped" : "none");
  fflush(stdout);
  return 0;
}
