//===- TheosOLLVM.cpp - native LLVM 19 OLLVM-derived transforms ------------===//
// Derived from the algorithms in Obfuscator-LLVM (llvm-4.0), commit
// 42f732c274e7cf9d7ddf2097bfc181de7587147e: Flattening.cpp,
// BogusControlFlow.cpp, Substitution.cpp and Utils.cpp.
// Copyright (c) 2014 HEIG-VD. University of Illinois/NCSA Open Source License.
// See LICENSE-OBFUSCATOR.TXT and LLVM-LICENSE.TXT for the full notices.
// LLVM 19/new-PM adaptation and conservative CFG/SSA handling: TheosMake, 2026.
// This is an adapted implementation, not a byte-for-byte upstream build.
//===----------------------------------------------------------------------===//
#include "TheosOLLVM.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/NoFolder.h"
#include "llvm/IR/Verifier.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/Transforms/Utils/ValueMapper.h"
#include <random>
#include <set>
#include <string>
using namespace llvm;
namespace {
cl::opt<bool> EnableFla("fla", cl::desc("OLLVM control-flow flattening"), cl::init(false));
cl::opt<bool> EnableBcf("bcf", cl::desc("OLLVM bogus control flow"), cl::init(false));
cl::opt<bool> EnableSub("sub", cl::desc("OLLVM integer instruction substitution"), cl::init(false));
cl::opt<unsigned> BcfProbability("bcf_prob", cl::desc("OLLVM bogus-block probability (1..100)"), cl::init(30));
cl::opt<unsigned> BcfLoops("bcf_loop", cl::desc("OLLVM bogus-control-flow rounds (1..8)"), cl::init(1));
cl::opt<unsigned> SubLoops("sub_loop", cl::desc("OLLVM substitution rounds (1..8)"), cl::init(1));
cl::opt<unsigned> Seed("ollvm-seed", cl::desc("Reproducible OLLVM seed; not cryptographic"), cl::init(0x7468656f));
cl::opt<bool> Verbose("ollvm-report", cl::desc("Report actual OLLVM transformations"), cl::init(false));
cl::opt<bool> Verify("ollvm-verify", cl::desc("Verify IR after each OLLVM transformation"), cl::init(true));

std::string annotations(const Function &F) {
  std::string Result;
  auto *GA = F.getParent()->getNamedGlobal("llvm.global.annotations");
  if (!GA || !GA->hasInitializer()) return Result;
  auto *CA = dyn_cast<ConstantArray>(GA->getInitializer());
  if (!CA) return Result;
  for (const Use &U : CA->operands()) {
    auto *CS = dyn_cast<ConstantStruct>(U.get());
    if (!CS || CS->getNumOperands() < 2 || CS->getOperand(0)->stripPointerCasts() != &F) continue;
    auto *GV = dyn_cast<GlobalVariable>(CS->getOperand(1)->stripPointerCasts());
    if (!GV || !GV->hasInitializer()) continue;
    if (auto *Text = dyn_cast<ConstantDataArray>(GV->getInitializer()))
      if (Text->isCString()) { Result += Text->getAsCString().lower(); Result += ' '; }
  }
  return Result;
}
bool selected(const Function &F, StringRef Annotation, StringRef Kind, bool Flag) {
  SmallVector<StringRef, 8> Words;
  Annotation.split(Words, ' ', -1, false);
  std::string No = (Twine("no") + Kind).str();
  if (llvm::is_contained(Words, StringRef(No))) return false;
  return Flag || llvm::is_contained(Words, Kind);
}
const char *ineligibleReason(Function &F) {
  if (F.isDeclaration() || F.hasAvailableExternallyLinkage()) return "declaration or available_externally";
  if (F.hasFnAttribute(Attribute::Naked)) return "naked function";
  for (BasicBlock &BB : F) {
    if (BB.isEHPad()) return "exception handling pad";
    if (BB.hasAddressTaken()) return "address-taken basic block";
    Instruction *T = BB.getTerminator();
    if (!isa<BranchInst>(T) && !isa<ReturnInst>(T) && !isa<SwitchInst>(T) && !isa<UnreachableInst>(T)) return "exception or indirect control flow";
    for (Instruction &I : BB) {
      if (I.getType()->isTokenTy()) return "token-valued instruction";
      if (auto *AI = dyn_cast<AllocaInst>(&I))
        if (!AI->isStaticAlloca()) return "dynamic or non-entry alloca";
      if (auto *CI = dyn_cast<CallBase>(&I))
        if (CI->isConvergent() || CI->cannotDuplicate() || CI->hasFnAttr(Attribute::ReturnsTwice) || CI->isMustTailCall()) return "convergent, noduplicate, returns_twice, or musttail call";
    }
  }
  return nullptr;
}
void verify(Function &F, StringRef Pass) {
  if (Verify && verifyFunction(F, &errs()))
    report_fatal_error(Twine("OLLVM ") + Pass + " produced invalid IR in " + F.getName());
}
// Demote PHIs and all values used outside their defining block before changing
// edges. LLVM19 uses iterator insertion points; no private Function APIs.
void demoteEscapingValues(Function &F) {
  Instruction *Point = &*F.getEntryBlock().getFirstInsertionPt();
  SmallVector<PHINode *, 32> Phis;
  for (BasicBlock &BB : F)
    for (PHINode &PN : BB.phis()) Phis.push_back(&PN);
  for (PHINode *PN : Phis) DemotePHIToStack(PN, Point->getIterator());
  SmallVector<Instruction *, 64> Values;
  for (Instruction &I : instructions(F)) {
    if (I.getType()->isVoidTy() || isa<AllocaInst>(I) || I.isTerminator()) continue;
    for (User *U : I.users()) {
      if (auto *UseI = dyn_cast<Instruction>(U))
        if (UseI->getParent() != I.getParent()) { Values.push_back(&I); break; }
    }
  }
  for (Instruction *I : Values) DemoteRegToStack(*I, false, Point->getIterator());
}
bool flatten(Function &F, std::mt19937 &Rng) {
  if (F.size() < 2 || ineligibleReason(F)) return false;
  demoteEscapingValues(F);
  BasicBlock &Entry = F.getEntryBlock();
  auto Split = Entry.begin();
  while (isa<AllocaInst>(*Split) || isa<DbgInfoIntrinsic>(*Split)) ++Split;
  BasicBlock *First = Entry.splitBasicBlock(Split, "ollvm.first");
  SmallVector<BasicBlock *, 32> Cases;
  for (BasicBlock &BB : F) if (&BB != &Entry) Cases.push_back(&BB);
  auto &Ctx = F.getContext();
  auto *I32 = Type::getInt32Ty(Ctx);
  DenseMap<BasicBlock *, ConstantInt *> IDs;
  std::set<uint32_t> Used;
  for (BasicBlock *BB : Cases) {
    uint32_t ID;
    do { ID = Rng(); } while (!Used.insert(ID).second);
    IDs[BB] = ConstantInt::get(I32, ID);
  }
  BasicBlock *Dispatch = BasicBlock::Create(Ctx, "ollvm.dispatch", &F);
  BasicBlock *Invalid = BasicBlock::Create(Ctx, "ollvm.invalid", &F);
  new UnreachableInst(Ctx, Invalid);
  IRBuilder<NoFolder> EB(Entry.getTerminator());
  auto *State = EB.CreateAlloca(I32, nullptr, "ollvm.state");
  EB.CreateStore(IDs[First], State, true);
  Entry.getTerminator()->eraseFromParent();
  BranchInst::Create(Dispatch, &Entry);
  IRBuilder<NoFolder> DB(Dispatch);
  Value *Current = DB.CreateLoad(I32, State, true, "ollvm.current");
  auto *SW = DB.CreateSwitch(Current, Invalid, Cases.size());
  for (BasicBlock *BB : Cases) SW->addCase(IDs[BB], BB);
  for (BasicBlock *BB : Cases) {
    Instruction *T = BB->getTerminator();
    Value *Next = nullptr;
    IRBuilder<NoFolder> B(T);
    if (auto *BR = dyn_cast<BranchInst>(T)) {
      Next = IDs[BR->getSuccessor(0)];
      if (BR->isConditional()) Next = B.CreateSelect(BR->getCondition(), Next, IDs[BR->getSuccessor(1)], "ollvm.next");
    } else if (auto *SI = dyn_cast<SwitchInst>(T)) {
      Next = IDs[SI->getDefaultDest()];
      for (auto &Case : SI->cases())
        Next = B.CreateSelect(B.CreateICmpEQ(SI->getCondition(), Case.getCaseValue()), IDs[Case.getCaseSuccessor()], Next, "ollvm.next");
    } else continue;
    B.CreateStore(Next, State, true);
    B.CreateBr(Dispatch);
    T->eraseFromParent();
  }
  verify(F, "fla");
  return true;
}
unsigned substitute(Function &F, std::mt19937 &Rng) {
  unsigned Count = 0;
  for (unsigned Round = 0; Round < SubLoops; ++Round) {
    SmallVector<BinaryOperator *, 64> Work;
    for (Instruction &I : instructions(F))
      if (auto *BO = dyn_cast<BinaryOperator>(&I))
        if (BO->getType()->isIntegerTy()) Work.push_back(BO);
    for (BinaryOperator *BO : Work) {
      auto *Ty = cast<IntegerType>(BO->getType());
      IRBuilder<NoFolder> B(BO);
      B.SetCurrentDebugLocation(BO->getDebugLoc());
      Value *A = BO->getOperand(0), *C = BO->getOperand(1), *V = nullptr;
      Value *R = ConstantInt::get(Ty, Rng());
      switch (BO->getOpcode()) {
      case Instruction::Add:
        V = (Rng() & 1) ? B.CreateSub(A, B.CreateNeg(C)) : B.CreateSub(B.CreateAdd(B.CreateAdd(A, R), C), R); break;
      case Instruction::Sub: V = B.CreateAdd(A, B.CreateNeg(C)); break;
      case Instruction::And: V = B.CreateNot(B.CreateOr(B.CreateNot(A), B.CreateNot(C))); break;
      case Instruction::Or: V = B.CreateOr(B.CreateXor(A, C), B.CreateAnd(A, C)); break;
      case Instruction::Xor: V = B.CreateOr(B.CreateAnd(A, B.CreateNot(C)), B.CreateAnd(B.CreateNot(A), C)); break;
      default: break;
      }
      if (!V) continue;
      // No nowrap/exact flags are copied: inserted arithmetic uses modular
      // semantics, while preserving defined executions of the original IR.
      BO->replaceAllUsesWith(V);
      BO->eraseFromParent();
      ++Count;
    }
  }
  if (Count) verify(F, "sub");
  return Count;
}
unsigned bogus(Function &F, std::mt19937 &Rng) {
  if (ineligibleReason(F)) return 0;
  unsigned Count = 0;
  for (unsigned Round = 0; Round < BcfLoops; ++Round) {
    SmallVector<BasicBlock *, 32> Work;
    for (BasicBlock &BB : F) if (!BB.getName().starts_with("ollvm.")) Work.push_back(&BB);
    for (BasicBlock *BB : Work) {
      if (Rng() % 100 >= BcfProbability) continue;
      auto Split = BB->getFirstInsertionPt();
      while (Split != BB->end() && (isa<AllocaInst>(*Split) || isa<DbgInfoIntrinsic>(*Split))) ++Split;
      if (Split == BB->end() || Split->isTerminator()) continue;
      BasicBlock *Body = BB->splitBasicBlock(Split, "ollvm.real");
      BasicBlock *Tail = Body->splitBasicBlock(Body->getTerminator()->getIterator(), "ollvm.tail");
      // Demote before cloning so real and bogus copies write the same slots.
      // Tail only holds the original terminator and its operand reloads.
      demoteEscapingValues(F);
      ValueToValueMapTy Map;
      BasicBlock *Fake = CloneBasicBlock(Body, Map, ".ollvm.bogus", &F);
      for (Instruction &I : *Fake) RemapInstruction(&I, Map, RF_NoModuleLevelChanges | RF_IgnoreMissingLocals);
      (void)Tail;
      auto *I32 = Type::getInt32Ty(F.getContext());
      // An altered clone must differ observably at machine-IR level; otherwise
      // branch folding merges the two copies after the last LLVM IR pass.
      // This write is never executed because the predicate below is true.
      auto *Sink = new GlobalVariable(*F.getParent(), I32, false, GlobalValue::PrivateLinkage,
                                     ConstantInt::get(I32, 0), "ollvm.bogus.sink");
      IRBuilder<NoFolder> Junk(Fake->getTerminator());
      Junk.CreateStore(ConstantInt::get(I32, Rng()), Sink, true);
      auto *X = new GlobalVariable(*F.getParent(), I32, false, GlobalValue::PrivateLinkage,
                                  ConstantInt::get(I32, Rng()), "ollvm.opaque.x");
      IRBuilder<NoFolder> B(BB->getTerminator());
      // x * (x - 1) is even in modulo 2^32 arithmetic for every input.
      // One volatile read prevents optimizer constant propagation without
      // making a race-sensitive predicate from two independent reads.
      Value *XV = B.CreateLoad(I32, X, true, "ollvm.x");
      Value *Even = B.CreateAnd(B.CreateMul(XV, B.CreateSub(XV, B.getInt32(1))), B.getInt32(1));
      Value *Predicate = B.CreateICmpEQ(Even, B.getInt32(0));
      B.CreateCondBr(Predicate, Body, Fake);
      BB->getTerminator()->eraseFromParent();
      ++Count;
    }
  }
  if (Count) verify(F, "bcf");
  return Count;
}
struct TheosOLLVMPass : PassInfoMixin<TheosOLLVMPass> {
  PreservedAnalyses run(Module &M, ModuleAnalysisManager &) {
    if (BcfProbability < 1 || BcfProbability > 100 || BcfLoops < 1 || BcfLoops > 8 || SubLoops < 1 || SubLoops > 8)
      report_fatal_error("OLLVM: bcf_prob must be 1..100; bcf_loop and sub_loop must be 1..8");
    unsigned FlaCount = 0, BcfCount = 0, SubCount = 0, Skipped = 0;
    for (Function &F : M) {
      if (F.isDeclaration() || F.hasAvailableExternallyLinkage()) continue;
      // A stable per-function seed keeps worker scheduling from changing IR.
      uint32_t S = Seed;
      for (char C : F.getName()) S = (S ^ uint8_t(C)) * 16777619U;
      std::mt19937 Rng(S);
      std::string Anno = annotations(F);
      bool DoBcf = selected(F, Anno, "bcf", EnableBcf);
      bool DoFla = selected(F, Anno, "fla", EnableFla);
      const char *Reason = (DoBcf || DoFla) ? ineligibleReason(F) : nullptr;
      if (Reason) {
        ++Skipped;
        if (Verbose) errs() << "[TheosMake OLLVM] skip CFG " << F.getName() << ": " << Reason << "\n";
      }
      if (DoBcf && !Reason) BcfCount += bogus(F, Rng);
      if (DoFla && !Reason) FlaCount += flatten(F, Rng);
      if (selected(F, Anno, "sub", EnableSub)) SubCount += substitute(F, Rng);
    }
    if (BcfCount) {
      // Optimizer-last receives inferred memory(none)/nosync attributes.
      // BCF introduces private volatile globals, so invalidate those summaries
      // throughout the definition/caller graph, including call-site copies.
      // This conservative module-wide invalidation also handles recursion.
      for (Function &F : M) {
        if (!F.isDeclaration()) {
          F.removeFnAttr(Attribute::Memory);
          F.removeFnAttr(Attribute::NoSync);
          F.removeFnAttr(Attribute::Speculatable);
        }
        for (Instruction &I : instructions(F)) {
          auto *Call = dyn_cast<CallBase>(&I);
          if (!Call) continue;
          Function *Callee = Call->getCalledFunction();
          if (!Callee || !Callee->isDeclaration()) {
            Call->removeFnAttr(Attribute::Memory);
            Call->removeFnAttr(Attribute::NoSync);
            Call->removeFnAttr(Attribute::Speculatable);
          }
        }
      }
    }
    if (Verbose) errs() << "[TheosMake OLLVM] fla=" << FlaCount << " bcf=" << BcfCount << " sub=" << SubCount << " cfg-skipped=" << Skipped << "\n";
    return (FlaCount || BcfCount || SubCount) ? PreservedAnalyses::none() : PreservedAnalyses::all();
  }
  static bool isRequired() { return true; }
};
}
void llvm::registerTheosOLLVM(PassBuilder &PB) {
  PB.registerPipelineStartEPCallback([](ModulePassManager &MPM, OptimizationLevel L) {
    if (L == OptimizationLevel::O0) MPM.addPass(TheosOLLVMPass());
  });
  PB.registerOptimizerLastEPCallback([](ModulePassManager &MPM, OptimizationLevel L) {
    if (L != OptimizationLevel::O0) MPM.addPass(TheosOLLVMPass());
  });
  PB.registerPipelineParsingCallback([](StringRef Name, ModulePassManager &MPM, ArrayRef<PassBuilder::PipelineElement>) {
    if (Name != "theos-ollvm") return false;
    MPM.addPass(TheosOLLVMPass());
    return true;
  });
}
