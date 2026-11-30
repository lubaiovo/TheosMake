// No headers or OS APIs: compile/run as Windows x64, compile as iOS arm64[e].
#define NO_OBF __attribute__((annotate("nofla nobcf nosub"), noinline))
#define NOINLINE __attribute__((noinline))
#define BODY \
  unsigned s = x ^ y; \
  for (unsigned i = 0; i < 9; ++i) { \
    switch ((x + i) % 5) { \
    case 0: s = (s + x) ^ (y - i); break; \
    case 1: s = (s & y) | (x + i); break; \
    case 2: if (s & 1) s -= x; else s += y; break; \
    case 3: s = (s ^ y) + (x | i); break; \
    default: s = (s | y) - (x & i); break; \
    } \
    if (s == 1234567u) return s ^ 0xdeadbeefu; \
  } \
  return (s + x) ^ (s - y);
NOINLINE unsigned work(unsigned x, unsigned y) { BODY }
NO_OBF unsigned reference(unsigned x, unsigned y) { BODY }
NO_OBF int main(void) {
  for (unsigned i = 0; i < 65536; ++i) {
    unsigned x = i * 2654435761u, y = (i + 31337u) * 2246822519u;
    if (work(x, y) != reference(x, y)) return 1;
  }
  if (work(0, 0) != reference(0, 0)) return 2;
  if (work(~0u, ~0u) != reference(~0u, ~0u)) return 3;
  return 0;
}
