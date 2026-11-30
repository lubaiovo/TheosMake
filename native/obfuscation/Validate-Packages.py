import pathlib,sys,os,subprocess,shutil,json,zipfile,plistlib,hashlib
runtime=pathlib.Path(sys.argv[1]).resolve();out=pathlib.Path(sys.argv[2]).resolve();out.mkdir(parents=True,exist_ok=False)
source=pathlib.Path(__file__).resolve().parent/'source'
if not source.is_dir():source=pathlib.Path(__file__).resolve().parents[2]
env={k:v for k,v in os.environ.items() if not k.upper().startswith(('THEOS','TARGET_','ADDITIONAL_','MAKE'))}
env['THEOSMAKE_HOME']=str(runtime);env['THEOSMAKE_SETTINGS']=str(out/'settings.json');results=[]
def run(label,exe,args,project):
 p=subprocess.run([str(exe),*args],cwd=project,env=env,capture_output=True,timeout=180)
 (out/(label+'.log')).write_bytes(p.stdout+p.stderr);assert p.returncode==0,(label,p.stderr[-4000:]);return p.stdout
try:
 for profile in ('hikari','ollvm'):
  env['THEOSMAKE_COMPILER']=profile
  for kind in ('hello-tool','hello-tweak','hello-application'):
   label=profile+'-'+kind;project=out/label;shutil.copytree(source/'examples'/kind,project)
   args=['package','-j4','ARCHS=arm64 arm64e','TARGET=iphone:clang:16.5:14.0','FINALPACKAGE=1']
   if kind=='hello-application':args+=['PACKAGE_FORMAT=ipa']
   run(label,runtime/'shims/make.exe',args,project)
   packages=list((project/'packages').glob('*'));assert len(packages)==1,packages
   binaryName={'hello-tool':'NativeTool','hello-tweak':'NativeHello.dylib','hello-application':'NativeHelloApp'}[kind]
   if kind=='hello-application':
    with zipfile.ZipFile(packages[0]) as z:
     assert z.testzip() is None
     data=z.read('Payload/NativeHelloApp.app/NativeHelloApp')
     plist=plistlib.loads(z.read('Payload/NativeHelloApp.app/Info.plist'));assert plist['CFBundleExecutable']=='NativeHelloApp'
     binary=project/'verified-app';binary.write_bytes(data)
   else:
    found=list((project/'.theos/obj'/('theosmake-'+profile)).glob(binaryName));assert len(found)==1,found;binary=found[0]
   info=json.loads(run(label+'-inspect',runtime/'shims/theosmake.exe',['inspect-macho',str(binary)],project))
   assert {x['architecture'] for x in info['architectures']}=={'arm64','arm64e'}
   for x in info['architectures']:
    assert x['signature']['pageHashesValid'] and x['signed']
    if x['architecture']=='arm64e':assert x['subtype']==0x80000002 and x['chainedFixups']['pointerFormats']==[1]
   results.append(dict(name=label,package=str(packages[0]),sha256=hashlib.sha256(packages[0].read_bytes()).hexdigest(),inspection=info))
   print(label+' passed',flush=True)
finally:(out/'results.json').write_text(json.dumps(results,indent=2),encoding='utf-8')
