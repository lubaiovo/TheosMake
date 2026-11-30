// Adapted from Hikari Core FunctionWrapper.cpp, IndirectBranch.cpp,
// SplitBasicBlocks.cpp, and StringEncryption.cpp, commit
// 077f07964aa5cbdaf4efaa48ed5d7939596d9a0c. LLVM 19 new-PM port by TheosMake.
// AGPLv3 with the upstream Hikari exceptions: see LICENSE-HIKARI.md.
#include "TheosHikari.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PassManager.h"
#include "llvm/IR/Verifier.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Transforms/Utils/ModuleUtils.h"
#include <algorithm>
#include <random>
#include <vector>

using namespace llvm;
namespace {
cl::opt<bool> Hikari("hikari", cl::desc("Enable the TheosMake Hikari port (string encryption and call wrappers)"), cl::init(false));
cl::opt<bool> Strings("enable-strcry", cl::desc("Hikari: encrypt ordinary C string globals"), cl::init(false));
cl::opt<bool> Wrappers("enable-funcwra", cl::desc("Hikari: wrap eligible direct calls"), cl::init(false));
cl::opt<bool> Branches("enable-indibran", cl::desc("Hikari: indirect branch tables"), cl::init(false));
cl::opt<bool> Splits("enable-splitobf", cl::desc("Hikari: split basic blocks"), cl::init(false));
cl::opt<bool> All("enable-allobf", cl::desc("Enable all four implemented Hikari transformations"), cl::init(false));
cl::opt<unsigned> WrapperProbability("fw_prob", cl::desc("Hikari wrapper probability (0..100)"), cl::init(30));
cl::opt<unsigned> WrapperTimes("fw_times", cl::desc("Hikari wrapper layers (1..4)"), cl::init(2));
cl::opt<unsigned> SplitCount("split_num", cl::desc("Hikari maximum splits per block (1..10)"), cl::init(2));
cl::opt<uint64_t> Seed("hikari-seed", cl::desc("Hikari deterministic PRNG seed"), cl::init(0x1337));
cl::opt<bool> Stats("hikari-stats", cl::desc("Print Hikari transformation counts"), cl::init(false));

bool active() { return Hikari || Strings || Wrappers || Branches || Splits || All; }

void copyTargetAttrs(Function &To, Function &From) {
  for (StringRef A : {"target-cpu", "target-features", "target-abi",
                      "frame-pointer",
                      "sign-return-address", "sign-return-address-key",
                      "branch-target-enforcement", "ptrauth-returns",
                      "ptrauth-calls", "ptrauth-auth-traps",
                      "ptrauth-indirect-gotos"})
    if (From.hasFnAttribute(A)) To.addFnAttr(From.getFnAttribute(A));
  To.setUWTableKind(From.getUWTableKind());
}

// LLVM's global annotation format has been stable across the old/new PMs.
bool annotated(Function &F, StringRef Name) {
  auto *A = F.getParent()->getNamedGlobal("llvm.global.annotations");
  if (!A || !A->hasInitializer()) return false;
  auto *CA = dyn_cast<ConstantArray>(A->getInitializer());
  if (!CA) return false;
  for (Value *V : CA->operands()) {
    auto *S = dyn_cast<ConstantStruct>(V);
    if (!S || S->getNumOperands() < 2 ||
        S->getOperand(0)->stripPointerCasts() != &F) continue;
    auto *G = dyn_cast<GlobalVariable>(S->getOperand(1)->stripPointerCasts());
    if (!G || !G->hasInitializer()) continue;
    auto *D = dyn_cast<ConstantDataArray>(G->getInitializer());
    if (D && D->isCString() && D->getAsCString() == Name) return true;
  }
  return false;
}

bool eligible(Function &F, StringRef Kind) {
  return !F.isDeclaration() && !F.isIntrinsic() &&
         !F.getName().starts_with("__theos_hikari_") &&
         !F.hasFnAttribute(Attribute::Naked) &&
         !F.hasFnAttribute(Attribute::PresplitCoroutine) &&
         !annotated(F, "nohikari") && !annotated(F, ("no" + Kind).str());
}

// Keep EH and Windows funclets intact. In particular no call wrapper is ever
// created around an invoke, operand bundle, musttail or ABI-sensitive call.
bool sensitiveABI(CallInst &C) {
  if (C.isMustTailCall() || C.getNumOperandBundles() || C.isInlineAsm() ||
      C.getFunctionType()->isVarArg() || C.isConvergent() ||
      C.hasFnAttr(Attribute::ReturnsTwice) ||
      C.hasFnAttr(Attribute::NoReturn)) return true;
  for (unsigned I = 0; I < C.arg_size(); ++I)
    if (C.paramHasAttr(I, Attribute::InAlloca) ||
        C.paramHasAttr(I, Attribute::Preallocated) ||
        C.paramHasAttr(I, Attribute::SwiftError) ||
        C.paramHasAttr(I, Attribute::SwiftSelf) ||
        C.paramHasAttr(I, Attribute::Nest)) return true;
  return false;
}

unsigned wrapCalls(Module &M, std::mt19937_64 &R) {
  SmallVector<CallInst *, 64> Calls;
  for (Function &F : M) if (eligible(F, "fw"))
    for (Instruction &I : instructions(F)) if (auto *C = dyn_cast<CallInst>(&I)) {
      Function *Target = C->getCalledFunction();
      if (Target && !Target->isIntrinsic() &&
          !Target->getName().starts_with("clang.") &&
          !Target->getName().starts_with("__theos_hikari_") &&
          Target->getFunctionType() == C->getFunctionType() &&
          !sensitiveABI(*C) && R() % 100 < WrapperProbability)
        Calls.push_back(C);
    }
  unsigned Count = 0;
  for (CallInst *C : Calls) for (unsigned Layer = 0; Layer < WrapperTimes; ++Layer) {
    Function *Target = C->getCalledFunction();
    auto *W = Function::Create(C->getFunctionType(), GlobalValue::InternalLinkage,
                              "__theos_hikari_wrapper", M);
    W->setCallingConv(C->getCallingConv());
    // Copy parameter and return ABI attributes, not call-site memory effects:
    // a new function's body may conservatively have stronger side effects.
    SmallVector<AttributeSet, 8> Params;
    for (unsigned I = 0; I < C->arg_size(); ++I)
      Params.push_back(C->getAttributes().getParamAttrs(I));
    W->setAttributes(AttributeList::get(M.getContext(), AttributeSet(),
                                      C->getAttributes().getRetAttrs(), Params));
    W->addFnAttr(Attribute::NoInline);
    copyTargetAttrs(*W, *C->getFunction());
    IRBuilder<> B(BasicBlock::Create(M.getContext(), "entry", W));
    SmallVector<Value *, 8> Args;
    for (Argument &A : W->args()) Args.push_back(&A);
    auto *Inner = B.CreateCall(W->getFunctionType(), Target, Args);
    Inner->setCallingConv(C->getCallingConv());
    Inner->setAttributes(C->getAttributes());
    if (W->getReturnType()->isVoidTy()) B.CreateRetVoid();
    else B.CreateRet(Inner);
    C->setCalledFunction(W);
    appendToCompilerUsed(M, {W});
    ++Count;
  }
  return Count;
}

unsigned splitBlocks(Module &M, std::mt19937_64 &R) {
  unsigned Count = 0;
  for (Function &F : M) if (eligible(F, "split")) {
    // A split followed by an indirect transfer can alter Windows EH state
    // ranges around a throwing call. Preserve all potentially unwinding CFGs.
    if (F.hasPersonalityFn() || !F.doesNotThrow()) continue;
    SmallVector<BasicBlock *, 16> Blocks;
    for (BasicBlock &B : F) Blocks.push_back(&B);
    for (BasicBlock *B : Blocks) {
      if (B->isEHPad() || B->size() < 3) continue;
      SmallVector<Instruction *, 16> Points;
      for (Instruction &I : *B)
        if (&I != &B->front() && !isa<PHINode>(I) && !I.isTerminator() &&
            !isa<AllocaInst>(I) && !I.isEHPad()) Points.push_back(&I);
      std::shuffle(Points.begin(), Points.end(), R);
      unsigned N = std::min<unsigned>(SplitCount, Points.size());
      // Split using instruction identities rather than invalidated iterators.
      for (unsigned I = 0; I < N; ++I) {
        auto *At = Points[I];
        At->getParent()->splitBasicBlock(At, "hikari.split");
        ++Count;
      }
    }
  }
  return Count;
}

unsigned indirectBranches(Module &M) {
  unsigned Count = 0;
  auto *Ptr = PointerType::getUnqual(M.getContext());
  for (Function &F : M) if (eligible(F, "indibr")) {
    // EH personalities may have target-specific restrictions on indirectbr.
    if (F.hasPersonalityFn() || !F.doesNotThrow()) continue;
    SmallVector<BranchInst *, 32> Work;
    for (BasicBlock &B : F)
      if (auto *BI = dyn_cast<BranchInst>(B.getTerminator()))
        if (!BI->getSuccessor(0)->isEntryBlock() &&
            (!BI->isConditional() || !BI->getSuccessor(1)->isEntryBlock()))
          Work.push_back(BI);
    for (BranchInst *BI : Work) {
      SmallVector<Constant *, 2> Addresses;
      SmallVector<BasicBlock *, 2> Destinations;
      if (BI->isConditional()) Destinations.push_back(BI->getSuccessor(1));
      Destinations.push_back(BI->getSuccessor(0));
      for (BasicBlock *B : Destinations) Addresses.push_back(BlockAddress::get(&F, B));
      auto *AT = ArrayType::get(Ptr, Addresses.size());
      auto *G = new GlobalVariable(M, AT, false, GlobalValue::PrivateLinkage,
                                  ConstantArray::get(AT, Addresses),
                                  "__theos_hikari_branch_table");
      appendToCompilerUsed(M, {G});
      IRBuilder<> B(BI);
      Value *Index = BI->isConditional() ? B.CreateZExt(BI->getCondition(), B.getInt32Ty()) : B.getInt32(0);
      auto *P = B.CreateInBoundsGEP(AT, G, {B.getInt32(0), Index});
      auto *Address = B.CreateLoad(Ptr, P, "hikari.branch.target");
      Address->setVolatile(true);
      auto *IB = B.CreateIndirectBr(Address, Destinations.size());
      for (BasicBlock *D : Destinations) IB->addDestination(D);
      BI->eraseFromParent();
      ++Count;
    }
  }
  return Count;
}

bool ordinaryStringUses(Value *V, SmallPtrSetImpl<Value *> &Seen) {
  if (!Seen.insert(V).second) return true;
  for (User *U : V->users()) {
    if (auto *I = dyn_cast<Instruction>(U)) {
      if (!eligible(*I->getFunction(), "strenc")) return false;
      continue;
    }
    if (isa<ConstantExpr>(U) && ordinaryStringUses(U, Seen)) continue;
    // Excludes CFStrings, ObjC metadata, vtables, aliases, global arrays,
    // llvm.used, and annotation strings. Their ABI layout is never touched.
    return false;
  }
  return true;
}

unsigned encryptStrings(Module &M, std::mt19937_64 &R) {
  SmallVector<GlobalVariable *, 16> Work;
  for (GlobalVariable &G : M.globals()) {
    if (!G.hasInitializer() || !G.isConstant() || !G.hasLocalLinkage() ||
        G.isThreadLocal() || G.use_empty() || G.getAddressSpace() != 0 ||
        G.getName().starts_with("llvm.") ||
        G.getName().contains("OBJC") || G.getName().contains("objc") ||
        G.getSection().contains("objc") || G.getSection().contains("metadata")) continue;
    auto *D = dyn_cast<ConstantDataArray>(G.getInitializer());
    if (!D || !D->isCString() || D->getNumElements() < 2) continue;
    // Only default or known C-string sections: never rewrite custom layouts.
    if (G.hasSection() && G.getSection() != "__TEXT,__cstring,cstring_literals" &&
        G.getSection() != ".rodata.str1.1") continue;
    SmallPtrSet<Value *, 16> Seen;
    if (ordinaryStringUses(&G, Seen)) Work.push_back(&G);
  }
  if (Work.empty()) return 0;
  auto *FT = FunctionType::get(Type::getVoidTy(M.getContext()), false);
  for (GlobalVariable *G : Work) {
    // Record actual consumers before modifying the global's use graph.
    SmallPtrSet<Value *, 16> Visited;
    SmallPtrSet<Function *, 8> Consumers;
    SmallVector<Value *, 16> Pending(1, G);
    while (!Pending.empty()) {
      Value *V = Pending.pop_back_val();
      if (!Visited.insert(V).second) continue;
      for (User *U : V->users())
        if (auto *I = dyn_cast<Instruction>(U)) Consumers.insert(I->getFunction());
        else Pending.push_back(U);
    }
    auto *Init = Function::Create(FT, GlobalValue::InternalLinkage,
                                 "__theos_hikari_decrypt", M);
    Init->addFnAttr(Attribute::NoInline);
    Init->addFnAttr(Attribute::NoUnwind);
    copyTargetAttrs(*Init, **Consumers.begin());
    IRBuilder<> B(BasicBlock::Create(M.getContext(), "entry", Init));
    auto *D = cast<ConstantDataArray>(G->getInitializer());
    SmallVector<uint8_t, 64> Keys, Enc;
    for (unsigned I = 0; I < D->getNumElements(); ++I) {
      uint8_t K = static_cast<uint8_t>(1 + R() % 255);
      Keys.push_back(K);
      Enc.push_back(K ^ static_cast<uint8_t>(D->getElementAsInteger(I)));
    }
    G->setInitializer(ConstantDataArray::get(M.getContext(), Enc));
    G->setConstant(false);
    G->setUnnamedAddr(GlobalValue::UnnamedAddr::None);
    G->setSection("");
    auto *KG = new GlobalVariable(M, G->getValueType(), true,
                                  GlobalValue::PrivateLinkage,
                                  ConstantDataArray::get(M.getContext(), Keys),
                                  "__theos_hikari_key");
    auto *State = new GlobalVariable(M, B.getInt32Ty(), false,
                                     GlobalValue::PrivateLinkage, B.getInt32(0),
                                     "__theos_hikari_state");
    State->setAlignment(Align(4));
    auto *Claim = BasicBlock::Create(M.getContext(), "decrypt.claim", Init);
    auto *Loop = BasicBlock::Create(M.getContext(), "decrypt.loop", Init);
    auto *Publish = BasicBlock::Create(M.getContext(), "decrypt.publish", Init);
    auto *Wait = BasicBlock::Create(M.getContext(), "decrypt.wait", Init);
    auto *End = BasicBlock::Create(M.getContext(), "decrypt.done", Init);
    auto *Ready = B.CreateLoad(B.getInt32Ty(), State);
    Ready->setAtomic(AtomicOrdering::Acquire);
    Ready->setAlignment(Align(4));
    B.CreateCondBr(B.CreateICmpEQ(Ready, B.getInt32(2)), End, Claim);
    B.SetInsertPoint(Claim);
    auto *CAS = B.CreateAtomicCmpXchg(State, B.getInt32(0), B.getInt32(1),
                                     MaybeAlign(4), AtomicOrdering::AcquireRelease,
                                     AtomicOrdering::Acquire);
    B.CreateCondBr(B.CreateExtractValue(CAS, 1), Loop, Wait);
    B.SetInsertPoint(Loop);
    auto *Index = B.CreatePHI(B.getInt64Ty(), 2, "i");
    Index->addIncoming(B.getInt64(0), Claim);
    auto *P = B.CreateInBoundsGEP(G->getValueType(), G, {B.getInt64(0), Index});
    auto *K = B.CreateInBoundsGEP(KG->getValueType(), KG, {B.getInt64(0), Index});
    auto *Cipher = B.CreateLoad(B.getInt8Ty(), P);
    auto *Key = B.CreateLoad(B.getInt8Ty(), K);
    Cipher->setVolatile(true);
    Key->setVolatile(true);
    B.CreateStore(B.CreateXor(Cipher, Key), P)->setVolatile(true);
    Value *Next = B.CreateAdd(Index, B.getInt64(1));
    Index->addIncoming(Next, Loop);
    B.CreateCondBr(B.CreateICmpULT(Next, B.getInt64(Keys.size())), Loop, Publish);
    B.SetInsertPoint(Publish);
    auto *Done = B.CreateStore(B.getInt32(2), State);
    Done->setAtomic(AtomicOrdering::Release);
    Done->setAlignment(Align(4));
    B.CreateBr(End);
    B.SetInsertPoint(Wait);
    auto *Check = B.CreateLoad(B.getInt32Ty(), State);
    Check->setAtomic(AtomicOrdering::Acquire);
    Check->setAlignment(Align(4));
    B.CreateCondBr(B.CreateICmpEQ(Check, B.getInt32(2)), End, Wait);
    B.SetInsertPoint(End);
    B.CreateRetVoid();
    for (Function *F : Consumers) {
      IRBuilder<> At(&*F->getEntryBlock().getFirstInsertionPt());
      At.CreateCall(Init);
    }
  }
  // Before this late pass, inference may have marked direct or transitive
  // consumers as readonly/nosync. The lazy decoder writes and synchronizes;
  // conservatively discard such inferred effects throughout this module,
  // including call-site attributes. Parameter ABI attributes remain intact.
  for (Function &F : M) if (!F.isDeclaration()) {
    F.removeFnAttr(Attribute::Memory);
    F.removeFnAttr(Attribute::NoSync);
    F.removeFnAttr(Attribute::Speculatable);
    for (Instruction &I : instructions(F)) if (auto *C = dyn_cast<CallBase>(&I)) {
      C->removeFnAttr(Attribute::Memory);
      C->removeFnAttr(Attribute::NoSync);
      C->removeFnAttr(Attribute::Speculatable);
    }
  }
  return Work.size();
}

struct HikariPass : PassInfoMixin<HikariPass> {
  static bool isRequired() { return true; }
  PreservedAnalyses run(Module &M, ModuleAnalysisManager &) {
    if (!active() || M.getNamedMetadata("theos.hikari.applied"))
      return PreservedAnalyses::all();
    if (WrapperProbability > 100 || WrapperTimes < 1 || WrapperTimes > 4 ||
        SplitCount < 1 || SplitCount > 10)
      report_fatal_error("Hikari: fw_prob must be 0..100, fw_times 1..4, split_num 1..10");
    std::mt19937_64 R(Seed);
    unsigned S = 0, W = 0, B = 0, P = 0;
    if (Hikari || Strings || All) S = encryptStrings(M, R);
    if (Splits || All) P = splitBlocks(M, R);
    if (Branches || All) B = indirectBranches(M);
    if (Hikari || Wrappers || All) W = wrapCalls(M, R);
    M.getOrInsertNamedMetadata("theos.hikari.applied");
    if (verifyModule(M, &errs())) report_fatal_error("Hikari emitted invalid LLVM IR");
    if (Stats) errs() << "[Hikari] strings=" << S << " wrappers=" << W
                      << " indirect-branches=" << B << " splits=" << P << '\n';
    return (S || W || B || P) ? PreservedAnalyses::none() : PreservedAnalyses::all();
  }
};
} // namespace

void llvm::registerTheosHikari(PassBuilder &PB) {
  PB.registerPipelineStartEPCallback([](ModulePassManager &MPM, OptimizationLevel O) {
    if (O == OptimizationLevel::O0 && active()) MPM.addPass(HikariPass());
  });
  PB.registerOptimizerLastEPCallback([](ModulePassManager &MPM, OptimizationLevel O) {
    if (O != OptimizationLevel::O0 && active()) MPM.addPass(HikariPass());
  });
}
