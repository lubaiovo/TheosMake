// LLVM 19 new pass manager integration. See LICENSE-OBFUSCATOR.TXT.
#pragma once
namespace llvm {
class PassBuilder;
void registerTheosOLLVM(PassBuilder &PB);
}
