package main

import (
	"fmt"
	"io"
	"os"

	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
)

func main() {
	cfg := defaultConfig()
	// EMAKI_TERM_EPHEMERAL=1 ends a session when its window goes away.
	cfg.Persistent = os.Getenv("EMAKI_TERM_EPHEMERAL") == ""
	mgr := newManager(cfg, spawnShell)
	server, err := newServer(mgr)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	if len(os.Args) > 1 && os.Args[1] == "-headless" {
		// Serve terminals without a window: print the endpoint and run until stdin closes.
		fmt.Println(server.URL())
		_, _ = io.Copy(io.Discard, os.Stdin)
		mgr.KillAll()
		server.Close()
		return
	}
	app := &App{server: server, mgr: mgr, selfTest: os.Getenv("EMAKI_TERM_SELFTEST") != ""}
	err = wails.Run(&options.App{Title: "emaki terminal", Width: 960, Height: 600,
		AssetServer: &assetserver.Options{Assets: assets}, OnStartup: app.startup, OnShutdown: app.shutdown,
		// With persistent sessions, closing the window hides it and the shells keep running.
		HideWindowOnClose: cfg.Persistent, Bind: []interface{}{app}})
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
