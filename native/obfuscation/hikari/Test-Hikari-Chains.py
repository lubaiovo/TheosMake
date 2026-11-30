"""Link/sign arm64e Hikari objects and validate final authenticated fixups.

This checks on-disk structures; it does not execute the dylib on an iPhone.
"""
from pathlib import Path
import argparse, hashlib, json, re, struct, subprocess

def inspect_chains(path, linkmap):
    b = path.read_bytes()
    header = struct.unpack_from('<8I', b)
    assert header[0] == 0xfeedfacf
    position = 32
    segments, sections, symbols, fixups = [], [], {}, {}
    symtab = chained = None
    for _ in range(header[4]):
        command, size = struct.unpack_from('<II', b, position)
        if command == 0x19:
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from('<4Q', b, position + 24)
            name = b[position + 8:position + 24].rstrip(b'\0').decode()
            segments.append(dict(name=name, vmaddr=vmaddr, vmsize=vmsize,
                                 fileoff=fileoff, filesize=filesize))
            for index in range(struct.unpack_from('<I', b, position + 64)[0]):
                off = position + 72 + index * 80
                section_name = b[off:off + 16].rstrip(b'\0').decode()
                addr, length = struct.unpack_from('<QQ', b, off + 32)
                sections.append(dict(name=section_name, segment=name, address=addr, size=length))
        elif command == 2:
            symtab = struct.unpack_from('<4I', b, position + 8)
        elif command == 0x80000034:
            chained = struct.unpack_from('<II', b, position + 8)
        position += size
    assert symtab and chained
    symoff, count, stroff, _ = symtab
    for index in range(count):
        strindex, kind, section, desc, value = struct.unpack_from('<IBBHQ', b, symoff + index * 16)
        if strindex:
            start = stroff + strindex
            name = b[start:b.index(b'\0', start)].decode()
            symbols[name] = value
    fixoff, _ = chained
    starts = fixoff + struct.unpack_from('<7I', b, fixoff)[1]
    count = struct.unpack_from('<I', b, starts)[0]
    formats = set()
    for index in range(count):
        relative = struct.unpack_from('<I', b, starts + 4 + index * 4)[0]
        if not relative:
            continue
        off = starts + relative
        size, pagesize, fmt = struct.unpack_from('<IHH', b, off)
        pagecount = struct.unpack_from('<H', b, off + 20)[0]
        assert fmt in (1, 12)
        formats.add(fmt)
        for page in range(pagecount):
            first = struct.unpack_from('<H', b, off + 22 + page * 2)[0]
            if first == 0xffff:
                continue
            assert not first & 0x8000, 'unexpected multi-start page'
            location = segments[index]['fileoff'] + page * pagesize + first
            seen = set()
            while True:
                assert location not in seen
                seen.add(location)
                raw = struct.unpack_from('<Q', b, location)[0]
                auth, bind = bool(raw >> 63), bool((raw >> 62) & 1)
                nxt = (raw >> 51) & 2047
                fixups[location] = dict(raw=hex(raw), auth=auth, bind=bind,
                                       key=((raw >> 49) & 3) if auth else None,
                                       addrDiv=bool((raw >> 48) & 1) if auth else None,
                                       diversity=((raw >> 32) & 65535) if auth else None,
                                       target=(raw & 0xffffffff) if auth and not bind else
                                       ((raw & ((1 << 43) - 1)) if not bind else None))
                if not nxt:
                    break
                location += nxt * 8
    imagebase = next(s['vmaddr'] for s in segments if s['fileoff'] == 0 and s['filesize'])

    def file_offset(value):
        seg = next(s for s in segments if s['vmaddr'] <= value < s['vmaddr'] + s['filesize'])
        return seg['fileoff'] + value - seg['vmaddr']

    vptr_name = '__ZL18HikariConstantVptr'
    vtable_name = '__ZTV11VTableProbe'
    vptr = fixups[file_offset(symbols[vptr_name])]
    assert vptr['auth'] and not vptr['bind']
    assert vptr['key'] == 2 and not vptr['addrDiv'] and vptr['diversity'] == 0
    assert vptr['target'] == symbols[vtable_name] + 16 - imagebase
    branch_tables = []
    for line in linkmap.read_text().splitlines():
        match = re.match(r'^(0x[0-9A-Fa-f]+)\s+(0x[0-9A-Fa-f]+)\s+\[\s*\d+\]\s+(\S+)$', line)
        if not match or '__theos_hikari_branch_table' not in match[3]:
            continue
        address, length, name = int(match[1], 16), int(match[2], 16), match[3]
        stop = address + length
        slots = []
        for value in range(address, stop, 8):
            item = fixups.get(file_offset(value))
            assert item and not item['auth'] and not item['bind'], (name, value, item)
            # Block addresses use raw code pointers with ordinary `br`, as in
            # this pinned Clang's GetAddrOfLabel/GetIndirectGotoBlock lowering.
            target = item['target']
            if next(iter(formats)) == 12:
                target += imagebase
            assert any(s['name'] == '__text' and s['address'] <= target < s['address'] + s['size'] for s in sections), item
            slots.append(item)
        branch_tables.append(dict(symbol=name, slots=slots))
    assert branch_tables
    return dict(subtype=header[2], pointerFormats=sorted(formats), constantVptr=vptr,
                branchTables=branch_tables, chainSlots=len(fixups),
                authenticatedSlots=sum(f['auth'] for f in fixups.values()),
                sha256=hashlib.sha256(b).hexdigest())

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--objects', type=Path, required=True)
    parser.add_argument('--linker', type=Path, required=True)
    parser.add_argument('--sdk', type=Path, required=True)
    parser.add_argument('--ldid', type=Path, required=True)
    parser.add_argument('--helper', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    records = []
    for opt in (0, 2):
        obj = args.objects / f'ios-arm64e-O{opt}.o'
        for version, fmt in (('14.0', 1), ('15.0', 12)):
            output = args.out / f'hikari-O{opt}-ios{version}.dylib'
            linkmap = output.with_suffix('.map')
            cmd = [str(args.linker), '-flavor', 'darwin', '-arch', 'arm64e', '-arch_errors_fatal', '-dylib',
                   '-platform_version', 'ios', version, '16.4', '-syslibroot', str(args.sdk),
                   '-lSystem', '-lc++', '-framework', 'Foundation', '-framework', 'CoreFoundation',
                   str(obj), '-o', str(output), '-map', str(linkmap)]
            subprocess.run(cmd, check=True, capture_output=True)
            subprocess.run([str(args.ldid), '-S', str(output)], check=True, capture_output=True)
            inspected = json.loads(subprocess.run([str(args.helper), 'inspect-macho', str(output)],
                                                 check=True, capture_output=True).stdout)
            arch = inspected['architectures'][0]
            assert arch['subtype'] == 0x80000002
            assert arch['pointerAuthentication']['versioned']
            assert arch['pointerAuthentication']['abiVersion'] == 0
            assert arch['chainedFixups']['pointerFormats'] == [fmt]
            assert arch['signed'] and arch['signature']['pageHashesValid']
            chains = inspect_chains(output, linkmap)
            assert chains['subtype'] == 0x80000002 and chains['pointerFormats'] == [fmt]
            records.append(dict(optimization=opt, iOS=version, objectSHA256=hashlib.sha256(obj.read_bytes()).hexdigest(),
                                helperInspection=inspected, chainInspection=chains))
    record = dict(schema=1, linkerSHA256=hashlib.sha256(args.linker.read_bytes()).hexdigest(),
                  records=records, scope='Final Mach-O structure, authenticated fixups and ad-hoc signature integrity; no iPhone execution')
    (args.out / 'results.json').write_text(json.dumps(record, indent=2), encoding='utf8')
    print(json.dumps([dict(O=r['optimization'], iOS=r['iOS'], fmt=r['chainInspection']['pointerFormats'],
                           constVptrKey=r['chainInspection']['constantVptr']['key'],
                           branchTables=len(r['chainInspection']['branchTables']),
                           signatureValid=r['helperInspection']['architectures'][0]['signature']['pageHashesValid'])
                      for r in records], indent=2))

if __name__ == '__main__':
    main()
