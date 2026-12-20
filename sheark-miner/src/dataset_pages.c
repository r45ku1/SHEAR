/* Included from shear_hash.c. Page order for the full dataset:
 * 1 GB pages, then 2 MB huge pages, then normal pages. A miss is a NULL
 * return, not a mode change. The dataset itself is SHEAR_DATASET_BYTES
 * (260 MiB). A 1 GB mapping is rounded up so one huge page can hold it;
 * RandomX initialises only the dataset bytes.
 *
 * JIT code pages are separate: Apple uses MAP_JIT in RandomX
 * allocMemoryPages, Windows uses VirtualAlloc plus VirtualProtect.
 */
#ifndef SHEAR_HASH_INTERPRETER_ONLY

typedef struct shear_page_buf {
  void *ptr;
  size_t mapped;
  void (*freefn)(void *, size_t);
  size_t bytes;
} shear_page_buf;

static size_t shear_round_up(size_t n, size_t page) {
  if (page == 0 || n == 0) return 0;
  if (n > (size_t)-1 - (page - 1)) return 0;
  return (n + (page - 1)) & ~(page - 1);
}

#if defined(_WIN32)

static int shear_lock_memory_privilege(void) {
  HANDLE token = NULL;
  TOKEN_PRIVILEGES tp;
  BOOL ok;
  DWORD err;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token))
    return 0;
  if (!LookupPrivilegeValue(NULL, "SeLockMemoryPrivilege", &tp.Privileges[0].Luid)) {
    CloseHandle(token);
    return 0;
  }
  tp.PrivilegeCount = 1;
  tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
  ok = AdjustTokenPrivileges(token, FALSE, &tp, 0, NULL, NULL);
  err = GetLastError();
  CloseHandle(token);
  return ok && err == ERROR_SUCCESS;
}

static void shear_free_pages(void *ptr, size_t bytes) {
  (void)bytes;
  if (ptr) VirtualFree(ptr, 0, MEM_RELEASE);
}

static void *shear_map_large(size_t bytes, size_t want_min) {
  SIZE_T min;
  if (!bytes || !shear_lock_memory_privilege()) return NULL;
  min = GetLargePageMinimum();
  if (!min || (size_t)min != want_min) return NULL;
  return VirtualAlloc(NULL, bytes, MEM_COMMIT | MEM_RESERVE | MEM_LARGE_PAGES, PAGE_READWRITE);
}

static void *shear_map_1gb(size_t bytes) {
  return shear_map_large(bytes, (size_t)1 << 30);
}

static void *shear_map_2mb(size_t bytes) {
  return shear_map_large(bytes, (size_t)2 << 20);
}

static void *shear_map_normal(size_t bytes) {
  if (!bytes) return NULL;
  return VirtualAlloc(NULL, bytes, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
}

#elif defined(__APPLE__)

#include <sys/mman.h>
#include <mach/vm_statistics.h>

static void shear_free_pages(void *ptr, size_t bytes) {
  if (ptr && bytes) munmap(ptr, bytes);
}

static void *shear_map_1gb(size_t bytes) {
  (void)bytes;
  return NULL;
}

static void *shear_map_2mb(size_t bytes) {
  void *p;
  if (!bytes) return NULL;
  p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, VM_FLAGS_SUPERPAGE_SIZE_2MB, 0);
  if (p == MAP_FAILED) return NULL;
  return p;
}

static void *shear_map_normal(size_t bytes) {
  void *p;
  if (!bytes) return NULL;
  p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (p == MAP_FAILED) return NULL;
  return p;
}

#else

#include <sys/mman.h>
#ifndef MAP_HUGE_SHIFT
#define MAP_HUGE_SHIFT 26
#endif
#ifndef MAP_HUGE_1GB
#define MAP_HUGE_1GB (30 << MAP_HUGE_SHIFT)
#endif
#ifndef MAP_HUGE_2MB
#define MAP_HUGE_2MB (21 << MAP_HUGE_SHIFT)
#endif

static void shear_free_pages(void *ptr, size_t bytes) {
  if (ptr && bytes) munmap(ptr, bytes);
}

static void *shear_map_huge(size_t bytes, int huge) {
  void *p;
  if (!bytes) return NULL;
  p = mmap(NULL, bytes, PROT_READ | PROT_WRITE,
           MAP_PRIVATE | MAP_ANONYMOUS | MAP_HUGETLB | MAP_POPULATE | huge, -1, 0);
  if (p == MAP_FAILED) return NULL;
  return p;
}

static void *shear_map_1gb(size_t bytes) {
  return shear_map_huge(bytes, MAP_HUGE_1GB);
}

static void *shear_map_2mb(size_t bytes) {
  return shear_map_huge(bytes, MAP_HUGE_2MB);
}

static void *shear_map_normal(size_t bytes) {
  void *p;
  if (!bytes) return NULL;
  p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (p == MAP_FAILED) return NULL;
  return p;
}

#endif

static int shear_try_1gb(void *ctx) {
  shear_page_buf *b = (shear_page_buf *)ctx;
  size_t map = shear_round_up(b->bytes, (size_t)1 << 30);
  void *p = shear_map_1gb(map);
  if (!p) return 0;
  b->ptr = p;
  b->mapped = map;
  b->freefn = shear_free_pages;
  return 1;
}

static int shear_try_2mb(void *ctx) {
  shear_page_buf *b = (shear_page_buf *)ctx;
  size_t map = shear_round_up(b->bytes, (size_t)2 << 20);
  void *p = shear_map_2mb(map);
  if (!p) return 0;
  b->ptr = p;
  b->mapped = map;
  b->freefn = shear_free_pages;
  return 1;
}

static int shear_try_normal(void *ctx) {
  shear_page_buf *b = (shear_page_buf *)ctx;
  void *p = shear_map_normal(b->bytes);
  if (!p) return 0;
  b->ptr = p;
  b->mapped = b->bytes;
  b->freefn = shear_free_pages;
  return 1;
}

#endif
