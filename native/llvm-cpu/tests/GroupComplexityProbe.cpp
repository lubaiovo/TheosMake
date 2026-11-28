// Calls the original complete static routine through a TU-local appended wrapper.
// No sorting implementation or equivalence-class algorithm is recreated here.
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/TargetLibraryInfo.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Verifier.h"
#include "llvm/IRReader/IRReader.h"
#include "llvm/Support/JSON.h"
#include "llvm/Support/SourceMgr.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/TargetParser/Triple.h"
#include <algorithm>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

using namespace llvm;
extern "C" void TheosFixtureGroupByComplexity(
    SmallVectorImpl<const SCEV *> *, LoopInfo *, DominatorTree *);
extern "C" unsigned TheosFixtureCacheMode();
extern "C" bool TheosFixtureStatisticsEnabled();
extern "C" bool TheosFixtureCacheSupportCompiled();

static bool ensure(bool OK, const std::string &Why) {
  if (!OK) errs() << "fixture failure: " << Why << '\n';
  return OK;
}
static json::Array ids(const std::vector<unsigned> &V) {
  json::Array A;
  for (unsigned I : V) A.push_back(I);
  return A;
}
struct Probe {
  LoopInfo &LI;
  DominatorTree &DT;
  std::vector<const SCEV *> Roots;
  DenseMap<const SCEV *, unsigned> Index;
  std::map<std::string, unsigned> Named;
  json::Array RootInfo, Cases;
  json::Object Aliases;
  bool Good = true;
  unsigned Passed = 0;
  Probe(LoopInfo &L, DominatorTree &D) : LI(L), DT(D) {}

  unsigned add(const std::string &Name, const SCEV *S) {
    auto Found = Index.find(S);
    unsigned I;
    if (Found != Index.end()) I = Found->second;
    else {
      I = unsigned(Roots.size()); Roots.push_back(S); Index[S] = I;
      std::string Printed;
      raw_string_ostream OS(Printed); S->print(OS);
      RootInfo.push_back(json::Object{{"id", I}, {"firstLabel", std::string(Name)},
          {"scevKind", unsigned(S->getSCEVType())}, {"scev", std::string(OS.str())}});
    }
    Named[Name] = I;
    Aliases[Name] = I;
    return I;
  }
  std::vector<unsigned> named(std::initializer_list<const char *> Names) {
    std::vector<unsigned> V;
    for (const char *N : Names) V.push_back(Named.at(N));
    return V;
  }
  std::vector<unsigned> check(const std::string &Name, const std::vector<unsigned> &Input,
                              const std::vector<unsigned> *Expected = nullptr) {
    SmallVector<const SCEV *, 80> Ops;
    for (unsigned I : Input) Ops.push_back(Roots.at(I));
    TheosFixtureGroupByComplexity(&Ops, &LI, &DT);
    std::vector<unsigned> Output;
    for (const SCEV *S : Ops) {
      auto Found = Index.find(S);
      if (Found == Index.end()) { Good = ensure(false, "routine invented a root"); return {}; }
      Output.push_back(Found->second);
    }
    auto Before = Input, After = Output;
    std::sort(Before.begin(), Before.end()); std::sort(After.begin(), After.end());
    bool OK = Before == After;
    std::vector<bool> Closed(Roots.size(), false);
    for (unsigned I = 0; I < Output.size(); ++I) {
      if (I && Output[I] != Output[I-1]) Closed[Output[I-1]] = true;
      if (Closed[Output[I]]) OK = false;
      if (I && Roots[Output[I-1]]->getSCEVType() > Roots[Output[I]]->getSCEVType()) OK = false;
    }
    if (Expected && Output != *Expected) OK = false;
    Cases.push_back(json::Object{{"case", std::string(Name)}, {"size", Input.size()},
        {"inputRootIds", ids(Input)}, {"finalRootIds", ids(Output)},
        {"multisetPreserved", Before == After}, {"identityDuplicatesConsecutive", OK},
        {"explicitExpectedChecked", Expected != nullptr}, {"passed", OK}});
    if (OK) ++Passed;
    else Good = ensure(false, Name);
    return Output;
  }
};

int main(int Argc, char **Argv) {
  if (Argc != 3) { errs() << "usage: group-probe INPUT.ll OUTPUT.json\n"; return 2; }
  LLVMContext C; SMDiagnostic D;
  auto M = parseIRFile(Argv[1], D, C);
  if (!M) { D.print(Argv[0], errs()); return 1; }
  if (verifyModule(*M, &errs())) return 1;
  Function *F = M->getFunction("group_fixture");
  if (!ensure(F && F->arg_size() == 6, "real function missing")) return 1;
  DominatorTree DT(*F); LoopInfo LI(DT);
  std::map<std::string, BasicBlock *> Blocks;
  std::map<std::string, Instruction *> Insts;
  for (BasicBlock &BB : *F) {
    Blocks[BB.getName().str()] = &BB;
    for (Instruction &I : BB) if (I.hasName()) Insts[I.getName().str()] = &I;
  }
  Loop *Outer = LI.getLoopFor(Blocks.at("outer.header"));
  Loop *Inner = LI.getLoopFor(Blocks.at("inner.header"));
  Loop *Second = LI.getLoopFor(Blocks.at("second.header"));
  if (!ensure(Outer && Inner && Second && Outer != Inner && Inner != Second && Outer != Second
      && Inner->getParentLoop() == Outer && LI.getLoopDepth(Outer->getHeader()) == 1
      && LI.getLoopDepth(Inner->getHeader()) == 2 && LI.getLoopDepth(Second->getHeader()) == 1
      && DT.dominates(Outer->getHeader(), Inner->getHeader())
      && DT.dominates(Inner->getHeader(), Second->getHeader()), "real loop/dominance contract")) return 1;
  TargetLibraryInfoImpl TLII(Triple(M->getTargetTriple())); TargetLibraryInfo TLI(TLII);
  AssumptionCache AC(*F); ScalarEvolution SE(*F, TLI, AC, DT, LI);
  auto *I8 = Type::getInt8Ty(C), *I32 = Type::getInt32Ty(C), *I64 = Type::getInt64Ty(C);
  Probe P(LI, DT);
  const SCEV *Zero = SE.getConstant(I64, 0), *One = SE.getConstant(I64, 1);
  P.add("c64.0", Zero); P.add("c64.1", One);
  P.add("c64.7", SE.getConstant(I64, 7)); P.add("c64.42", SE.getConstant(I64, 42));
  P.add("c32.0", SE.getConstant(I32, 0)); P.add("c32.7", SE.getConstant(I32, 7));
  P.add("c8.7", SE.getConstant(I8, 7));
  for (unsigned I = 0; I < F->arg_size(); ++I) P.add("arg." + F->getArg(I)->getName().str(), SE.getSCEV(F->getArg(I)));
  for (const char *N : {"ua0", "ub0", "uc0", "ua1", "ub1", "uc1", "ua2", "ub2", "uc2", "ua3", "ub3", "uc3", "uo", "ui", "us"}) {
    const SCEV *S = SE.getSCEV(Insts.at(N));
    if (!ensure(isa<SCEVUnknown>(S), "call result must remain a real SCEVUnknown")) return 1;
    P.add(N, S);
  }
  const SCEV *A = SE.getSCEV(F->getArg(0)), *B = SE.getSCEV(F->getArg(1)), *X = SE.getSCEV(F->getArg(2));
  P.add("add.ab", SE.getAddExpr(A, B)); P.add("add.ax", SE.getAddExpr(A, X));
  P.add("mul.ab", SE.getMulExpr(A, B)); P.add("mul.ax", SE.getMulExpr(A, X));
  P.add("udiv.ab", SE.getUDivExpr(A, B)); P.add("udiv.ax", SE.getUDivExpr(A, X));
  P.add("zext.n", SE.getZeroExtendExpr(SE.getSCEV(F->getArg(3)), I64));
  P.add("sext.n", SE.getSignExtendExpr(SE.getSCEV(F->getArg(3)), I64));
  P.add("trunc.a", SE.getTruncateExpr(A, I32));
  P.add("umax.ab", SE.getUMaxExpr(A, B)); P.add("umin.ab", SE.getUMinExpr(A, B));
  P.add("smax.ab", SE.getSMaxExpr(A, B)); P.add("smin.ab", SE.getSMinExpr(A, B));
  P.add("ar.outer", SE.getAddRecExpr(Zero, One, Outer, SCEV::FlagAnyWrap));
  P.add("ar.inner", SE.getAddRecExpr(Zero, One, Inner, SCEV::FlagAnyWrap));
  P.add("ar.second", SE.getAddRecExpr(Zero, One, Second, SCEV::FlagAnyWrap));
  P.add("ar.outer.step7", SE.getAddRecExpr(Zero, SE.getConstant(I64, 7), Outer, SCEV::FlagAnyWrap));
  P.add("actual.outer.iv", SE.getSCEV(Insts.at("outer.iv")));
  P.add("actual.inner.iv", SE.getSCEV(Insts.at("inner.iv")));
  P.add("actual.second.iv", SE.getSCEV(Insts.at("second.iv")));
  // Nonconstant, provably nonzero divisor preserves a deep real SCEV chain.
  const SCEV *Divisor = SE.getUMaxExpr(X, One);
  const SCEV *DA = SE.getSCEV(Insts.at("ua0")), *DB = SE.getSCEV(Insts.at("ub0"));
  for (unsigned I = 1; I <= 40; ++I) {
    const SCEV *BeforeA = DA, *BeforeB = DB;
    DA = SE.getUDivExpr(DA, Divisor); DB = SE.getUDivExpr(DB, Divisor);
    if (!ensure(isa<SCEVUDivExpr>(DA) && isa<SCEVUDivExpr>(DB)
        && cast<SCEVUDivExpr>(DA)->getLHS() == BeforeA
        && cast<SCEVUDivExpr>(DB)->getLHS() == BeforeB
        && cast<SCEVUDivExpr>(DA)->getRHS() == Divisor
        && cast<SCEVUDivExpr>(DB)->getRHS() == Divisor,
        "two actual 40-level SCEV chains must remain unfolded")) return 1;
    P.add("deep.a." + std::to_string(I), DA); P.add("deep.b." + std::to_string(I), DB);
  }
  P.check("size0", {});
  P.check("size1", P.named({"ua3"}));
  P.check("size2-constant-reverse", P.named({"c64.42", "c64.1"}));
  P.check("size2-identical", P.named({"ua3", "ua3"}));
  P.check("size2-distinct-equal-complexity", P.named({"ua3", "ub3"}));
  P.check("size2-deep-scev-depth-limit", P.named({"deep.a.40", "deep.b.40"}));
  auto SwapExpected = P.named({"ua3", "ua3", "uc3", "ub3"});
  P.check("identity-swap-ABCA", P.named({"ua3", "ub3", "uc3", "ua3"}), &SwapExpected);
  P.check("constant-types-and-widths", P.named({"c64.42", "c8.7", "c64.0", "c32.7", "c64.7", "c32.0", "c64.1"}));
  P.check("arguments-and-pointer-types", P.named({"arg.q", "arg.n", "arg.c", "arg.p", "arg.a", "arg.b", "arg.a"}));
  P.check("unknown-instruction-depth-limit", P.named({"ua3", "ub3", "uc3", "ua3", "ub2", "ua2", "uc3"}));
  P.check("unknown-loop-depth", P.named({"ui", "us", "uo", "ua0", "ui", "ub0"}));
  P.check("addrec-dominance", P.named({"ar.outer", "ar.inner", "ar.second", "ar.outer.step7", "ar.inner", "ar.outer"}));
  P.check("deep-scev-depth-limit", P.named({"deep.a.40", "deep.b.40", "deep.a.40", "deep.b.39", "deep.a.39", "deep.b.40"}));
  P.check("nary-casts-udiv", P.named({"mul.ax", "add.ab", "zext.n", "trunc.a", "sext.n", "udiv.ab", "add.ax", "mul.ab", "udiv.ax", "umin.ab", "umax.ab", "smin.ab", "smax.ab"}));
  std::vector<unsigned> Sizes;
  for (unsigned N = 3; N <= 32; ++N) Sizes.push_back(N);
  Sizes.push_back(33); Sizes.push_back(65);
  uint32_t Random = 0x4D595DF4U;
  for (unsigned N : Sizes) {
    std::vector<unsigned> Mixed;
    for (unsigned I = 0; I < N; ++I) Mixed.push_back((I * 17U + I / 3U + 7U) % unsigned(P.Roots.size()));
    // Always include repeated identity nodes for vectors large enough.
    if (N >= 4) { Mixed[0] = P.Named.at("ua3"); Mixed[1] = P.Named.at("ub3"); Mixed[2] = P.Named.at("uc3"); Mixed[N-1] = Mixed[0]; }
    auto Sorted = P.check("mixed-size" + std::to_string(N), Mixed);
    P.check("sorted-size" + std::to_string(N), Sorted, &Sorted);
    auto Reverse = Sorted; std::reverse(Reverse.begin(), Reverse.end());
    P.check("reverse-size" + std::to_string(N), Reverse);
    auto Shuffled = Mixed;
    for (unsigned I = N - 1; I; --I) {
      Random ^= Random << 13; Random ^= Random >> 17; Random ^= Random << 5;
      std::swap(Shuffled[I], Shuffled[Random % (I + 1)]);
    }
    P.check("fixed-seed-random-size" + std::to_string(N), Shuffled);
  }
  if (!P.Good) return 1;
  json::Object Report{{"schema", 1}, {"status", "passed"},
      {"realIRVerified", true}, {"realDominatorTreeAndLoopInfo", true},
      {"threeRealDominanceOrderedLoops", true}, {"rootCount", P.Roots.size()},
      {"twoActualUnfoldedUDivChainsDepth", 40},
      {"fixedRandomInitialSeed", uint64_t(0x4D595DF4U)},
      {"completeOriginalStaticRoutineInvoked", true},
      {"noOptimizerOrCodeGenerationPassRun", true},
      {"cacheMode", TheosFixtureCacheMode()},
      {"statisticsEnabled", TheosFixtureStatisticsEnabled()},
      {"cacheSupportCompiled", TheosFixtureCacheSupportCompiled()},
      {"casesPassed", P.Passed}, {"caseCount", P.Cases.size()},
      {"roots", std::move(P.RootInfo)}, {"labelsToCanonicalRootId", std::move(P.Aliases)},
      {"cases", std::move(P.Cases)}};
  std::error_code EC; raw_fd_ostream Out(Argv[2], EC);
  if (EC) { errs() << EC.message() << '\n'; return 1; }
  Out << formatv("{0:2}\n", json::Value(std::move(Report)));
  return 0;
}
