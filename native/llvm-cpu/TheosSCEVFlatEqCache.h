//===-- TheosSCEVFlatEqCache.h - Local CPU SCEV partition storage --*- C++ -*-===//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#ifndef THEOSMAKE_SCEV_FLAT_EQCACHE_H
#define THEOSMAKE_SCEV_FLAT_EQCACHE_H

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/EquivalenceClasses.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Support/Process.h"
#include <cstdint>
#include <limits>
#include <optional>

namespace theos_scev_flat_eqcache {

// Read once per compiler process. An unrecognized explicit value uses native
// storage. No per-query environment access, output, counters or global memo.
inline bool enabled() {
  static const bool Enabled = [] {
    auto Value = llvm::sys::Process::GetEnv("THEOSMAKE_SCEV_EQCACHE");
    return !Value || *Value == "cpu";
  }();
  return Enabled;
}

// The second template argument permits a small-capacity instance in a unit
// test. Production consumers always use the uint32_t domain limit.
template <class Ptr,
          uint64_t DomainLimit = std::numeric_limits<uint32_t>::max()>
class FlatPartition {
  static_assert(DomainLimit <= std::numeric_limits<uint32_t>::max());
  struct Node { Ptr Key; uint32_t Parent; };
  llvm::SmallDenseMap<Ptr, uint32_t, 16> Index;
  mutable llvm::SmallVector<Node, 16> Nodes;

  uint32_t root(uint32_t I) const {
    uint32_t R = I;
    while (Nodes[R].Parent != R)
      R = Nodes[R].Parent;
    while (I != R) {
      uint32_t Next = Nodes[I].Parent;
      Nodes[I].Parent = R;
      I = Next;
    }
    return R;
  }

  uint32_t ensure(Ptr P) {
    auto It = Index.find(P);
    if (It != Index.end())
      return It->second;
    uint32_t ID = static_cast<uint32_t>(Nodes.size());
    Nodes.push_back({P, ID});
    Index.try_emplace(P, ID);
    return ID;
  }

public:
  bool isEquivalent(Ptr A, Ptr B) const {
    if (A == B)
      return true;
    auto AI = Index.find(A);
    if (AI == Index.end())
      return false;
    uint32_t AID = AI->second;
    auto BI = Index.find(B);
    if (BI == Index.end())
      return false;
    return root(AID) == root(BI->second);
  }

  bool tryUnion(Ptr A, Ptr B, Ptr &Leader) {
    // Check before either insertion. Never narrow an out-of-range node index.
    if (DomainLimit < 2 || Nodes.size() > DomainLimit - 2) {
      uint64_t New = Index.count(A) ? 0 : 1;
      if (B != A && !Index.count(B))
        ++New;
      if (Nodes.size() > DomainLimit || New > DomainLimit - Nodes.size())
        return false;
    }
    // Only scalar indices survive growth of either container.
    uint32_t AID = ensure(A);
    uint32_t BID = ensure(B);
    uint32_t LA = root(AID), LB = root(BID);
    if (LA != LB)
      Nodes[LB].Parent = LA; // Preserve native unionSets' left-root leader.
    Leader = Nodes[LA].Key;
    return true;
  }

  void rebuildNative(llvm::EquivalenceClasses<Ptr> &Native) const {
    for (uint64_t I = 0; I != Nodes.size(); ++I)
      Native.unionSets(Nodes[root(static_cast<uint32_t>(I))].Key, Nodes[I].Key);
  }
};

// Only the two operations consumed by GroupByComplexity are provided. Both
// representations are local to one invocation; original comparison, union
// order, stable_sort and identity grouping remain in ScalarEvolution.cpp.
template <class Ptr,
          uint64_t DomainLimit = std::numeric_limits<uint32_t>::max()>
class LocalEqCache {
  std::optional<llvm::EquivalenceClasses<Ptr>> Native;
  std::optional<FlatPartition<Ptr, DomainLimit>> Flat;

public:
  explicit LocalEqCache(bool UseFlat = enabled()) {
    if (UseFlat)
      Flat.emplace();
    else
      Native.emplace();
  }
  LocalEqCache(const LocalEqCache &) = delete;
  LocalEqCache &operator=(const LocalEqCache &) = delete;
  LocalEqCache(LocalEqCache &&) = delete;
  LocalEqCache &operator=(LocalEqCache &&) = delete;

  bool isEquivalent(Ptr A, Ptr B) const {
    return Native ? Native->isEquivalent(A, B) : Flat->isEquivalent(A, B);
  }

  void unionSets(Ptr A, Ptr B) {
    if (Native) {
      Native->unionSets(A, B);
      return;
    }
    Ptr Leader = nullptr;
    if (Flat->tryUnion(A, B, Leader))
      return;
    // Preserve the entire existing partition before this original union, then
    // use native storage for the rest of this cache's lifetime. This walks
    // stored cache entries only. Allocation failure retains LLVM's OOM policy.
    Native.emplace();
    Flat->rebuildNative(*Native);
    Native->unionSets(A, B);
  }
};

} // namespace theos_scev_flat_eqcache
#endif
