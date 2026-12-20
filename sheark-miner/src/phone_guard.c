#include "phone_guard.h"

#include <stdio.h>
#include <string.h>

#if defined(__linux__)
#include <errno.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#endif
#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <sys/sysctl.h>
#endif

#if defined(__linux__)
static void copy_trim(char *dst, size_t dst_len, const char *src) {
  size_t n = 0;
  if (dst_len == 0) return;
  while (src[n] && src[n] != '\n' && src[n] != '\r' && n + 1 < dst_len) {
    dst[n] = src[n];
    n++;
  }
  dst[n] = 0;
}
#endif

static int starts_with(const char *s, const char *prefix) {
  return s && strncmp(s, prefix, strlen(prefix)) == 0;
}

#if defined(__linux__)
static void join_root(char *dst, size_t dst_len, const char *root, const char *rel) {
  int n;
  if (!root || root[0] == 0 || (root[0] == '/' && root[1] == 0))
    n = snprintf(dst, dst_len, "/%s", rel);
  else
    n = snprintf(dst, dst_len, "%s/%s", root, rel);
  if (n < 0 || (size_t)n >= dst_len)
    dst[0] = 0;
}

static void note_android_line(const char *line, ShearkHostFacts *facts) {
  const char *p = line;
  while (*p == ' ' || *p == '\t') p++;
  if (*p == 0 || *p == '#') return;
  if (strncmp(p, "ro.build.", 9) == 0)
    facts->android = 1;
}

static void discard_rest(FILE *fp) {
  int c;
  while ((c = fgetc(fp)) != EOF && c != '\n')
    ;
}

/* ENOENT and ENOTDIR mean the path is absent. Any other stat error is an
 * Android fact: these paths do not exist on a PC, so a denial is not a
 * desktop. A regular file that cannot be opened is the same kind of fact.
 * The first chunk of an over-long line is checked, then the tail is
 * discarded so it is not read as a new key. */
static void read_prop_file(const char *path, ShearkHostFacts *facts) {
  FILE *fp;
  char line[512];
  struct stat st;

  if (!path[0]) return;
  if (stat(path, &st) != 0) {
    if (errno != ENOENT && errno != ENOTDIR)
      facts->android = 1;
    return;
  }
  /* glibc fopen of a directory succeeds and then reads nothing. A prop
   * path that exists and is not a regular file is still an Android fact. */
  if (!S_ISREG(st.st_mode)) {
    facts->android = 1;
    return;
  }
  fp = fopen(path, "r");
  if (!fp) {
    facts->android = 1;
    return;
  }
  while (fgets(line, (int)sizeof line, fp)) {
    size_t n = strlen(line);
    int overlong = n == sizeof line - 1 && line[n - 1] != '\n';
    note_android_line(line, facts);
    if (overlong)
      discard_rest(fp);
  }
  fclose(fp);
}

/* An Android kernel release contains "-android". The compiler banner and
 * the build user are not the release field. */
static void read_proc_version(const char *path, ShearkHostFacts *facts) {
  FILE *fp;
  char buf[4096];
  char token[128];
  size_t n;
  size_t len;
  const char *prefix = "Linux version ";
  const char *rel;
  const char *end;

  fp = fopen(path, "r");
  if (!fp) return;
  n = fread(buf, 1, sizeof buf - 1, fp);
  fclose(fp);
  buf[n] = 0;
  rel = strstr(buf, prefix);
  if (!rel) return;
  rel += strlen(prefix);
  end = rel;
  while (*end && *end != ' ' && *end != '\t' && *end != '\n' && *end != '\r')
    end++;
  len = (size_t)(end - rel);
  if (len >= sizeof token)
    len = sizeof token - 1;
  memcpy(token, rel, len);
  token[len] = 0;
  if (strstr(token, "-android"))
    facts->android = 1;
}

static int path_is_android_fact(const char *path) {
  struct stat st;
  if (!path[0]) return 0;
  if (stat(path, &st) == 0) return 1;
  if (errno == ENOENT || errno == ENOTDIR) return 0;
  return 1;
}

static void read_android_env(ShearkHostFacts *facts) {
  const char *android_root = getenv("ANDROID_ROOT");
  const char *android_data = getenv("ANDROID_DATA");
  if (android_root && android_root[0]) facts->android = 1;
  if (android_data && android_data[0]) facts->android = 1;
}

static const char *const k_props[] = {
  "system/build.prop",
  "vendor/build.prop",
  "system_root/system/build.prop",
  "product/build.prop",
  "product/etc/build.prop",
  "odm/build.prop",
  "odm/etc/build.prop",
  "default.prop",
  "prop.default",
};

static const char *const k_markers[] = {
  "system/bin/getprop",
  "system/bin/linker64",
  "dev/__properties__",
};
#endif

void sheark_read_local_facts_at(ShearkHostFacts *facts, const char *root) {
  if (!facts) return;
  memset(facts, 0, sizeof *facts);
#if defined(__APPLE__)
  {
    size_t len = sizeof facts->machine;
    if (sysctlbyname("hw.machine", facts->machine, &len, NULL, 0) != 0)
      facts->machine[0] = 0;
    else
      facts->machine[sizeof facts->machine - 1] = 0;
  }
#elif defined(__linux__)
  {
    struct utsname u;
    if (uname(&u) == 0)
      copy_trim(facts->machine, sizeof facts->machine, u.machine);
  }
#endif
#if defined(__linux__)
  {
    char path[1024];
    size_t i;
    for (i = 0; i < sizeof k_props / sizeof k_props[0]; i++) {
      join_root(path, sizeof path, root, k_props[i]);
      read_prop_file(path, facts);
    }
    for (i = 0; i < sizeof k_markers / sizeof k_markers[0]; i++) {
      join_root(path, sizeof path, root, k_markers[i]);
      if (path_is_android_fact(path))
        facts->android = 1;
    }
    join_root(path, sizeof path, root, "proc/version");
    read_proc_version(path, facts);
    read_android_env(facts);
  }
#else
  (void)root;
#endif
}

void sheark_read_local_facts(ShearkHostFacts *facts) {
  sheark_read_local_facts_at(facts, NULL);
}

int sheark_facts_are_phone(const ShearkHostFacts *facts) {
  /* Section 8 requires a local exit before the pool or solo path.
   * The answered card names the facts: an Apple machine id prefixed
   * iPhone or iPad, or any local Android fact, including tablets.
   * A tablet token does not override those. iPod is not refused.
   * An Android or iOS compile refuses in sheark_refuse_phone. */
  if (!facts) return 0;
  if (starts_with(facts->machine, "iPhone") || starts_with(facts->machine, "iPad"))
    return 1;
  if (facts->android) return 1;
  return 0;
}

int sheark_refuse_phone(const ShearkHostFacts *facts, FILE *err) {
  FILE *out = err ? err : stderr;
#if defined(__ANDROID__) || (defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE)
  (void)facts;
  fputs(SHEARK_PHONE_REFUSAL, out);
  return 1;
#else
  if (!facts || !sheark_facts_are_phone(facts)) return 0;
  fputs(SHEARK_PHONE_REFUSAL, out);
  return 1;
#endif
}
