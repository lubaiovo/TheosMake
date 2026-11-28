package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
)

func main() {
	headless := flag.Bool("install", false, "Install without opening the GUI")
	verify := flag.Bool("verify-package", false, "Verify the appended offline package")
	detect := flag.Bool("detect", false, "Detect an existing environment without installing")
	dest := flag.String("destination", defaultDestination(), "Installation directory")
	noEnv := flag.Bool("no-environment", false, "Do not modify user environment")
	noDesktop := flag.Bool("no-desktop-shortcut", true, "Do not create desktop shortcut (default)")
	desktop := flag.String("desktop-directory", "", "Optional desktop directory for managed deployments")
	keep := flag.Bool("keep-payload", false, "Keep the temporary payload for diagnostics")
	result := flag.String("result", "", "Write a JSON result file")
	flag.Parse()
	var err error
	var detection *environmentDetection
	if *detect {
		r := detectEnvironment(context.Background())
		detection = &r
		data, _ := json.MarshalIndent(r, "", "  ")
		fmt.Println(string(data))
	} else if *verify {
		var p *packageReader
		p, err = openPackage()
		if err == nil {
			err = p.verify(context.Background(), func(int) {})
			p.file.Close()
		}
	} else if *headless {
		err = install(context.Background(), installOptions{Destination: *dest, NoEnvironment: *noEnv, NoDesktopShortcut: *noDesktop, KeepPayload: *keep, DesktopDirectory: *desktop}, func(p installProgress) {
			fmt.Printf("[%d%%] %s %s\n", p.Percent, p.Phase, p.Detail)
		})
	} else {
		err = runGUI()
	}
	if *result != "" {
		r := map[string]any{"success": err == nil, "destination": *dest}
		if detection != nil {
			r["detection"] = detection
		}
		if err != nil {
			r["error"] = err.Error()
		}
		data, _ := json.MarshalIndent(r, "", "  ")
		if e := os.WriteFile(*result, data, 0600); e != nil && err == nil {
			err = e
		}
	}
	if err != nil {
		if !*headless && !*verify && !*detect {
			uiBox(0, "TheosMake 安装器", err.Error())
		}
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
