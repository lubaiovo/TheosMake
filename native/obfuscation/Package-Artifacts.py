"""Package the optional compiler and the standard offline installer payload."""
import argparse,hashlib,json,pathlib,zipfile,shutil
ap=argparse.ArgumentParser();ap.add_argument('--work',required=True);ap.add_argument('--compiler',required=True);a=ap.parse_args()
dev=pathlib.Path(__file__).resolve().parent;work=pathlib.Path(a.work).resolve();release=work/'release';release.mkdir(exist_ok=True)
compiler=pathlib.Path(a.compiler).resolve()
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
ext=work/'extension';(ext/'bin').mkdir(parents=True,exist_ok=True);shutil.copy2(compiler,ext/'bin/clang.exe')
for source,name in ((dev/'hikari/LICENSE-HIKARI.md','LICENSE-HIKARI.md'),(dev/'ollvm/LICENSE-OBFUSCATOR.TXT','LICENSE-OLLVM.TXT'),(dev/'ollvm/LLVM-LICENSE.TXT','LICENSE-LLVM.txt'),(dev/'README.md','README.md')):shutil.copy2(source,ext/name)
identity=dict(schema=1,id='theosmake-obfuscation',version='0.2.0',profiles=['hikari','ollvm'],architectures=['arm64','arm64e'],minimumIOS='14.0',compilerSHA256=sha(compiler),source='https://github.com/lubaiovo/TheosMake/releases/download/v0.2.0/TheosMake-Obfuscation-0.2.0-source.zip')
(ext/'extension.json').write_text(json.dumps(identity,ensure_ascii=False,indent=2),encoding='utf-8')
def zip_tree(folder,output,predicate=lambda p:True):
 with zipfile.ZipFile(output,'w',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
  for p in sorted(folder.rglob('*')):
   if p.is_file() and predicate(p.relative_to(folder).as_posix()):z.write(p,p.relative_to(folder).as_posix())
 with zipfile.ZipFile(output) as z:assert z.testzip() is None
 print(f'{output.name}: {output.stat().st_size} bytes {sha(output)}',flush=True)
asset=release/'TheosMake-Obfuscation-0.2.0-win-x64.zip';zip_tree(ext,asset)
catalog=dict(schema=1,compilers=[dict(profile=p,version='0.2.0',asset=asset.name,sha256=sha(asset),minimumRuntime='0.2.0') for p in ('hikari','ollvm')])
(release/'compiler-catalog.json').write_text(json.dumps(catalog,indent=2),encoding='utf-8')
payload=work/'payload';runtime=payload/'runtime'
entries=[]
for p in sorted(runtime.rglob('*')):
 if p.is_file():
  rel=p.relative_to(runtime).as_posix()
  if rel in ('runtime-manifest.json','.theosmake-install.json') or rel.startswith(('toolchains/','home/','tmp/','theos/.theos/')):continue
  entries.append(dict(path=rel,size=p.stat().st_size,sha256=sha(p)))
(runtime/'runtime-manifest.json').write_text(json.dumps(dict(schema=1,files=entries),indent=2),encoding='utf-8')
# Optional compilers are downloaded on demand; keep the standard payload small.
zip_tree(payload,work/'payload.zip',lambda rel:not rel.startswith(('runtime/toolchains/','runtime/tmp/','runtime/home/','runtime/theos/.theos/')))
