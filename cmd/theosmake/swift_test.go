package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
)

func TestSwiftFramesCRLFAndUTF8(t *testing.T) {
	var input bytes.Buffer
	for _, m := range []swiftMessage{
		{Kind: "began", Name: "compile", Inputs: []string{"目录/逻辑.swift"}},
		{Kind: "finished", Name: "compile", ExitStatus: 1, Output: "逻辑.swift:2: error: broken\n"},
	} {
		body, _ := json.MarshalIndent(m, "", "  ")
		fmt.Fprintf(&input, "%d\r\n%s\r\n", len(body), bytes.ReplaceAll(body, []byte("\n"), []byte("\r\n")))
	}
	var out, diagnostic bytes.Buffer
	code, err := parseSwiftOutput([]string{"0", "-", "arm64e"}, &input, &out, &diagnostic)
	if err != nil || code != 1 || !strings.Contains(out.String(), "目录/逻辑.swift (arm64e)") || !strings.Contains(diagnostic.String(), "error: broken") {
		t.Fatalf("code=%d err=%v out=%q diagnostic=%q", code, err, out.String(), diagnostic.String())
	}
}

func TestSwiftTruncatedFrameFails(t *testing.T) {
	code, err := parseSwiftOutput([]string{"0", "-", "arm64"}, strings.NewReader("100\n{}"), &bytes.Buffer{}, &bytes.Buffer{})
	if code == 0 || err == nil {
		t.Fatalf("truncated frame accepted: %d %v", code, err)
	}
}

func TestSwiftOutputMapPreservesChineseSource(t *testing.T) {
	var out bytes.Buffer
	if err := swiftOutputMap([]string{"C:/build", "1234", "目录/逻辑.swift"}, &out); err != nil {
		t.Fatal(err)
	}
	var m map[string]map[string]string
	if err := json.Unmarshal(out.Bytes(), &m); err != nil {
		t.Fatal(err)
	}
	if m["目录/逻辑.swift"]["object"] != "C:/build/目录/逻辑.swift.1234.o" {
		t.Fatal(m)
	}
}
