package main

import (
	"fmt"
	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	"os"
)

func main() {
	cwd, err := os.Getwd()
	if err != nil {
		cwd = ""
	}
	initial, _ := cliPath(os.Args, cwd)
	d := &wailsDialogs{}
	app := newApp(d, initial)
	d.app = app
	err = wails.Run(&options.App{Title: "Untitled — emaki", Width: 1000, Height: 700, AssetServer: &assetserver.Options{Assets: assets}, OnStartup: app.startup, OnBeforeClose: app.beforeClose, Bind: []interface{}{app}})
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
