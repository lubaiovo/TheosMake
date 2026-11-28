
// Appended only to child-owned complete ScalarEvolution TU copies.
extern "C" void TheosFixtureGroupByComplexity(
    llvm::SmallVectorImpl<const llvm::SCEV *> *Ops, llvm::LoopInfo *LI,
    llvm::DominatorTree *DT) {
  GroupByComplexity(*Ops, LI, *DT);
}
extern "C" unsigned TheosFixtureCacheMode() {
#ifdef THEOSMAKE_SCEV_FLAT_EQCACHE_H
  return theos_scev_flat_eqcache::enabled() ? 2 : 0;
#else
  return 0;
#endif
}
extern "C" bool TheosFixtureStatisticsEnabled() { return false; }
extern "C" bool TheosFixtureCacheSupportCompiled() {
#ifdef THEOSMAKE_SCEV_FLAT_EQCACHE_H
  return true;
#else
  return false;
#endif
}
