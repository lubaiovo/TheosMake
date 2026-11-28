package main

import (
	"debug/macho"
	"encoding/binary"
	"reflect"
	"strings"
	"testing"
)

func TestMachOArchitecturePointerAuthentication(t *testing.T) {
	for _, test := range []struct {
		name              string
		cpu               macho.Cpu
		subtype           uint32
		architecture      string
		versioned, kernel bool
		version           uint32
	}{
		{"arm64", macho.CpuArm64, 0, "arm64", false, false, 0},
		{"arm64-v8", macho.CpuArm64, 1, "arm64", false, false, 0},
		{"legacy-arm64e", macho.CpuArm64, 2, "arm64e", false, false, 0},
		{"userland-v0", macho.CpuArm64, 0x80000002, "arm64e", true, false, 0},
		{"userland-v1", macho.CpuArm64, 0x81000002, "arm64e", true, false, 1},
		{"kernel-v2", macho.CpuArm64, 0xc2000002, "arm64e", true, true, 2},
		{"four-bit-abi", macho.CpuArm64, 0xcf000002, "arm64e", true, true, 15},
		{"capabilities-without-version-flag", macho.CpuArm64, 0x0f000002, "arm64e", false, false, 15},
		{"unrelated-capability-bit", macho.CpuArm64, 0xa1000002, "arm64e", true, false, 1},
		{"x1-is-not-arm64e", macho.CpuArm64, 12, "arm64", false, false, 0},
		{"cpu-type-not-subtype-alone", macho.CpuAmd64, 0x80000002, "x86_64", false, false, 0},
	} {
		t.Run(test.name, func(t *testing.T) {
			architecture, abi := machOArchitecture(test.cpu, test.subtype)
			if architecture != test.architecture {
				t.Fatalf("architecture = %q, want %q", architecture, test.architecture)
			}
			if architecture != "arm64e" {
				if abi != nil {
					t.Fatal("non-arm64e CPU acquired pointer-authentication ABI metadata")
				}
				return
			}
			if abi["versioned"] != test.versioned || abi["kernel"] != test.kernel || abi["abiVersion"] != test.version || abi["capabilityBits"] != test.subtype&0xff000000 {
				t.Fatalf("unexpected ABI decode: %#v", abi)
			}
		})
	}
}

// These are standalone dyld metadata records, not forged Mach-O headers or
// modifications to any compiler output. Real linking is verified separately.
func chainedMetadataFixture(order binary.ByteOrder, pointerFormat uint16, importFormat uint32) ([]byte, []*macho.Segment, uint32, uint32) {
	const offset = uint32(0x3000)
	width := map[uint32]uint32{1: 4, 2: 8, 3: 16}[importFormat]
	symbols := uint32(96) + width
	payload := make([]byte, symbols+8)
	order.PutUint32(payload[4:], 32)
	order.PutUint32(payload[8:], 96)
	order.PutUint32(payload[12:], symbols)
	order.PutUint32(payload[16:], 1)
	order.PutUint32(payload[20:], importFormat)
	order.PutUint32(payload[32:], 3)
	order.PutUint32(payload[40:], 16) // __DATA's starts are relative to starts_in_image.
	order.PutUint32(payload[48:], 32)
	order.PutUint16(payload[52:], 0x1000)
	order.PutUint16(payload[54:], pointerFormat)
	order.PutUint64(payload[56:], 0x1000)
	order.PutUint16(payload[68:], 1)
	order.PutUint16(payload[70:], 0x20)
	order.PutUint32(payload[96:], 1) // library ordinal 1, symbol name offset zero.
	copy(payload[symbols:], "_sample\x00")
	data := make([]byte, 0x4000)
	copy(data[offset:], payload)
	segments := []*macho.Segment{
		{SegmentHeader: macho.SegmentHeader{Name: "__TEXT", Addr: 0x100000000, Memsz: 0x1000, Offset: 0, Filesz: 0x1000}},
		{SegmentHeader: macho.SegmentHeader{Name: "__DATA", Addr: 0x100001000, Memsz: 0x1000, Offset: 0x1000, Filesz: 0x1000}},
		{SegmentHeader: macho.SegmentHeader{Name: "__LINKEDIT", Addr: 0x100002000, Memsz: 0x1000, Offset: 0x3000, Filesz: 0x1000}},
	}
	return data, segments, offset, uint32(len(payload))
}

func TestChainedFixupARM64eFormatsAndImportWidths(t *testing.T) {
	for _, order := range []binary.ByteOrder{binary.LittleEndian, binary.BigEndian} {
		for _, format := range []uint16{1, 12} {
			for _, imports := range []uint32{1, 2, 3} {
				data, segments, offset, size := chainedMetadataFixture(order, format, imports)
				result, err := inspectChainedFixups(data, offset, size, order, segments)
				if err != nil {
					t.Fatalf("%v format %d imports %d: %v", order, format, imports, err)
				}
				if result["metadataBoundsValid"] != true || result["pointerChainsValidated"] != false || result["symbolNamesValidated"] != true {
					t.Fatalf("incorrect validation scope: %#v", result)
				}
				if !reflect.DeepEqual(result["pointerFormats"], []uint16{format}) {
					t.Fatalf("pointer formats: %#v", result["pointerFormats"])
				}
				rows := result["segments"].([]map[string]any)
				if len(rows) != 3 || rows[0]["hasFixups"] != false || rows[2]["hasFixups"] != false || rows[1]["pointerFormat"] != format || rows[1]["pageCount"] != uint16(1) || rows[1]["segmentOffset"] != uint64(0x1000) || rows[1]["pointerFormatName"] == "" || !reflect.DeepEqual(rows[1]["pageStarts"], []uint16{0x20}) {
					t.Fatalf("segment metadata differs: %#v", rows)
				}
			}
		}
	}
}

func TestChainedFixupOptionalMetadata(t *testing.T) {
	order := binary.LittleEndian
	t.Run("stub-without-payload", func(t *testing.T) {
		result, err := inspectChainedFixups(nil, 0, 0, order, nil)
		if err != nil || result["hasPayload"] != false {
			t.Fatalf("zeroed stub command: %#v %v", result, err)
		}
	})
	t.Run("no-imports-or-fixup-segments", func(t *testing.T) {
		data, segments, offset, size := chainedMetadataFixture(order, 12, 1)
		payload := data[offset : offset+size]
		order.PutUint32(payload[16:], 0)
		order.PutUint32(payload[32:], 0) // A producer may omit trailing segments with no starts.
		result, err := inspectChainedFixups(data, offset, size, order, segments)
		if err != nil || len(result["pointerFormats"].([]uint16)) != 0 {
			t.Fatalf("empty metadata: %#v %v", result, err)
		}
	})
	t.Run("compressed-symbols-are-explicitly-unvalidated", func(t *testing.T) {
		data, segments, offset, size := chainedMetadataFixture(order, 12, 1)
		order.PutUint32(data[offset+24:], 1)
		order.PutUint32(data[offset+96:], 0xfffffe01) // Refers to a decompressed pool, not the on-disk tail.
		result, err := inspectChainedFixups(data, offset, size, order, segments)
		if err != nil || result["symbolNamesValidated"] != false || result["metadataBoundsValid"] != true {
			t.Fatalf("compressed symbols: %#v %v", result, err)
		}
	})
	t.Run("none-page-does-not-require-file-backed-pointer", func(t *testing.T) {
		data, segments, offset, size := chainedMetadataFixture(order, 1, 1)
		segments[1].Filesz = 0
		order.PutUint16(data[offset+70:], 0xffff)
		if _, err := inspectChainedFixups(data, offset, size, order, segments); err != nil {
			t.Fatal(err)
		}
	})
	t.Run("multi-start-overflow-list", func(t *testing.T) {
		data, segments, offset, size := chainedMetadataFixture(order, 3, 1)
		order.PutUint16(data[offset+70:], 0x8001)
		order.PutUint16(data[offset+72:], 0x20)
		order.PutUint16(data[offset+74:], 0x8040)
		result, err := inspectChainedFixups(data, offset, size, order, segments)
		if err != nil {
			t.Fatal(err)
		}
		row := result["segments"].([]map[string]any)[1]
		if row["pagesWithMultipleStarts"] != uint32(1) {
			t.Fatalf("multi-start metadata: %#v", row)
		}
	})
}

func TestChainedFixupMalformedBoundaries(t *testing.T) {
	order := binary.LittleEndian
	for _, test := range []struct {
		name, want string
		mutate     func([]byte, []*macho.Segment, *uint32, *uint32)
	}{
		{"zero-offset-nonzero-size", "payload bounds", func(_ []byte, _ []*macho.Segment, o, s *uint32) { *o = 0 }},
		{"uint32-offset-wrap", "payload bounds", func(_ []byte, _ []*macho.Segment, o, s *uint32) { *o = 0xfffffff0; *s = 0x80 }},
		{"short-header", "payload bounds", func(_ []byte, _ []*macho.Segment, o, s *uint32) { *s = 27 }},
		{"unknown-version", "unsupported version", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p, 1) }},
		{"unknown-import-format", "imports format", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[20:], 4) }},
		{"unknown-symbol-format", "symbols format", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[24:], 2) }},
		{"starts-overlap-header", "header/table", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[4:], 24) }},
		{"starts-outside-payload", "header/table", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[4:], 0xffffffff) }},
		{"imports-count-overflow", "imports bounds", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[16:], 0xffffffff) }},
		{"symbols-outside-payload", "header/table", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[12:], 0xffffffff) }},
		{"segment-count-exceeds-loads", "segment count", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[32:], 4) }},
		{"segment-table-count-overflow", "segment count", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[32:], 0xffffffff) }},
		{"starts-in-offset-table", "starts bounds", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[40:], 4) }},
		{"starts-beyond-imports", "starts bounds", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[40:], 0xffffffff) }},
		{"segment-size-overflow", "size/page table", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[48:], 0xfffffffe) }},
		{"short-page-table", "size/page table", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[68:], 6) }},
		{"odd-segment-size", "size/page table", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[48:], 31) }},
		{"unknown-pointer-format", "pointer format", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[54:], 13) }},
		{"invalid-page-size", "page size", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[52:], 3) }},
		{"mismatched-vm-offset", "VM offset", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint64(p[56:], 0xffffffffffffffff) }},
		{"segment-file-range-overflow", "file bounds", func(_ []byte, g []*macho.Segment, o, s *uint32) { g[1].Offset = 0xfffffffffffffff0 }},
		{"segment-file-size-overflow", "file bounds", func(_ []byte, g []*macho.Segment, o, s *uint32) { g[1].Filesz = 0xffffffffffffffff }},
		{"page-start-beyond-filesize", "file-backed page", func(_ []byte, g []*macho.Segment, o, s *uint32) { g[1].Filesz = 0x24 }},
		{"page-start-crosses-page", "file-backed page", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[70:], 0xffc) }},
		{"pages-exceed-vm", "pages exceed", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[68:], 2) }},
		{"multi-start-points-into-pages", "multi-start index", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[70:], 0x8000) }},
		{"multi-start-index-outside", "multi-start index", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[70:], 0x8005) }},
		{"multi-start-no-terminator", "unterminated multi-start", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint16(p[70:], 0x8001) }},
		{"multi-start-crosses-page", "multi-start outside", func(p []byte, _ []*macho.Segment, o, s *uint32) {
			order.PutUint16(p[70:], 0x8001)
			order.PutUint16(p[72:], 0x8fff)
		}},
		{"import-name-outside-symbols", "symbol name", func(p []byte, _ []*macho.Segment, o, s *uint32) { order.PutUint32(p[96:], 8<<9) }},
		{"unterminated-import-name", "symbol name", func(p []byte, _ []*macho.Segment, o, s *uint32) { p[107] = 'x' }},
	} {
		t.Run(test.name, func(t *testing.T) {
			data, segments, offset, size := chainedMetadataFixture(order, 12, 1)
			test.mutate(data[offset:offset+size], segments, &offset, &size)
			if _, err := inspectChainedFixups(data, offset, size, order, segments); err == nil || !strings.Contains(err.Error(), test.want) {
				t.Fatalf("want error containing %q, got %v", test.want, err)
			}
		})
	}
	t.Run("reserved-addend64-import-bits", func(t *testing.T) {
		data, segments, offset, size := chainedMetadataFixture(order, 12, 3)
		order.PutUint64(data[offset+96:], 1<<17)
		if _, err := inspectChainedFixups(data, offset, size, order, segments); err == nil || !strings.Contains(err.Error(), "reserved import bits") {
			t.Fatalf("reserved bits: %v", err)
		}
	})
}

func TestChainedFixupEveryTruncationFails(t *testing.T) {
	data, segments, offset, size := chainedMetadataFixture(binary.LittleEndian, 12, 1)
	for truncated := uint32(0); truncated < size; truncated++ {
		if _, err := inspectChainedFixups(data[:uint64(offset)+uint64(truncated)], offset, size, binary.LittleEndian, segments); err == nil {
			t.Fatalf("accepted payload truncated at %d", truncated)
		}
	}
}
