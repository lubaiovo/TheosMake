// Production header tested against an independent label model and native EC.
#include "TheosSCEVFlatEqCache.h"
#include <array>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <thread>

using namespace theos_scev_flat_eqcache;
static std::atomic<unsigned> Failures{0};
static void check(bool Condition) {
  if (!Condition)
    Failures.fetch_add(1, std::memory_order_relaxed);
}
struct First { unsigned Value; };
struct Second { unsigned Value; unsigned Padding; };

template <class Cell, uint64_t Limit> static void localScenario(bool UseFlat) {
  constexpr unsigned N = 40;
  std::array<Cell, N> Values{};
  std::array<unsigned, N> Labels{};
  for (unsigned I = 0; I != N; ++I) Labels[I] = I;
  LocalEqCache<const Cell *, Limit> Cache(UseFlat);
  auto allPairs = [&] {
    for (unsigned A = 0; A != N; ++A)
      for (unsigned B = 0; B != N; ++B)
        check(Cache.isEquivalent(&Values[A], &Values[B]) == (Labels[A] == Labels[B]));
  };
  auto unite = [&](unsigned A, unsigned B) {
    unsigned Before = Labels[B], After = Labels[A];
    for (auto &L : Labels) if (L == Before) L = After;
    Cache.unionSets(&Values[A], &Values[B]);
    allPairs();
  };
  allPairs(); // Absent identities, absent distinct pairs, no insertion on query.
  // A real multi-element partition exists before capacity 8 is exhausted.
  unite(1, 0); unite(3, 2); unite(1, 3);
  for (unsigned I = 0; I != N; ++I) unite(I, I);
  for (unsigned I = 1; I != 10; ++I) unite(I, I - 1);
  // These cross the small-domain boundary after a nontrivial old partition.
  unite(33, 4); unite(35, 34); unite(10, 35); unite(33, 10);
  uint32_t Random = 0x71A385B1;
  auto next = [&] {
    Random ^= Random << 13; Random ^= Random >> 17; Random ^= Random << 5;
    return Random;
  };
  for (unsigned I = 0; I != 96; ++I) unite(next() % N, next() % N);
  // Per-invocation lifetime: the previous cache must not seed a fresh one.
  LocalEqCache<const Cell *, Limit> Fresh(UseFlat);
  for (unsigned A = 0; A != N; ++A)
    for (unsigned B = 0; B != N; ++B)
      check(Fresh.isEquivalent(&Values[A], &Values[B]) == (A == B));
}

template <uint64_t Limit> static void directScenario() {
  constexpr unsigned N = 20;
  std::array<First, N> Values{};
  FlatPartition<const First *, Limit> Flat;
  llvm::EquivalenceClasses<const First *> Native;
  unsigned Accepted = 0;
  for (unsigned I = 0; I != N; ++I) {
    const First *Leader = nullptr;
    bool Fits = Flat.tryUnion(&Values[I], &Values[I], Leader);
    check(Fits == (I < Limit));
    if (Fits) {
      ++Accepted;
      check(Leader == *Native.unionSets(&Values[I], &Values[I]));
    }
    for (unsigned A = 0; A != N; ++A)
      for (unsigned B = 0; B != N; ++B)
        check(Flat.isEquivalent(&Values[A], &Values[B]) == Native.isEquivalent(&Values[A], &Values[B]));
  }
  // At capacity, existing unions are still allowed and keep the left leader.
  for (unsigned I = 1; I < Accepted; ++I) {
    const First *Leader = nullptr;
    check(Flat.tryUnion(&Values[I], &Values[I-1], Leader));
    check(Leader == *Native.unionSets(&Values[I], &Values[I-1]));
  }
  llvm::EquivalenceClasses<const First *> Restored;
  Flat.rebuildNative(Restored);
  for (unsigned A = 0; A != N; ++A)
    for (unsigned B = 0; B != N; ++B)
      check(Restored.isEquivalent(&Values[A], &Values[B]) == Native.isEquivalent(&Values[A], &Values[B]));
  for (unsigned I = 0; I < Accepted; ++I)
    check(Restored.getLeaderValue(&Values[I]) == Native.getLeaderValue(&Values[I]));
}

static void scenario() {
  for (bool UseFlat : {false, true}) {
    localScenario<First, 0>(UseFlat);
    localScenario<First, 1>(UseFlat);
    localScenario<First, 8>(UseFlat);
    localScenario<Second, 40>(UseFlat);
    localScenario<Second, std::numeric_limits<uint32_t>::max()>(UseFlat);
  }
  directScenario<0>(); directScenario<1>(); directScenario<8>();
  directScenario<20>(); directScenario<std::numeric_limits<uint32_t>::max()>();
}

int main(int Argc, char **Argv) {
  if (Argc != 3 || (std::strcmp(Argv[1], "0") && std::strcmp(Argv[1], "1")))
    return 2;
  bool ExpectedEnabled = !std::strcmp(Argv[1], "1");
  check(enabled() == ExpectedEnabled);
  // Exercise the actual default constructor, separately from explicit modes.
  std::array<First, 2> Values{};
  LocalEqCache<const First *> Default;
  check(!Default.isEquivalent(&Values[0], &Values[1]));
  Default.unionSets(&Values[0], &Values[1]);
  check(Default.isEquivalent(&Values[0], &Values[1]));
  if (!std::strcmp(Argv[2], "threaded")) {
    std::thread A(scenario), B(scenario), C(scenario), D(scenario);
    A.join(); B.join(); C.join(); D.join();
  } else if (!std::strcmp(Argv[2], "serial")) scenario();
  else return 2;
  unsigned Count = Failures.load(std::memory_order_relaxed);
  if (Count) std::fprintf(stderr, "CPU EqCache unit failures: %u\n", Count);
  return Count ? 1 : 0;
}
