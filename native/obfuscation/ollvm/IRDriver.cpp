// Standalone native test driver for the adapted pass. No clang changes needed.
#include "TheosOLLVM.h"
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Verifier.h"
#include "llvm/IRReader/IRReader.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/SourceMgr.h"
#include "llvm/Support/ToolOutputFile.h"
using namespace llvm;
static cl::opt<std::string> Input(cl::Positional, cl::Required);
static cl::opt<std::string> Output("o", cl::Required);
int main(int Argc, char **Argv) {
  cl::ParseCommandLineOptions(Argc, Argv, "TheosMake OLLVM IR validation driver\n");
  LLVMContext Context;
  SMDiagnostic Diagnostic;
  auto M = parseIRFile(Input, Diagnostic, Context);
  if (!M) { Diagnostic.print(Argv[0], errs()); return 1; }
  if (verifyModule(*M, &errs())) return 2;
  PassBuilder PB;
  registerTheosOLLVM(PB);
  LoopAnalysisManager LAM;
  FunctionAnalysisManager FAM;
  CGSCCAnalysisManager CGAM;
  ModuleAnalysisManager MAM;
  PB.registerModuleAnalyses(MAM);
  PB.registerCGSCCAnalyses(CGAM);
  PB.registerFunctionAnalyses(FAM);
  PB.registerLoopAnalyses(LAM);
  PB.crossRegisterProxies(LAM, FAM, CGAM, MAM);
  ModulePassManager MPM;
  if (auto Error = PB.parsePassPipeline(MPM, "theos-ollvm")) {
    logAllUnhandledErrors(std::move(Error), errs()); return 3;
  }
  MPM.run(*M, MAM);
  if (verifyModule(*M, &errs())) return 4;
  std::error_code EC;
  ToolOutputFile File(Output, EC, sys::fs::OF_Text);
  if (EC) { errs() << EC.message() << '\n'; return 5; }
  M->print(File.os(), nullptr);
  File.keep();
  return 0;
}
