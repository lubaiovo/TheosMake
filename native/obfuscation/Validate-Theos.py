"""Native Theos integration: real compile, universal link, sign, DEB and cache isolation."""
import argparse, hashlib, json, os, pathlib, shutil, subprocess, tarfile, io, time

ap=argparse.ArgumentParser()
ap.add_argument('--runtime',required=True)
ap.add_argument('--output',required=True)
a=ap.parse_args()
root=pathlib.Path(__file__).resolve().parents[2]
runtime=pathlib.Path(a.runtime).resolve()
out=pathlib.Path(a.output).resolve();out.mkdir(parents=True,exist_ok=False)
fixture=pathlib.Path(__file__).resolve().parent/'fixtures/arm64e'
helper=runtime/'shims/theosmake.exe'; make=runtime/'shims/make.exe'
env={k:v for k,v in os.environ.items() if not k.upper().startswith(('THEOS','TARGET_','ADDITIONAL_','PERL','MAKE')) and k.upper() not in ('CC','CXX','CFLAGS','CXXFLAGS','LDFLAGS','SDKROOT','SHELL','HOME','CPATH')}
env['THEOSMAKE_HOME']=str(runtime)
env['THEOSMAKE_SETTINGS']=str(out/'settings.json')
env['SOURCE_DATE_EPOCH']='1000000000'
env['LC_ALL']='C'
checks=[];cases=[]
def digest(p):return hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest()
def run(name,exe,args,cwd,profile='standard'):
    e=env.copy();e['THEOSMAKE_COMPILER']=profile
    start=time.monotonic()
    p=subprocess.run([str(exe),*map(str,args)],cwd=cwd,env=e,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=180)
    (out/(name+'.stdout.log')).write_bytes(p.stdout);(out/(name+'.stderr.log')).write_bytes(p.stderr)
    checks.append(dict(name=name,command=[str(exe),*map(str,args)],profile=profile,exitCode=p.returncode,seconds=time.monotonic()-start))
    assert p.returncode==0,(name,p.returncode,p.stderr[-5000:].decode('utf-8','replace'))
    return p.stdout.decode('utf-8','replace'),p.stderr.decode('utf-8','replace')
def inspect(name,path,cwd,ios):
    data=json.loads(run(name,helper,['inspect-macho',path],cwd)[0])
    archs=data['architectures'];assert {x['architecture'] for x in archs}=={'arm64','arm64e'},data
    for x in archs:
        assert x['signed'] and x['signature']['pageHashesValid'],x
        if x['architecture']=='arm64e':
            assert x['subtype']==0x80000002,x
            assert x['chainedFixups']['metadataBoundsValid'],x
            assert x['chainedFixups']['pointerFormats']==([1] if ios=='14.0' else [12]),x
    return data
def deb_image(p,member):
    b=p.read_bytes();assert b[:8]==b'!<arch>\n';pos=8
    while pos<len(b):
        header=b[pos:pos+60];assert header[58:]==b'`\n';size=int(header[48:58]);data=b[pos+60:pos+60+size]
        if header[:16].strip().rstrip(b'/')==b'data.tar.gz':
            with tarfile.open(fileobj=io.BytesIO(data),mode='r:gz') as t:
                for m in t:
                    if m.name.removeprefix('./')==member:return t.extractfile(m).read()
        pos+=60+size+(size%2)
    raise AssertionError(member)
try:
    for profile in ('hikari','ollvm'):
        for ios in ('14.0','15.0'):
            for scheme in ('rootful','rootless'):
                name=f'{profile}-ios{ios}-{scheme}';project=out/name;shutil.copytree(fixture,project)
                args=['-j4','messages=yes','FINALPACKAGE=1','STRIP=0','OPTFLAG=-O2','ARCHS=arm64 arm64e',f'TARGET=iphone:clang:16.5:{ios}',f'THEOS_PACKAGE_SCHEME={"rootless" if scheme=="rootless" else ""}']
                (project/'Obfuscation.c').write_text('''
extern unsigned long strlen(const char *);
__attribute__((noinline)) unsigned TheosObfuscationProbe(unsigned x) {
 static const char secret[] = "TheosMake-obfuscation-semantic-probe-2026";
 unsigned y=(unsigned)strlen(secret);
 for(unsigned i=0;i<(x&15);++i) { if((x+i)&1) y += x*3+i; else y ^= x+17; }
 switch(x&3) {case 0:return y+7;case 1:return y^19;default:return y*3;}
}
''',encoding='utf-8')
                mf=(project/'Makefile').read_text(encoding='utf-8').replace('Pointers.c Dispatch.cpp Objective.mm','Pointers.c Dispatch.cpp Objective.mm Obfuscation.c')
                (project/'Makefile').write_text(mf,encoding='utf-8')
                report='-hikari-stats -mllvm -fw_prob=100' if profile=='hikari' else '-ollvm-report'
                args+=['ADDITIONAL_CFLAGS=-mllvm '+report]
                stdout,stderr=run(name,make,args,project,profile)
                assert ('[Hikari]' if profile=='hikari' else '[TheosMake OLLVM]') in stderr,stderr
                obj=project/'.theos/obj'/('theosmake-'+profile)
                binary=obj/'NativeArm64e.dylib'
                assert binary.is_file(),list(project.rglob('*.dylib'))
                image=inspect(name+'-image',binary,project,ios)
                objects={str(x):[digest(x),x.stat().st_mtime_ns] for x in obj.rglob('*.o')};assert len(objects)>=6,objects
                noout,noerr=run(name+'-noop',make,args,project,profile)
                assert '==> Compiling ' not in noout+noerr and '==> Linking ' not in noout+noerr
                assert objects=={str(x):[digest(x),x.stat().st_mtime_ns] for x in obj.rglob('*.o')}
                run(name+'-package',make,['package',*args],project,profile)
                packages=list((project/'packages').glob('*.deb'));assert len(packages)==1
                member=('var/jb/' if scheme=='rootless' else '')+'Library/MobileSubstrate/DynamicLibraries/NativeArm64e.dylib'
                assert deb_image(packages[0],member)==binary.read_bytes()
                package=json.loads(run(name+'-inspect-deb',helper,['inspect-deb',packages[0]],project)[0])
                assert package['control']['architecture']==('iphoneos-arm64' if scheme=='rootless' else 'iphoneos-arm')
                cases.append(dict(name=name,status='passed',binarySHA256=digest(binary),packageSHA256=digest(packages[0]),inspection=image,objects=len(objects),noop=True))
                print(name+' passed',flush=True)
    project=out/'cache-switch';shutil.copytree(fixture,project)
    baseargs=['-j4','ARCHS=arm64 arm64e','OPTFLAG=-O2','FINALPACKAGE=1']
    for profile in ('standard','hikari','ollvm','standard'):
        run('switch-'+profile+('-return' if profile=='standard' and len(list(project.glob('.theos')))>0 else ''),make,[*baseargs,f'THEOSMAKE_COMPILER={profile}'],project)
        assert (project/'.theos/obj'/('theosmake-'+profile)/'NativeArm64e.dylib').is_file()
    print('profile cache switching passed',flush=True)
finally:
    (out/'results.json').write_text(json.dumps(dict(cases=cases,checks=checks,compilerSHA256=digest(runtime/'toolchains/obfuscation/bin/clang.exe')),ensure_ascii=False,indent=2),encoding='utf-8')
