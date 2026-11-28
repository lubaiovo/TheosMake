package main

import (
	"reflect"
	"testing"
)

func TestNormalizeBusyboxEnvironment(t *testing.T) {
	cases := []struct {
		name  string
		input []string
		want  []string
	}{
		{"nil", nil, nil},
		{"empty", []string{}, []string{}},
		{
			"canonicalize only known names and preserve all values",
			[]string{`Path=C:\Program Files\tools;C:\Windows`, `ComSpec=C:\Windows\System32\cmd.exe`, `ProgramData=C:\ProgramData`, `MAKEFLAGS= -- ARCHS=arm64\ arm64e`, `mixedCase=C:\keep\this $x\ `, `emptyValue=`},
			[]string{`PATH=C:\Program Files\tools;C:\Windows`, `COMSPEC=C:\Windows\System32\cmd.exe`, `PROGRAMDATA=C:\ProgramData`, `MAKEFLAGS= -- ARCHS=arm64\ arm64e`, `mixedCase=C:\keep\this $x\ `, `emptyValue=`},
		},
		{
			"last known spelling wins",
			[]string{"Path=first", "COMSPEC=first", "pAtH=last", "programdata=", "comSpec=last"},
			[]string{"PATH=last", "PROGRAMDATA=", "COMSPEC=last"},
		},
		{
			"unknown case duplicate uses last spelling",
			[]string{"customName=first", "Other=x", "CUSTOMname=last=with=equals"},
			[]string{"Other=x", "CUSTOMname=last=with=equals"},
		},
		{
			"do not add absent system variables",
			[]string{"OnlyThis=value", `MAKEFLAGS=ARCHS=arm64\ arm64e`},
			[]string{"OnlyThis=value", `MAKEFLAGS=ARCHS=arm64\ arm64e`},
		},
		{
			"preserve malformed entries for process validation",
			[]string{"bad", "=bad", "", "bad", "Path="},
			[]string{"bad", "=bad", "", "bad", "PATH="},
		},
		{
			"drive current directory variables",
			[]string{`=C:=C:\old`, `=D:=D:\data`, `=c:=C:\new dir`, "Path=C:\\tools"},
			[]string{`=D:=D:\data`, `=c:=C:\new dir`, "PATH=C:\\tools"},
		},
		{
			"preserve unicode and whitespace",
			[]string{"ProgramData=C:\\用户\\资料 ", "小写Name=字面量\\ $ \t\r\n", "Path=", "ComSpec="},
			[]string{"PROGRAMDATA=C:\\用户\\资料 ", "小写Name=字面量\\ $ \t\r\n", "PATH=", "COMSPEC="},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			before := append([]string(nil), tc.input...)
			got := normalizeBusyboxEnvironment(tc.input)
			if !reflect.DeepEqual(got, tc.want) {
				t.Fatalf("got %#v; want %#v", got, tc.want)
			}
			if len(tc.input) > 0 && !reflect.DeepEqual(tc.input, before) {
				t.Fatalf("mutated input: %#v; before %#v", tc.input, before)
			}
			if again := normalizeBusyboxEnvironment(got); !reflect.DeepEqual(again, got) {
				t.Fatalf("not idempotent: %#v; first %#v", again, got)
			}
		})
	}
}
