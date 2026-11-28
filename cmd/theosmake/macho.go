package main

import (
	"bytes"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"debug/macho"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"sort"
)

// Masks and chained-fixup layouts follow llvm/BinaryFormat/MachO.h. The
// cpusubtype capability byte is independent of the low 24-bit architecture.
func machOArchitecture(cpu macho.Cpu, subtype uint32) (string, map[string]any) {
	switch cpu {
	case macho.CpuArm64:
		if subtype&0x00ffffff == 2 {
			return "arm64e", map[string]any{
				"versioned":      subtype&0x80000000 != 0,
				"abiVersion":     (subtype & 0x0f000000) >> 24,
				"kernel":         subtype&0x40000000 != 0,
				"capabilityBits": subtype & 0xff000000,
			}
		}
		return "arm64", nil
	case macho.CpuArm:
		return "arm", nil
	case macho.CpuAmd64:
		return "x86_64", nil
	case macho.Cpu386:
		return "i386", nil
	case macho.CpuPpc:
		return "ppc", nil
	case macho.CpuPpc64:
		return "ppc64", nil
	}
	return cpu.String(), nil
}

func chainedPointerFormat(format uint16) (string, uint64) {
	switch format {
	case 1:
		return "DYLD_CHAINED_PTR_ARM64E", 8
	case 2:
		return "DYLD_CHAINED_PTR_64", 8
	case 3:
		return "DYLD_CHAINED_PTR_32", 4
	case 4:
		return "DYLD_CHAINED_PTR_32_CACHE", 4
	case 5:
		return "DYLD_CHAINED_PTR_32_FIRMWARE", 4
	case 6:
		return "DYLD_CHAINED_PTR_64_OFFSET", 8
	case 7:
		return "DYLD_CHAINED_PTR_ARM64E_KERNEL", 8
	case 8:
		return "DYLD_CHAINED_PTR_64_KERNEL_CACHE", 8
	case 9:
		return "DYLD_CHAINED_PTR_ARM64E_USERLAND", 8
	case 10:
		return "DYLD_CHAINED_PTR_ARM64E_FIRMWARE", 8
	case 11:
		return "DYLD_CHAINED_PTR_X86_64_KERNEL_CACHE", 8
	case 12:
		return "DYLD_CHAINED_PTR_ARM64E_USERLAND24", 8
	}
	return "", 0
}

// inspectChainedFixups validates metadata before dereferencing any offsets.
// It deliberately does not walk encoded pointer chains, resolve imports, or
// claim that dyld will accept or authenticate the binary on a physical device.
func inspectChainedFixups(data []byte, offset, size uint32, order binary.ByteOrder, segments []*macho.Segment) (map[string]any, error) {
	fail := func(message string) (map[string]any, error) {
		return nil, fmt.Errorf("invalid chained fixups: %s", message)
	}
	if offset == 0 && size == 0 {
		// LLVM treats a zeroed command in a dylib stub as no fixups payload.
		return map[string]any{"dataOffset": offset, "dataSize": size, "hasPayload": false}, nil
	}
	if offset == 0 || size < 28 || uint64(offset)+uint64(size) > uint64(len(data)) {
		return fail("payload bounds")
	}
	payload := data[uint64(offset) : uint64(offset)+uint64(size)]
	version, starts := order.Uint32(payload[0:4]), uint64(order.Uint32(payload[4:8]))
	imports, symbols := uint64(order.Uint32(payload[8:12])), uint64(order.Uint32(payload[12:16]))
	importCount, importFormat, symbolFormat := order.Uint32(payload[16:20]), order.Uint32(payload[20:24]), order.Uint32(payload[24:28])
	if version != 0 {
		return fail("unsupported version")
	}
	var importWidth uint64
	switch importFormat {
	case 1:
		importWidth = 4
	case 2:
		importWidth = 8
	case 3:
		importWidth = 16
	default:
		return fail("unsupported imports format")
	}
	if symbolFormat > 1 {
		return fail("unsupported symbols format")
	}
	length := uint64(len(payload))
	if starts < 28 || starts+4 > length || imports < starts+4 || imports > symbols || symbols > length || uint64(importCount)*importWidth > symbols-imports {
		return fail("header/table offsets or imports bounds")
	}
	segmentCount := order.Uint32(payload[starts : starts+4])
	tableEnd := starts + 4 + uint64(segmentCount)*4
	if tableEnd > imports || uint64(segmentCount) > uint64(len(segments)) {
		return fail("segment count or starts table bounds")
	}
	// A name is valid only if its terminating NUL is inside the symbol pool.
	for index := uint32(0); index < importCount; index++ {
		at := imports + uint64(index)*importWidth
		var nameOffset uint64
		if importFormat == 3 {
			word := order.Uint64(payload[at : at+8])
			if word&0x00000000fffe0000 != 0 {
				return fail("reserved import bits")
			}
			nameOffset = word >> 32
		} else {
			nameOffset = uint64(order.Uint32(payload[at:at+4]) >> 9)
		}
		// Offsets address the decompressed pool for symbols_format=1. Keep
		// its structural metadata visible, explicitly without asserting
		// symbol-name validation or guessing its decompression framing.
		if symbolFormat == 0 && (nameOffset >= length-symbols || bytes.IndexByte(payload[symbols+nameOffset:], 0) < 0) {
			return fail("import symbol name bounds or missing terminator")
		}
	}
	var textAddress uint64
	textFound := false
	for _, segment := range segments {
		if segment.Name == "__TEXT" {
			textAddress, textFound = segment.Addr, true
			break
		}
	}
	rows := make([]map[string]any, 0, len(segments))
	formats := map[uint16]bool{}
	previousEnd := tableEnd
	for index, segment := range segments {
		row := map[string]any{"index": index, "name": segment.Name, "hasFixups": false}
		if uint64(index) >= uint64(segmentCount) {
			rows = append(rows, row)
			continue
		}
		relative := uint64(order.Uint32(payload[starts+4+uint64(index)*4 : starts+8+uint64(index)*4]))
		if relative == 0 {
			rows = append(rows, row)
			continue
		}
		at := starts + relative
		if at < previousEnd || at+22 > imports {
			return fail(fmt.Sprintf("segment %d starts bounds or overlap", index))
		}
		infoSize := uint64(order.Uint32(payload[at : at+4]))
		pageSize, pointerFormat := order.Uint16(payload[at+4:at+6]), order.Uint16(payload[at+6:at+8])
		segmentOffset := order.Uint64(payload[at+8 : at+16])
		maxPointer, pageCount := order.Uint32(payload[at+16:at+20]), order.Uint16(payload[at+20:at+22])
		formatName, pointerWidth := chainedPointerFormat(pointerFormat)
		if infoSize < 22+uint64(pageCount)*2 || infoSize%2 != 0 || infoSize > imports-at {
			return fail(fmt.Sprintf("segment %d size/page table bounds", index))
		}
		if formatName == "" || (pageSize != 0x1000 && pageSize != 0x4000) {
			return fail(fmt.Sprintf("segment %d unsupported pointer format or page size", index))
		}
		if !textFound || segment.Addr < textAddress || segmentOffset != segment.Addr-textAddress {
			return fail(fmt.Sprintf("segment %d VM offset does not match load commands", index))
		}
		if segment.Offset > uint64(len(data)) || segment.Filesz > uint64(len(data))-segment.Offset || segment.Filesz > segment.Memsz {
			return fail(fmt.Sprintf("segment %d file bounds", index))
		}
		if pageCount != 0 && uint64(pageCount-1)*uint64(pageSize) >= segment.Memsz {
			return fail(fmt.Sprintf("segment %d pages exceed VM range", index))
		}
		startCount := (infoSize - 22) / 2
		readStart := func(index uint64) uint16 {
			return order.Uint16(payload[at+22+index*2 : at+24+index*2])
		}
		pageStarts := make([]uint16, int(pageCount))
		for i := range pageStarts {
			pageStarts[i] = readStart(uint64(i))
		}
		var fixupPages, multiPages uint32
		validateStart := func(page int, start uint16) bool {
			withinPage := uint64(start)
			withinSegment := uint64(page)*uint64(pageSize) + withinPage
			return withinPage+pointerWidth <= uint64(pageSize) && withinSegment+pointerWidth <= segment.Filesz
		}
		for page, start := range pageStarts {
			if start == 0xffff {
				continue
			}
			fixupPages++
			if start&0x8000 == 0 {
				if !validateStart(page, start) {
					return fail(fmt.Sprintf("segment %d page %d start outside file-backed page", index, page))
				}
				continue
			}
			multiPages++
			// The low 15 bits index the same uint16 page_start array. Its
			// overflow entries follow page_count and end with START_LAST.
			overflow := uint64(start & 0x7fff)
			if overflow < uint64(pageCount) || overflow >= startCount {
				return fail(fmt.Sprintf("segment %d multi-start index bounds", index))
			}
			terminated := false
			for ; overflow < startCount; overflow++ {
				entry := readStart(overflow)
				if !validateStart(page, entry&0x7fff) {
					return fail(fmt.Sprintf("segment %d multi-start outside file-backed page", index))
				}
				if entry&0x8000 != 0 {
					terminated = true
					break
				}
			}
			if !terminated {
				return fail(fmt.Sprintf("segment %d unterminated multi-start list", index))
			}
		}
		row["hasFixups"], row["startsOffset"], row["size"] = true, relative, infoSize
		row["pointerFormat"], row["pointerFormatName"] = pointerFormat, formatName
		row["pageSize"], row["pageCount"], row["pageStarts"] = pageSize, pageCount, pageStarts
		row["segmentOffset"], row["maxValidPointer"] = segmentOffset, maxPointer
		row["pagesWithFixups"], row["pagesWithMultipleStarts"] = fixupPages, multiPages
		rows = append(rows, row)
		formats[pointerFormat] = true
		previousEnd = at + infoSize
	}
	pointerFormats := make([]uint16, 0, len(formats))
	for format := range formats {
		pointerFormats = append(pointerFormats, format)
	}
	sort.Slice(pointerFormats, func(i, j int) bool { return pointerFormats[i] < pointerFormats[j] })
	return map[string]any{
		"dataOffset": offset, "dataSize": size, "hasPayload": true,
		"version": version, "startsOffset": starts, "importsOffset": imports, "symbolsOffset": symbols,
		"importsCount": importCount, "importsFormat": importFormat, "symbolsFormat": symbolFormat,
		"segmentCount": segmentCount, "pointerFormats": pointerFormats, "segments": rows,
		"metadataBoundsValid": true, "pointerChainsValidated": false,
		"symbolNamesValidated": symbolFormat == 0,
	}, nil
}

func verifySignature(data []byte, offset, size uint32) (map[string]any, error) {
	if uint64(offset)+uint64(size) > uint64(len(data)) || size < 12 {
		return nil, errors.New("invalid code signature bounds")
	}
	blob := data[offset : offset+size]
	be := binary.BigEndian
	if be.Uint32(blob[:4]) != 0xfade0cc0 {
		return nil, errors.New("expected embedded signature superblob")
	}
	length, count := be.Uint32(blob[4:8]), be.Uint32(blob[8:12])
	if length > uint32(len(blob)) || uint64(count)*8+12 > uint64(length) {
		return nil, errors.New("invalid signature superblob")
	}
	var directory []byte
	var entitlements string
	for i := uint32(0); i < count; i++ {
		entry := blob[12+i*8 : 20+i*8]
		kind, at := be.Uint32(entry[:4]), be.Uint32(entry[4:])
		if uint64(at)+8 > uint64(length) {
			return nil, errors.New("invalid signature slot")
		}
		n := be.Uint32(blob[at+4 : at+8])
		if n < 8 || uint64(at)+uint64(n) > uint64(length) {
			return nil, errors.New("invalid signature blob length")
		}
		if kind == 0 {
			directory = blob[at : at+n]
		}
		if kind == 5 {
			entitlements = string(blob[at+8 : at+n])
		}
	}
	if len(directory) < 44 || be.Uint32(directory[:4]) != 0xfade0c02 {
		return nil, errors.New("missing code directory")
	}
	hashOffset, identOffset, slots, codeLimit := be.Uint32(directory[16:20]), be.Uint32(directory[20:24]), be.Uint32(directory[28:32]), be.Uint32(directory[32:36])
	hashSize, hashType, pageLog := uint32(directory[36]), directory[37], directory[39]
	if pageLog > 30 || hashSize == 0 || identOffset >= uint32(len(directory)) || uint64(hashOffset)+uint64(slots)*uint64(hashSize) > uint64(len(directory)) || codeLimit > offset {
		return nil, errors.New("invalid code directory ranges")
	}
	pageSize := uint32(1) << pageLog
	if pageLog == 0 {
		pageSize = codeLimit
	}
	if pageSize == 0 {
		return nil, errors.New("empty signed code")
	}
	if uint64(slots) != (uint64(codeLimit)+uint64(pageSize)-1)/uint64(pageSize) {
		return nil, errors.New("invalid code slot count")
	}
	for slot := uint32(0); slot < slots; slot++ {
		start := uint64(slot) * uint64(pageSize)
		end := start + uint64(pageSize)
		if end > uint64(codeLimit) {
			end = uint64(codeLimit)
		}
		page := data[start:end]
		var digest []byte
		switch hashType {
		case 1:
			h := sha1.Sum(page)
			digest = h[:]
		case 2, 3:
			h := sha256.Sum256(page)
			digest = h[:]
		case 4:
			h := sha512.Sum384(page)
			digest = h[:]
		default:
			return nil, fmt.Errorf("unsupported signing hash type %d", hashType)
		}
		if hashSize > uint32(len(digest)) || !bytes.Equal(digest[:hashSize], directory[hashOffset+slot*hashSize:hashOffset+(slot+1)*hashSize]) {
			return nil, fmt.Errorf("code signature hash mismatch at slot %d", slot)
		}
	}
	identifier := directory[identOffset:]
	if end := bytes.IndexByte(identifier, 0); end >= 0 {
		identifier = identifier[:end]
	}
	digest := sha256.Sum256(directory)
	return map[string]any{"pageHashesValid": true, "codeSlots": slots, "codeLimit": codeLimit, "identifier": string(identifier), "hashType": hashType, "codeDirectorySHA256": hex.EncodeToString(digest[:]), "entitlements": entitlements, "trust": "ad-hoc page integrity; not Apple certificate trust"}, nil
}

func inspectThin(data []byte) (map[string]any, error) {
	f, err := macho.NewFile(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	result := map[string]any{"cpu": f.Cpu.String(), "subtype": f.SubCpu, "type": f.Type.String(), "signed": false}
	architecture, pointerAuthentication := machOArchitecture(f.Cpu, f.SubCpu)
	result["architecture"] = architecture
	if pointerAuthentication != nil {
		result["pointerAuthentication"] = pointerAuthentication
	}
	libraries, err := f.ImportedLibraries()
	if err != nil {
		return nil, err
	}
	result["libraries"] = libraries
	var segments []*macho.Segment
	for _, load := range f.Loads {
		if segment, ok := load.(*macho.Segment); ok {
			segments = append(segments, segment)
		}
	}
	var rpaths []string
	hasChainedFixups := false
	for _, load := range f.Loads {
		raw := load.Raw()
		if len(raw) < 8 {
			return nil, errors.New("short Mach-O load command")
		}
		command := f.ByteOrder.Uint32(raw[:4])
		switch command {
		case 0x80000034: // LC_DYLD_CHAINED_FIXUPS, a linkedit_data_command.
			if len(raw) != 16 || hasChainedFixups {
				return nil, errors.New("invalid or duplicate chained fixups command")
			}
			hasChainedFixups = true
			fixups, err := inspectChainedFixups(data, f.ByteOrder.Uint32(raw[8:12]), f.ByteOrder.Uint32(raw[12:16]), f.ByteOrder, segments)
			if err != nil {
				return nil, err
			}
			result["chainedFixups"] = fixups
		case 0xd, 0x8000001c:
			if len(raw) < 12 {
				return nil, errors.New("short Mach-O string command")
			}
			at := f.ByteOrder.Uint32(raw[8:12])
			if uint64(at) >= uint64(len(raw)) {
				return nil, errors.New("invalid load command string offset")
			}
			value := raw[at:]
			if end := bytes.IndexByte(value, 0); end >= 0 {
				value = value[:end]
			}
			if command == 0xd {
				result["installName"] = string(value)
			} else {
				rpaths = append(rpaths, string(value))
			}
		case 0x32:
			if len(raw) < 24 {
				return nil, errors.New("short build version")
			}
			result["platform"] = f.ByteOrder.Uint32(raw[8:12])
			result["minimumOS"] = darwinVersion(f.ByteOrder.Uint32(raw[12:16]))
			result["sdk"] = darwinVersion(f.ByteOrder.Uint32(raw[16:20]))
		case 0x25:
			if len(raw) < 16 {
				return nil, errors.New("short iOS minimum version")
			}
			result["platform"] = uint32(2)
			result["minimumOS"] = darwinVersion(f.ByteOrder.Uint32(raw[8:12]))
		case 0x1d:
			if len(raw) < 16 {
				return nil, errors.New("short code signature command")
			}
			signature, err := verifySignature(data, f.ByteOrder.Uint32(raw[8:12]), f.ByteOrder.Uint32(raw[12:16]))
			if err != nil {
				return nil, err
			}
			result["signed"] = true
			result["signature"] = signature
		}
	}
	result["rpaths"] = rpaths
	return result, nil
}

func darwinVersion(n uint32) string { return fmt.Sprintf("%d.%d.%d", n>>16, (n>>8)&255, n&255) }

func inspectMachO(args []string) (int, error) {
	if len(args) != 1 {
		return 2, errors.New("inspect-macho expects a path")
	}
	data, err := os.ReadFile(args[0])
	if err != nil {
		return 1, err
	}
	var architectures []map[string]any
	if fat, err := macho.NewFatFile(bytes.NewReader(data)); err == nil {
		for _, arch := range fat.Arches {
			if uint64(arch.Offset)+uint64(arch.Size) > uint64(len(data)) {
				return 1, errors.New("invalid fat architecture bounds")
			}
			item, err := inspectThin(data[arch.Offset : arch.Offset+arch.Size])
			if err != nil {
				return 1, err
			}
			architectures = append(architectures, item)
		}
	} else {
		item, err := inspectThin(data)
		if err != nil {
			return 1, err
		}
		architectures = append(architectures, item)
	}
	return 0, printJSON(map[string]any{"path": args[0], "architectures": architectures})
}
