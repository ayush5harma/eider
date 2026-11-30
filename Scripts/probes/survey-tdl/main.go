// A stand-in for tdl's sign-in with the same survey prompts tdl 0.20.4 shows
// (app/login/code.go) and no Telegram behind them. It follows the file
// conventions of the shell stand-in in TelegramToolTests, so the sign-in
// tests can run against what survey really prints:
//
//	(cd Scripts/probes/survey-tdl && go build -o /tmp/survey-tdl .)
//	EIDER_TEST_TDL=/tmp/survey-tdl swift test --filter 'EiderKitTests.TelegramToolTests/testSignIn'
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/AlecAivazis/survey/v2"
)

func ask(p survey.Prompt) string {
	v := ""
	if err := survey.AskOne(p, &v, survey.WithValidator(survey.Required)); err != nil {
		fmt.Println("Error:", err)
		os.Exit(1)
	}
	return strings.TrimSpace(v)
}

func has(name string) bool {
	_, err := os.Stat(filepath.Join(os.Getenv("HOME"), name))
	return err == nil
}

func main() {
	home := os.Getenv("HOME")
	if len(os.Args) > 1 && os.Args[1] == "chat" {
		if !has("session") {
			fmt.Fprint(os.Stderr, "Error: callback:\n  - not authorized. please login first\n")
			os.Exit(1)
		}
		for i, a := range os.Args {
			if a == "-o" && i+1 < len(os.Args) {
				os.WriteFile(os.Args[i+1], []byte(`{"id":1,"messages":[]}`), 0o600)
			}
		}
		return
	}
	fmt.Print("\033[33mWARN: If data exists in the namespace, data will be overwritten\r\n\033[0m")
	phone := ask(&survey.Input{Message: "Enter your phone number:", Default: "+86 12345678900"})
	fmt.Println("Sending Code...")
	code := ask(&survey.Input{Message: "Enter Code:"})
	if has("bad-code") {
		fmt.Println("Error: rpc error code 400: PHONE_CODE_INVALID")
		os.Exit(1)
	}
	if has("wants-password") {
		pwd := ask(&survey.Password{Message: "Enter 2FA Password:"})
		os.WriteFile(filepath.Join(home, "typed"), []byte(phone+"|"+code+"|"+pwd+"\n"), 0o600)
	}
	os.WriteFile(filepath.Join(home, "session"), nil, 0o600)
	fmt.Println("Login successfully! ID: 1, Username: x")
}
