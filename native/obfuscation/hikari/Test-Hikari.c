/* Native semantic regression: compile with MSVC SDK headers and runtime. */
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static volatile LONG gate;
static volatile LONG failures;
static const char *global_table[] = {"GLOBAL_INITIALIZER_MUST_STAY_VALID"};
static const char ordinary_0[] = "HIKARI_THREAD_SAFE_STATIC_STRING_0";
static const char ordinary_1[] = "HIKARI_THREAD_SAFE_STATIC_STRING_1";

__declspec(noinline) const char *phrase(unsigned x) {
  return x & 1 ? ordinary_1 : ordinary_0;
}

__declspec(noinline) int calculate(int x, int y) {
  int value = x ^ y;
  for (int i = 0; i < 11; ++i) {
    if (value & 1) value = (value * 3 + i) & 0x7fff;
    else value = (value + x - i) & 0x7fff;
  }
  switch (value % 5) {
  case 0: return value + 31;
  case 1: return value ^ 0x315;
  case 2: return value - 7;
  case 3: return value + 82;
  default: return value;
  }
}

typedef struct { uint64_t a, b, c, d, e; } Large;
__declspec(noinline) Large aggregate(Large x, unsigned y) {
  x.a += y; x.b ^= y; x.c -= y; x.d *= y; x.e += 19;
  return x;
}

__attribute__((annotate("nohikari")))
__declspec(noinline) const char *optout(void) {
  return "HIKARI_NO_OBFUSCATION_ANNOTATION";
}

static DWORD WINAPI worker(LPVOID input) {
  unsigned n = (unsigned)(uintptr_t)input;
  while (!InterlockedCompareExchange(&gate, 0, 0)) YieldProcessor();
  for (unsigned i = 0; i < 20000; ++i) {
    const char *p = phrase(n + i);
    if (strlen(p) != 34 || p[33] != ((n + i) & 1 ? '1' : '0') ||
        p != phrase(n + i)) InterlockedIncrement(&failures);
  }
  return 0;
}

int main(void) {
  HANDLE threads[16];
  for (unsigned i = 0; i < 16; ++i) {
    threads[i] = CreateThread(NULL, 0, worker, (LPVOID)(uintptr_t)i, 0, NULL);
    if (!threads[i]) return 2;
  }
  InterlockedExchange(&gate, 1);
  if (WaitForMultipleObjects(16, threads, TRUE, INFINITE) != WAIT_OBJECT_0) return 3;
  for (unsigned i = 0; i < 16; ++i) CloseHandle(threads[i]);
  Large x = {1,2,3,4,5};
  Large y = aggregate(x, 5);
  if (y.a != 6 || y.b != 7 || y.c != (uint64_t)-2 || y.d != 20 || y.e != 24)
    ++failures;
  if (strcmp(global_table[0], "GLOBAL_INITIALIZER_MUST_STAY_VALID") ||
      strcmp(optout(), "HIKARI_NO_OBFUSCATION_ANNOTATION")) ++failures;
  uint64_t checksum = 0;
  for (int a = -100; a < 100; ++a)
    for (int b = -11; b < 11; ++b) checksum += calculate(a, b);
  printf("failures=%ld checksum=%llu\n", failures, (unsigned long long)checksum);
  return failures ? 1 : 0;
}
