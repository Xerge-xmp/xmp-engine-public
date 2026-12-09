/**
 * glibc_compat.c — Backward compatibility shim for xmpe
 *
 * When compiled on glibc 2.38+ (Ubuntu 24.04, Fedora 40+), the toolchain
 * silently redirects standard functions to newer GLIBC symbol versions:
 *
 *   strtol()  →  __isoc23_strtol@GLIBC_2.38   (C23 binary-literal support)
 *   fmod()    →  fmod@GLIBC_2.38              (ieee128 long double)
 *   hypot()   →  hypot@GLIBC_2.35             (ieee128 long double)
 *
 * Additionally, arc4random_buf() was added in GLIBC_2.36.
 *
 * The resulting binary then REQUIRES those GLIBC versions at runtime,
 * making it unloadable on older distros like Debian Bookworm (2.36),
 * Ubuntu 22.04 (2.35), or Fedora 37 (2.36).
 *
 * This shim provides local definitions that delegate to older GLIBC
 * versions (2.2.5 / 2.25), so no symbol newer than GLIBC_2.25 appears
 * in the dynamic symbol table.
 *
 * Target: max GLIBC requirement = 2.25 (Ubuntu 18.04+, Debian 10+)
 */
#ifdef __linux__

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

/* ═══════════════════════════════════════════════════════════════════════
 * 1. __isoc23_* string-to-integer functions  (GLIBC_2.38 → GLIBC_2.2.5)
 *
 * GCC 14+ with -std=c23/gnu23 (or glibc 2.38 headers) redirects
 * strtol/strtoul/etc. to __isoc23_ variants that accept 0b prefixes.
 * We delegate to the original GLIBC_2.2.5 versions.
 * ═══════════════════════════════════════════════════════════════════════ */

__asm__(".symver __compat_strtol,   strtol@GLIBC_2.2.5");
__asm__(".symver __compat_strtoul,  strtoul@GLIBC_2.2.5");
__asm__(".symver __compat_strtoll,  strtoll@GLIBC_2.2.5");
__asm__(".symver __compat_strtoull, strtoull@GLIBC_2.2.5");

long               __compat_strtol(const char *, char **, int);
unsigned long       __compat_strtoul(const char *, char **, int);
long long           __compat_strtoll(const char *, char **, int);
unsigned long long  __compat_strtoull(const char *, char **, int);

long __isoc23_strtol(const char *nptr, char **endptr, int base) {
    return __compat_strtol(nptr, endptr, base);
}

unsigned long __isoc23_strtoul(const char *nptr, char **endptr, int base) {
    return __compat_strtoul(nptr, endptr, base);
}

long long __isoc23_strtoll(const char *nptr, char **endptr, int base) {
    return __compat_strtoll(nptr, endptr, base);
}

unsigned long long __isoc23_strtoull(const char *nptr, char **endptr, int base) {
    return __compat_strtoull(nptr, endptr, base);
}

/* strtoumax — may be at GLIBC_2.2.5 or GLIBC_2.3.3 depending on arch;
 * safest to implement directly since uintmax_t == unsigned long long on x86_64 */
uintmax_t __isoc23_strtoumax(const char *nptr, char **endptr, int base) {
    return (uintmax_t)__compat_strtoull(nptr, endptr, base);
}


/* ═══════════════════════════════════════════════════════════════════════
 * 2. __isoc23_* scanf family  (GLIBC_2.38 → GLIBC_2.2.5)
 *
 * Same C23 redirect issue for sscanf, fscanf, vsscanf.
 * ═══════════════════════════════════════════════════════════════════════ */

__asm__(".symver __compat_sscanf,  sscanf@GLIBC_2.2.5");
__asm__(".symver __compat_fscanf,  fscanf@GLIBC_2.2.5");
__asm__(".symver __compat_vsscanf, vsscanf@GLIBC_2.2.5");

int __compat_sscanf(const char *, const char *, ...);
int __compat_fscanf(FILE *, const char *, ...);
int __compat_vsscanf(const char *, const char *, va_list);

/* For variadic functions we unpack the va_list and call the old version.
 * sscanf/fscanf are variadic so we forward via vsscanf/vfscanf. */

__asm__(".symver __compat_vfscanf, vfscanf@GLIBC_2.2.5");
int __compat_vfscanf(FILE *, const char *, va_list);

int __isoc23_vsscanf(const char *str, const char *fmt, va_list ap) {
    return __compat_vsscanf(str, fmt, ap);
}

int __isoc23_sscanf(const char *str, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int ret = __compat_vsscanf(str, fmt, ap);
    va_end(ap);
    return ret;
}

int __isoc23_fscanf(FILE *stream, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int ret = __compat_vfscanf(stream, fmt, ap);
    va_end(ap);
    return ret;
}


/* ═══════════════════════════════════════════════════════════════════════
 * 3. Math functions  (GLIBC_2.38/2.35 → GLIBC_2.2.5)
 *
 * fmod/fmodf got new default versions in GLIBC 2.38 (ieee128).
 * hypot/hypotf got new defaults in GLIBC 2.35.
 * We redirect to the original GLIBC_2.2.5 versions.
 * ═══════════════════════════════════════════════════════════════════════ */

__asm__(".symver __compat_fmod,   fmod@GLIBC_2.2.5");
__asm__(".symver __compat_fmodf,  fmodf@GLIBC_2.2.5");
__asm__(".symver __compat_hypot,  hypot@GLIBC_2.2.5");
__asm__(".symver __compat_hypotf, hypotf@GLIBC_2.2.5");

double __compat_fmod(double, double);
float  __compat_fmodf(float, float);
double __compat_hypot(double, double);
float  __compat_hypotf(float, float);

double fmod(double x, double y)   { return __compat_fmod(x, y); }
float  fmodf(float x, float y)    { return __compat_fmodf(x, y); }
double hypot(double x, double y)  { return __compat_hypot(x, y); }
float  hypotf(float x, float y)   { return __compat_hypotf(x, y); }


/* ═══════════════════════════════════════════════════════════════════════
 * 4. arc4random_buf  (GLIBC_2.36 → getrandom syscall)
 *
 * arc4random_buf() was added in GLIBC 2.36. We implement it using
 * the getrandom() syscall (Linux 3.17+), which is universally available
 * on any kernel that can run modern Electron.
 * ═══════════════════════════════════════════════════════════════════════ */

#include <sys/syscall.h>
#include <unistd.h>
#include <errno.h>

#ifndef SYS_getrandom
#define SYS_getrandom 318   /* x86_64 */
#endif

#ifndef GRND_NONBLOCK
#define GRND_NONBLOCK 0x0001
#endif

void arc4random_buf(void *buf, size_t n) {
    unsigned char *p = (unsigned char *)buf;
    while (n > 0) {
        long ret = syscall(SYS_getrandom, p, n, 0);
        if (ret > 0) {
            p += ret;
            n -= (size_t)ret;
        } else if (ret == -1 && errno == EINTR) {
            continue;  /* interrupted, retry */
        } else {
            /* Fallback: read from /dev/urandom */
            FILE *f = fopen("/dev/urandom", "rb");
            if (f) {
                size_t rd = fread(p, 1, n, f);
                fclose(f);
                p += rd;
                n -= rd;
            }
            break;  /* bail on persistent failure */
        }
    }
}

#endif /* __linux__ */
