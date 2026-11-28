package main

import (
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf16"
)

const (
	maxDarwinResponseDepth = 32
	maxDarwinResponseFiles = 4096
	maxDarwinResponseBytes = 16 << 20
	maxDarwinResponseArgs  = 256 << 10
)

type darwinResponseFile struct {
	path string
	info os.FileInfo
}

type darwinResponseExpansion struct {
	args   []string
	active []darwinResponseFile
	bytes  int64
	files  int
}

// MachOOptTable::parse in the pinned LLD calls ExpandResponseFiles with
// TokenizeGNUCommandLine, including on Windows. ExpansionContext defaults to
// RelativeNames=false, so nested @files resolve against cwd, not their parent
// response file. These limits additionally bound accidental expansion storms.
func expandDarwinResponseFiles(args []string) ([]string, error) {
	expansion := darwinResponseExpansion{args: make([]string, 0, len(args))}
	if err := expansion.expand(args); err != nil {
		return nil, err
	}
	return expansion.args, nil
}

func (e *darwinResponseExpansion) expand(args []string) error {
	for _, arg := range args {
		if !strings.HasPrefix(arg, "@") {
			if err := e.append(arg); err != nil {
				return err
			}
			continue
		}
		path, err := filepath.Abs(arg[1:])
		if err != nil {
			return fmt.Errorf("resolve Darwin response file %q: %w", arg[1:], err)
		}
		info, err := os.Stat(path)
		if os.IsNotExist(err) {
			// LLD leaves missing @file arguments untouched. In particular,
			// @rpath/... can be a legitimate install-name or rpath value.
			if err := e.append(arg); err != nil {
				return err
			}
			continue
		}
		if err != nil {
			return fmt.Errorf("stat Darwin response file %q: %w", path, err)
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("Darwin response file %q is not a regular file", path)
		}
		if len(e.active) >= maxDarwinResponseDepth {
			return fmt.Errorf("Darwin response file expansion exceeds depth limit %d", maxDarwinResponseDepth)
		}
		if e.files >= maxDarwinResponseFiles {
			return fmt.Errorf("Darwin response file expansion exceeds file limit %d", maxDarwinResponseFiles)
		}
		file, err := os.Open(path)
		if err != nil {
			return fmt.Errorf("open Darwin response file %q: %w", path, err)
		}
		// Compare actual open-file identities, covering symlinks and hard links
		// as well as spelling and case differences in an active include chain.
		openedInfo, err := file.Stat()
		if err != nil {
			file.Close()
			return fmt.Errorf("stat open Darwin response file %q: %w", path, err)
		}
		if !openedInfo.Mode().IsRegular() {
			file.Close()
			return fmt.Errorf("Darwin response file %q is not a regular file", path)
		}
		for _, active := range e.active {
			if os.SameFile(openedInfo, active.info) {
				file.Close()
				return fmt.Errorf("recursive Darwin response file expansion: %q includes %q", active.path, path)
			}
		}
		remaining := int64(maxDarwinResponseBytes) - e.bytes
		if openedInfo.Size() > remaining {
			file.Close()
			return fmt.Errorf("Darwin response file expansion exceeds byte limit %d", maxDarwinResponseBytes)
		}
		// Bound the read as well as the stat; the file could grow after stat.
		body, readErr := io.ReadAll(io.LimitReader(file, remaining+1))
		closeErr := file.Close()
		if readErr != nil {
			return fmt.Errorf("read Darwin response file %q: %w", path, readErr)
		}
		if closeErr != nil {
			return fmt.Errorf("close Darwin response file %q: %w", path, closeErr)
		}
		if int64(len(body)) > remaining {
			return fmt.Errorf("Darwin response file expansion exceeds byte limit %d", maxDarwinResponseBytes)
		}
		e.bytes += int64(len(body))
		e.files++
		text, err := decodeDarwinResponse(body)
		if err != nil {
			return fmt.Errorf("decode Darwin response file %q: %w", path, err)
		}
		tokens, err := tokenizeDarwinGNUResponse(text)
		if err != nil {
			return fmt.Errorf("tokenize Darwin response file %q: %w", path, err)
		}
		e.active = append(e.active, darwinResponseFile{path, openedInfo})
		err = e.expand(tokens)
		e.active = e.active[:len(e.active)-1]
		if err != nil {
			return err
		}
	}
	return nil
}

func (e *darwinResponseExpansion) append(arg string) error {
	if len(e.args) >= maxDarwinResponseArgs {
		return fmt.Errorf("Darwin response expansion exceeds argument limit %d", maxDarwinResponseArgs)
	}
	if strings.IndexByte(arg, 0) >= 0 {
		return fmt.Errorf("Darwin response argument contains NUL")
	}
	e.args = append(e.args, arg)
	return nil
}

// LLVM removes an initial UTF-8 BOM, or strictly converts a UTF-16 BOM stream.
// It does not interpret other raw bytes as a Windows ANSI code page.
func decodeDarwinResponse(body []byte) (string, error) {
	if len(body) >= 3 && body[0] == 0xef && body[1] == 0xbb && body[2] == 0xbf {
		return string(body[3:]), nil
	}
	if len(body) < 2 || !((body[0] == 0xff && body[1] == 0xfe) || (body[0] == 0xfe && body[1] == 0xff)) {
		return string(body), nil
	}
	if len(body)%2 != 0 {
		return "", fmt.Errorf("UTF-16 response has an odd byte count")
	}
	var order binary.ByteOrder = binary.LittleEndian
	if body[0] == 0xfe {
		order = binary.BigEndian
	}
	var text strings.Builder
	for at := 2; at < len(body); at += 2 {
		word := order.Uint16(body[at : at+2])
		switch {
		case word >= 0xd800 && word <= 0xdbff:
			if at+4 > len(body) {
				return "", fmt.Errorf("UTF-16 response has an unpaired high surrogate")
			}
			next := order.Uint16(body[at+2 : at+4])
			if next < 0xdc00 || next > 0xdfff {
				return "", fmt.Errorf("UTF-16 response has an unpaired high surrogate")
			}
			text.WriteRune(utf16.DecodeRune(rune(word), rune(next)))
			at += 2
		case word >= 0xdc00 && word <= 0xdfff:
			return "", fmt.Errorf("UTF-16 response has an unpaired low surrogate")
		default:
			text.WriteRune(rune(word))
		}
	}
	return text.String(), nil
}

// This follows LLVM's TokenizeGNUCommandLine, with MarkEOLs=false. In
// particular, backslash escapes the next byte even inside single quotes;
// unmatched quotes consume through EOF, and a trailing backslash is literal.
// No shell expansion, comments, or Windows CommandLineToArgvW rules apply.
func tokenizeDarwinGNUResponse(src string) ([]string, error) {
	var args []string
	var token strings.Builder
	inToken := false
	whitespace := func(c byte) bool { return c == ' ' || c == '\t' || c == '\r' || c == '\n' }
	push := func() error {
		if len(args) >= maxDarwinResponseArgs {
			return fmt.Errorf("Darwin response token count exceeds limit %d", maxDarwinResponseArgs)
		}
		args = append(args, token.String())
		token.Reset()
		return nil
	}
	for i := 0; i < len(src); i++ {
		if !inToken {
			for i < len(src) && whitespace(src[i]) {
				i++
			}
			if i == len(src) {
				break
			}
			inToken = true
		}
		c := src[i]
		if c == '\\' && i+1 < len(src) {
			i++
			token.WriteByte(src[i])
			continue
		}
		if c == '"' || c == '\'' {
			i++
			for i < len(src) && src[i] != c {
				if src[i] == '\\' && i+1 < len(src) {
					i++
				}
				token.WriteByte(src[i])
				i++
			}
			if i == len(src) {
				break
			}
			continue
		}
		if whitespace(c) {
			if err := push(); err != nil {
				return nil, err
			}
			inToken = false
			continue
		}
		token.WriteByte(c)
	}
	if inToken {
		if err := push(); err != nil {
			return nil, err
		}
	}
	return args, nil
}
