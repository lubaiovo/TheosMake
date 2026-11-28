"""Compile actual C++ controls and inspect Mach-O relocation payloads.

The baseline mode records the known old-compiler failure; it does not turn the
baseline into a fixed-compiler pass. No device execution claim is made.
"""
from pathlib import Path
import argparse,hashlib,json,struct,subprocess

p=argparse.ArgumentParser()
p.add_argument('--compiler',type=Path,required=True)
p.add_argument('--out',type=Path,required=True)
p.add_argument('--expect',choices=['fixed','baseline'],required=True)
p.add_argument('--linker',type=Path)
p.add_argument('--sdk',type=Path)
p.add_argument('--baseline-dir',type=Path)
a=p.parse_args()
compiler=a.compiler.resolve();out=a.out.resolve();out.mkdir()
fixture=Path(__file__).with_name('ConstantVptr.cpp')
checks=[]
linkChecks=[]
targets={'_global_base':[0], '_global_child':[0],
         '_global_multiple':[0,8], '_global_array':[0,8],
         '_global_nested':[0,8]}
vtableTargets={'_global_base':[('__ZTV4Base',16)],
               '_global_child':[('__ZTV5Child',16)],
               '_global_multiple':[('__ZTV8Multiple',16),('__ZTV8Multiple',48)],
               '_global_array':[('__ZTV4Base',16),('__ZTV4Base',16)],
               '_global_nested':[('__ZTV4Base',16),('__ZTV5Child',16)]}

def inspect(path):
    b=path.read_bytes();h=struct.unpack_from('<8I',b);assert h[0]==0xfeedfacf
    pos=32;sections=[];syms={};symtab=None
    for i in range(h[4]):
        cmd,size=struct.unpack_from('<2I',b,pos)
        if cmd==0x19:
            count=struct.unpack_from('<I',b,pos+64)[0]
            for k in range(count):
                s=pos+72+k*80
                name=b[s:s+16].rstrip(b'\0').decode();seg=b[s+16:s+32].rstrip(b'\0').decode()
                addr,length,off,align,reloff,nreloc=struct.unpack_from('<QQIIII',b,s+32)
                rels=[]
                for j in range(nreloc):
                    raddr,info=struct.unpack_from('<II',b,reloff+j*8)
                    typ=info>>28;value=struct.unpack_from('<Q',b,off+raddr)[0] if ((info>>25)&3)==3 else None
                    rels.append({'offset':raddr,'type':typ,'value':hex(value) if value is not None else None,
                                 'key':(value>>49)&3 if typ==11 else None,
                                 'addressDiscriminated':bool((value>>48)&1) if typ==11 else None,
                                 'diversity':(value>>32)&65535 if typ==11 else None})
                sections.append({'index':len(sections)+1,'segment':seg,'name':name,'address':addr,'bytes':length,'relocations':rels})
        elif cmd==2:symtab=struct.unpack_from('<4I',b,pos+8)
        pos+=size
    assert symtab
    symoff,count,stroff,strsize=symtab
    for i in range(count):
        idx,typ,sect,desc,value=struct.unpack_from('<IBBHQ',b,symoff+i*16)
        if idx:
            start=stroff+idx;end=b.find(b'\0',start);name=b[start:end].decode()
            if name in targets:syms[name]={'section':sect,'value':value}
    records=[]
    for name,offsets in targets.items():
        assert name in syms,name
        sym=syms[name];sec=sections[sym['section']-1]
        for delta in offsets:
            offset=sym['value']-sec['address']+delta
            rel=[r for r in sec['relocations'] if r['offset']==offset]
            records.append({'symbol':name,'delta':delta,'section':sec['name'],'relocations':rel})
    return {'subtype':hex(h[2]),'sha256':hashlib.sha256(b).hexdigest(),'vptrs':records,'sections':sections}

def inspect_chains(path):
    b=path.read_bytes();h=struct.unpack_from('<8I',b);pos=32;segments=[];symtab=None;fixup=None
    for i in range(h[4]):
        cmd,size=struct.unpack_from('<II',b,pos)
        if cmd==0x19:
            name=b[pos+8:pos+24].rstrip(b'\0').decode()
            vmaddr,vmsize,fileoff,filesize=struct.unpack_from('<4Q',b,pos+24)
            segments.append({'name':name,'vmaddr':vmaddr,'vmsize':vmsize,'fileoff':fileoff,'filesize':filesize})
        elif cmd==2:symtab=struct.unpack_from('<4I',b,pos+8)
        elif cmd==0x80000034:fixup=struct.unpack_from('<II',b,pos+8)
        pos+=size
    assert fixup and symtab
    syms={};symoff,count,stroff,strsize=symtab
    for i in range(count):
        idx,typ,sect,desc,value=struct.unpack_from('<IBBHQ',b,symoff+i*16)
        if idx:
            start=stroff+idx;end=b.find(b'\0',start);syms[b[start:end].decode()]=value
    off,n=fixup;header=struct.unpack_from('<7I',b,off);starts=off+header[1]
    count=struct.unpack_from('<I',b,starts)[0];fixups={};formats=set()
    for index in range(count):
        rel=struct.unpack_from('<I',b,starts+4+index*4)[0]
        if not rel:continue
        s=starts+rel;size,pageSize,fmt=struct.unpack_from('<IHH',b,s)
        segOffset=struct.unpack_from('<Q',b,s+8)[0];pages=struct.unpack_from('<H',b,s+20)[0]
        assert fmt in [1,12],fmt
        formats.add(fmt)
        for page in range(pages):
            first=struct.unpack_from('<H',b,s+22+page*2)[0]
            if first==65535:continue
            assert not (first&0x8000),'unexpected multistart page'
            loc=segments[index]['fileoff']+page*pageSize+first
            visited=set()
            while True:
                assert loc not in visited;visited.add(loc)
                value=struct.unpack_from('<Q',b,loc)[0]
                auth=bool(value>>63);bind=bool((value>>62)&1);nxt=(value>>51)&2047
                item={'fileOffset':loc,'value':hex(value),'auth':auth,'bind':bind,
                      'key':(value>>49)&3 if auth else None,
                      'addressDiscriminated':bool((value>>48)&1) if auth else None,
                      'diversity':(value>>32)&65535 if auth else None,
                      'target':value&0xffffffff if auth and not bind else None}
                fixups[loc]=item
                if not nxt:break
                loc+=nxt*8
    imageBase=next(x['vmaddr'] for x in segments if x['fileoff']==0 and x['filesize']>0)
    records=[]
    for name,deltas in targets.items():
        for slot,delta in enumerate(deltas):
            va=syms[name]+delta
            seg=next(x for x in segments if x['vmaddr']<=va<x['vmaddr']+x['filesize'])
            loc=seg['fileoff']+va-seg['vmaddr'];item=fixups.get(loc)
            assert item is not None,(name,delta,loc)
            vtable,addend=vtableTargets[name][slot]
            expectedTarget=syms[vtable]+addend-imageBase
            if item['auth'] and not item['bind']:
                assert item['target']==expectedTarget,(name,delta,item,expectedTarget)
            records.append({'symbol':name,'delta':delta,'expectedTargetSymbol':vtable,
                            'expectedTargetOffset':addend,'expectedImageOffset':expectedTarget,'fixup':item})
    return {'sha256':hashlib.sha256(b).hexdigest(),'subtype':hex(h[2]),'pointerFormats':sorted(formats),'vptrs':records,
            'authRebases':sum(x['auth'] and not x['bind'] for x in fixups.values()),'chainSlots':len(fixups)}

def save_results():
    (out/'results.json').write_text(json.dumps({'compiler':str(compiler),'compilerSHA256':hashlib.sha256(compiler.read_bytes()).hexdigest(),
                                               'fixtureSHA256':hashlib.sha256(fixture.read_bytes()).hexdigest(),
                                               'expect':a.expect,'checks':checks,'linkChecks':linkChecks},indent=2))

for arch in ['arm64','arm64e']:
    for opt in ['0','2']:
        base=out/(arch+'-O'+opt)
        common=[str(compiler),'-target',arch+'-apple-ios14.0','-std=c++17',
                '-fPIC','-fno-rtti','-fno-exceptions','-O'+opt,str(fixture)]
        for kind,flags,suffix in [('object',['-c'],'.o'),('ir',['-S','-emit-llvm'],'.ll'),('asm',['-S'],'.s')]:
            cmd=common+flags+['-o',str(base.with_suffix(suffix))]
            r=subprocess.run(cmd,capture_output=True)
            (out/(base.name+'-'+kind+'-stdout.log')).write_bytes(r.stdout)
            (out/(base.name+'-'+kind+'-stderr.log')).write_bytes(r.stderr)
            assert r.returncode==0 and not r.stderr,(cmd,r.returncode,r.stderr)
        info=inspect(base.with_suffix('.o'));ir=base.with_suffix('.ll').read_text();asm=base.with_suffix('.s').read_text()
        arm64Unchanged=None
        if a.baseline_dir and arch=='arm64':
            original=a.baseline_dir.resolve()/base.with_suffix('.o').name
            arm64Unchanged=original.read_bytes()==base.with_suffix('.o').read_bytes()
            assert arm64Unchanged,('arm64 object bytes changed',original,base.with_suffix('.o'))
        signed=[]
        for item in info['vptrs']:
            rels=item['relocations']
            valid=len(rels)==1 and rels[0]['type']==11 and rels[0]['key']==2 and not rels[0]['addressDiscriminated'] and rels[0]['diversity']==0
            signed.append(valid)
        expectedSigned=arch=='arm64e' and a.expect=='fixed'
        assert all(x==expectedSigned for x in signed),(arch,opt,a.expect,info['vptrs'])
        # The explicit nontrivial constructor must remain dynamically initialized.
        assert '@llvm.global_ctors' in ir
        if arch=='arm64e':
            assert '@llvm.ptrauth.sign' in ir
            assert 'ptrauth_abi_version 0' in asm
        checks.append({'arch':arch,'optimization':opt,'expected':a.expect,'passed':True,
                       'constantVptrsSigned':sum(signed),'constantVptrsChecked':len(signed),
                       'dynamicConstructorPresent':True,'arm64ObjectBytesUnchanged':arm64Unchanged,'inspection':info})
        save_results()
        if a.linker and arch=='arm64e':
            assert a.sdk
            for osVersion,fmt in [('14.0',1),('15.0',12)]:
                dest=out/(base.name+'-ios'+osVersion+'.dylib')
                cmd=[str(a.linker.resolve()),'-flavor','darwin','-arch','arm64e','-arch_errors_fatal','-dylib',
                     '-platform_version','ios',osVersion,'16.5','-syslibroot',str(a.sdk.resolve()),'-lSystem',
                     str(base.with_suffix('.o')),'-o',str(dest)]
                r=subprocess.run(cmd,capture_output=True)
                (out/(dest.stem+'-link-stdout.log')).write_bytes(r.stdout)
                (out/(dest.stem+'-link-stderr.log')).write_bytes(r.stderr)
                assert r.returncode==0 and not r.stderr,(cmd,r.returncode,r.stderr)
                chain=inspect_chains(dest)
                assert chain['subtype']=='0x80000002' and chain['pointerFormats']==[fmt]
                for item in chain['vptrs']:
                    fix=item['fixup']
                    expected=a.expect=='fixed'
                    assert fix['auth']==expected,(item,a.expect)
                    if expected:
                        assert not fix['bind'] and fix['key']==2 and fix['diversity']==0 and not fix['addressDiscriminated'],item
                linkChecks.append({'arch':arch,'optimization':opt,'iOS':osVersion,'command':cmd,'exit':r.returncode,
                                   'linkerSHA256':hashlib.sha256(a.linker.read_bytes()).hexdigest(),'passed':True,'inspection':chain})
                save_results()
print(json.dumps([{'arch':r['arch'],'O':r['optimization'],'signed':r['constantVptrsSigned'],'checked':r['constantVptrsChecked'],'expect':a.expect} for r in checks],indent=2))
