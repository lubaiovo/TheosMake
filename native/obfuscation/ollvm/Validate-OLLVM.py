"""Execute adapted OLLVM transforms, compare semantics, and compile iOS IR.

Runs only isolated artifacts. IRDriver.cpp/TheosOLLVM.cpp must already be built.
Uses the existing LLVM19 compiler; never changes it or the installed toolchain.
"""
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[3]
SOURCE = Path(__file__).resolve().parent
WORK = ROOT / '.work/obfuscation/ollvm'
OUT = WORK / 'tests' / ('matrix-' + datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%d-%H%M%S'))
OUT.mkdir(parents=True, exist_ok=False)
CLANG = ROOT / '.work/llvm-cpu-arm64e/build/bin/clang.exe'
DRIVER = WORK / 'ollvm-ir.exe'
MSVC = Path('C:/Program Files/Microsoft Visual Studio/18/Community/VC/Tools/MSVC/14.52.37025')
SDKLIB = ROOT / '.work/llvm-gpu/sdk-packages/microsoft.windows.sdk.cpp.x64/c'
ENV = os.environ.copy()
ENV['LIB'] = ';'.join(str(p) for p in (MSVC / 'lib/x64', SDKLIB / 'um/x64', SDKLIB / 'ucrt/x64'))
for key in ('CL', '_CL_', 'LINK', '_LINK_', 'CCC_OVERRIDE_OPTIONS', 'CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'CLANG_CONFIG_FILE_SYSTEM_DIR', 'CLANG_CONFIG_FILE_USER_DIR'):
    ENV.pop(key, None)
RESULTS = []
COMMANDS = []


def run(args, name):
    args = [str(a) for a in args]
    p = subprocess.run(args, env=ENV, capture_output=True, encoding='utf-8', errors='replace', timeout=90)
    (OUT / (name + '.log')).write_text(p.stdout + p.stderr, encoding='utf-8')
    COMMANDS.append(dict(name=name, argv=args, returncode=p.returncode))
    if p.returncode:
        raise RuntimeError(f'{name} exited {p.returncode}: {p.stdout}{p.stderr}')
    return p.stdout + p.stderr


def body(text, name):
    match = re.search(r'^define [^\n]*@' + re.escape(name) + r'\([^\n]*\).*?^}', text, re.M | re.S)
    if not match:
        raise RuntimeError('Missing function ' + name)
    # Module printing renumbers metadata after another function is rewritten.
    # Compare instructions/CFG, allowing only these module-scoped ID changes.
    instructions = re.sub(r'!\d+', '!metadata', match.group())
    # BCF weakens inferred memory/nosync summaries module-wide; attribute-group
    # indices can consequently be reassigned by LLVM's printer.
    instructions = re.sub(r'#\d+', '#attributes', instructions)
    # Predecessor-list comments are printer order, not IR instructions.
    return '\n'.join(re.sub(r';[^\n]*', '', line).rstrip() for line in instructions.splitlines())


def stats(log):
    match = re.search(r'fla=(\d+) bcf=(\d+) sub=(\d+) cfg-skipped=(\d+)', log)
    if not match:
        raise RuntimeError('Missing transformation counts: ' + log)
    return dict(zip(('fla', 'bcf', 'sub', 'cfg_skipped'), map(int, match.groups())))


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def identity(path):
    return dict(path=str(path), sha256=hashlib.sha256(path.read_bytes()).hexdigest(), bytes=path.stat().st_size)


report = dict(status='running', output=str(OUT), inputs=[identity(p) for p in (CLANG, DRIVER, SOURCE / 'TheosOLLVM.cpp', SOURCE / 'semantics.c', SOURCE / 'boundaries.cpp')], tests=RESULTS, commands=COMMANDS)
try:
    variants = [
        ('none', [], ()),
        ('fla', ['-fla'], ('fla',)),
        ('bcf', ['-bcf', '-bcf_prob=100'], ('bcf',)),
        ('sub', ['-sub'], ('sub',)),
        ('all', ['-fla', '-bcf', '-bcf_prob=100', '-sub'], ('fla', 'bcf', 'sub')),
        ('all-rounds', ['-fla', '-bcf', '-bcf_prob=100', '-bcf_loop=2', '-sub', '-sub_loop=2'], ('fla', 'bcf', 'sub')),
        ('all-seed1', ['-fla', '-bcf', '-bcf_prob=100', '-sub', '-ollvm-seed=1'], ('fla', 'bcf', 'sub')),
        ('all-seedmax', ['-fla', '-bcf', '-bcf_prob=100', '-sub', '-ollvm-seed=4294967295'], ('fla', 'bcf', 'sub')),
    ]
    for opt in ('O0', 'O1'):
        original = OUT / f'native-{opt}.ll'
        run([CLANG, '-target', 'x86_64-pc-windows-msvc', '-S', '-emit-llvm', '-' + opt, '-fno-inline', SOURCE / 'semantics.c', '-o', original], f'emit-native-{opt}')
        before = original.read_text(encoding='utf-8')
        for variant, flags, expected in variants:
            label = f'native-{opt}-{variant}'
            ir, obj, exe = [OUT / (label + suffix) for suffix in ('.ll', '.obj', '.exe')]
            counts = stats(run([DRIVER, original, '-o', ir, '-ollvm-report'] + flags, label + '-transform'))
            after = ir.read_text(encoding='utf-8')
            check(body(before, 'reference') == body(after, 'reference'), label + ': disabled reference changed')
            check(body(before, 'main') == body(after, 'main'), label + ': disabled main changed')
            for kind in expected:
                check(counts[kind] > 0, label + ': no actual ' + kind + ' changes')
            if not expected:
                check(body(before, 'work') == body(after, 'work'), 'flags disabled but work changed')
            run([CLANG, '-target', 'x86_64-pc-windows-msvc', '-c', ir, '-o', obj], label + '-coff')
            run([MSVC / 'bin/Hostx64/x64/link.exe', '/nologo', '/subsystem:console', '/defaultlib:libcmt', '/defaultlib:oldnames', '/out:' + str(exe), obj], label + '-link')
            run([exe], label + '-execute')
            RESULTS.append(dict(name=label, result='pass', input_pairs=65538, statistics=counts, object=identity(obj)))
            print(label + ': passed, 65,538 pairs ' + str(counts), flush=True)
            # Emulate the last-pass placement: preserve our final IR while
            # enabling the optimized target backend (not a second IR pipeline).
            optimized_obj = OUT / (label + '-backendO2.obj')
            optimized_exe = OUT / (label + '-backendO2.exe')
            backend_flags = ['-O2', '-Xclang', '-disable-llvm-passes']
            run([CLANG, '-target', 'x86_64-pc-windows-msvc', *backend_flags, '-c', ir, '-o', optimized_obj], label + '-backendO2-coff')
            run([MSVC / 'bin/Hostx64/x64/link.exe', '/nologo', '/subsystem:console', '/defaultlib:libcmt', '/defaultlib:oldnames', '/out:' + str(optimized_exe), optimized_obj], label + '-backendO2-link')
            run([optimized_exe], label + '-backendO2-execute')
            if 'bcf' in expected:
                assembly = OUT / (label + '-backendO2.s')
                run([CLANG, '-target', 'x86_64-pc-windows-msvc', *backend_flags, '-S', ir, '-o', assembly], label + '-backendO2-assembly')
                check(re.search(r'\bmovl\b[^\n]*\.Lollvm\.bogus\.sink', assembly.read_text(encoding='utf-8')), label + ': bogus branch erased by optimized backend')
            RESULTS.append(dict(name=label + '-backendO2', result='pass', input_pairs=65538, statistics=counts, object=identity(optimized_obj)))
    for arch in ('arm64', 'arm64e'):
        for minimum in ('14.0', '15.0', '16.0'):
            label = f'ios-{arch}-{minimum}'
            triple = f'{arch}-apple-ios{minimum}'
            original, ir, obj = [OUT / (label + suffix) for suffix in ('-original.ll', '.ll', '.o')]
            run([CLANG, '-target', triple, '-S', '-emit-llvm', '-O0', '-fexceptions', '-fcxx-exceptions', SOURCE / 'boundaries.cpp', '-o', original], label + '-emit')
            counts = stats(run([DRIVER, original, '-o', ir, '-fla', '-bcf', '-bcf_prob=100', '-sub', '-ollvm-report'], label + '-transform'))
            check(counts['cfg_skipped'] >= 2, label + ': EH/dynamic stack not reported as skipped')
            check(counts['fla'] > 0 and counts['bcf'] > 0 and counts['sub'] > 0, label + ': expected transforms did not run')
            before, after = [p.read_text(encoding='utf-8') for p in (original, ir)]
            check(body(before, '_Z8disabledii') == body(after, '_Z8disabledii'), label + ': explicit disable ignored')
            run([CLANG, '-target', triple, '-c', ir, '-o', obj], label + '-macho')
            RESULTS.append(dict(name=label, result='pass', statistics=counts, object=identity(obj), runtime_tested=False))
            optimized_obj = OUT / (label + '-backendO2.o')
            run([CLANG, '-target', triple, '-O2', '-Xclang', '-disable-llvm-passes', '-c', ir, '-o', optimized_obj], label + '-backendO2-macho')
            RESULTS.append(dict(name=label + '-backendO2', result='pass', statistics=counts, object=identity(optimized_obj), runtime_tested=False))
            print(label + ': passed LLVM verifier and Mach-O code generation', flush=True)
    # Positive annotations work even with all command-line switches disabled.
    annotated = OUT / 'ios-arm64-14.0-original.ll'
    counts = stats(run([DRIVER, annotated, '-o', OUT / 'annotation-only.ll', '-bcf_prob=100', '-ollvm-report'], 'annotations-without-flags'))
    check(all(counts[k] > 0 for k in ('fla', 'bcf', 'sub')), 'Positive annotations were ignored')
    RESULTS.append(dict(name='annotations-without-flags', result='pass', statistics=counts))
    report['status'] = 'pass'
    report['native_input_pair_comparisons'] = sum(item.get('input_pairs', 0) for item in RESULTS)
    report['limitations'] = ['Windows x64 runtime equality tests; iOS arm64/arm64e tests are code generation only, not real device execution.', 'No obfuscation-strength claim. Seed is reproducible, not cryptographic.', 'EH/indirect CFG/dynamic stack are conservatively excluded from fla/bcf; integer sub can still apply.']
except Exception as error:
    report['status'] = 'failed'
    report['error'] = repr(error)
    raise
finally:
    (OUT / 'report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    print('Report: ' + str(OUT / 'report.json'), flush=True)
