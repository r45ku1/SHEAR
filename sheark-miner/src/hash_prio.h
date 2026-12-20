/*
 * Lowest OS priority for the bundled miner's own hash threads (owner ruling,
 * 25 Nov 2026): the threads that hash and the threads that build the hash
 * dataset give way to everything else on the machine, so a wallet beside the
 * miner checks a new header first. The main thread (network, stratum, share
 * submit) is never lowered, so a share is not held back.
 *
 * Every call below acts on the CALLING thread only. Nothing here touches
 * another thread, another process, the process priority class or what is
 * hashed.
 *
 *   Linux, Android: nice 19 on the thread (setpriority with the thread id;
 *     the nice value is per thread under Linux/NPTL, setpriority(2) BUGS).
 *     Not SCHED_IDLE: beside the miner kernel the wallet check measured the
 *     same (351/356 ms against 346/354 ms p50/p95), and a nice 19 thread
 *     keeps five times the weight of an idle-policy one (15 against 3), so a
 *     hash thread that holds the job lock on a busy machine gives it back
 *     sooner and the main thread waits less.
 *   Windows: THREAD_PRIORITY_IDLE, base priority 1 in every class but
 *     realtime (SetThreadPriority). CPU priority only: never
 *     THREAD_MODE_BACKGROUND_BEGIN, which also lowers the memory priority of
 *     a thread that lives in a 2 GB dataset.
 *   macOS: QOS_CLASS_UTILITY at the lowest relative priority. Not
 *     QOS_CLASS_BACKGROUND: on Apple silicon that class runs on the
 *     efficiency cores only, which would cost most of the hash rate.
 *   Elsewhere: nothing is set and the caller is told (ENOSYS).
 */
#ifndef SHEARK_HASH_PRIO_H
#define SHEARK_HASH_PRIO_H

#include <errno.h>
#include <stdatomic.h>
#include <stdio.h>

#if defined(_WIN32)
#include <windows.h>
#define SHEAR_PRIO_LABEL "THREAD_PRIORITY_IDLE"
#elif defined(__APPLE__)
#include <pthread.h>
#include <pthread/qos.h>
#define SHEAR_PRIO_LABEL "QOS_CLASS_UTILITY"
#elif defined(__linux__)
#include <sys/resource.h>
#include <sys/syscall.h>
#include <unistd.h>
#define SHEAR_HASH_NICE 19
#define SHEAR_PRIO_LABEL "nice 19"
#else
#define SHEAR_PRIO_LABEL "not set"
#endif

static atomic_int g_prio_warned = 0;

/* 0 when the calling thread now runs at the lowest priority, else the OS
 * error. */
static int shear_prio_os_lower(void) {
#if defined(_WIN32)
  if (!SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_IDLE)) {
    DWORD e = GetLastError();
    return e ? (int)e : -1;
  }
  return 0;
#elif defined(__APPLE__)
  return pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, QOS_MIN_RELATIVE_PRIORITY);
#elif defined(__linux__)
  if (setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), SHEAR_HASH_NICE) != 0) return errno ? errno : -1;
  return 0;
#else
  return ENOSYS;
#endif
}

/* Lowers the calling thread. A failure is logged once per process and the
 * caller carries on at the priority it has. Returns the OS error, 0 when
 * lowered. */
static int shear_prio_lower_self(void) {
  int e = shear_prio_os_lower();
  if (e != 0 && !atomic_exchange(&g_prio_warned, 1)) {
    fprintf(stderr,
            "ShearK-Miner: could not set the lowest priority on a hash thread (error %d); "
            "mining continues at normal priority\n",
            e);
  }
  return e;
}

/* 1 when the OS reports the calling thread at the priority set above, 0 when
 * it reports another, -1 when it cannot be read. */
static int shear_prio_self_is_lowest(void) {
#if defined(_WIN32)
  int p = GetThreadPriority(GetCurrentThread());
  if (p == THREAD_PRIORITY_ERROR_RETURN) return -1;
  return p == THREAD_PRIORITY_IDLE ? 1 : 0;
#elif defined(__APPLE__)
  qos_class_t q = QOS_CLASS_UNSPECIFIED;
  int rel = 0;
  if (pthread_get_qos_class_np(pthread_self(), &q, &rel) != 0) return -1;
  return q == QOS_CLASS_UTILITY ? 1 : 0;
#elif defined(__linux__)
  errno = 0;
  int p = getpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid));
  if (p == -1 && errno != 0) return -1;
  return p == SHEAR_HASH_NICE ? 1 : 0;
#else
  return -1;
#endif
}

#endif
