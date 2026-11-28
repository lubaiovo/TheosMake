package main

import (
	"os"
	"strings"
)

func quoteDarwinResponseArg(arg string) string {
	return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(arg) + `"`
}

// Expanded response arguments may exceed Windows' process command-line limit.
// Keep the flavor outside the file; MachOOptTable reads its GNU-quoted content.
func darwinLinkerCommandArgs(args []string) ([]string, func(), error) {
	size := 0
	for _, arg := range args {
		size += len(arg)*2 + 3
	}
	if size < 24000 {
		return args, func() {}, nil
	}
	file, err := os.CreateTemp("", "theosmake-link-*.rsp")
	if err != nil {
		return nil, nil, err
	}
	cleanup := func() { os.Remove(file.Name()) }
	var body strings.Builder
	for _, arg := range args[2:] {
		body.WriteString(quoteDarwinResponseArg(arg))
		body.WriteByte('\n')
	}
	_, writeErr := file.WriteString(body.String())
	closeErr := file.Close()
	if writeErr != nil {
		cleanup()
		return nil, nil, writeErr
	}
	if closeErr != nil {
		cleanup()
		return nil, nil, closeErr
	}
	return []string{"-flavor", "darwin", "@" + file.Name()}, cleanup, nil
}
