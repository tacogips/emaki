package main

import (
	"context"
	"fmt"
	"os"
	"sync"
	"time"

	"github.com/wailsapp/wails/v2/pkg/runtime"
)

// App is bound to the frontend, which only needs to learn where the terminal server listens.
type App struct {
	ctx    context.Context
	server *Server
	mgr    *Manager
	// selfTest drives one scripted run of the native window and reports it on stdout.
	selfTest bool
	once     sync.Once
}

func (a *App) startup(ctx context.Context) { a.ctx = ctx }
func (a *App) shutdown(context.Context) {
	a.mgr.KillAll()
	a.server.Close()
}

// TerminalEndpoint returns the WebSocket URL, including its access token.
func (a *App) TerminalEndpoint() string { return a.server.URL() }

// Persistent reports whether sessions outlive their window.
func (a *App) Persistent() bool { return a.mgr.cfg.Persistent }

// SessionCount reports how many sessions are running.
func (a *App) SessionCount() int { return a.mgr.Count() }

// SelfTest reports whether the frontend should run its scripted check (EMAKI_TERM_SELFTEST=1).
func (a *App) SelfTest() bool { return a.selfTest }

// Report receives the frontend's self-test observations. After the first drawn frame it hides the
// window, notes whether the session was left without a frontend, and shows the window again.
func (a *App) Report(stage, detail string) {
	if !a.selfTest {
		return
	}
	fmt.Printf("SELFTEST %s %s\n", stage, detail)
	switch stage {
	case "drawn":
		a.once.Do(func() {
			go func() {
				runtime.WindowHide(a.ctx)
				time.Sleep(1500 * time.Millisecond)
				fmt.Printf("SELFTEST hidden-state sessions=%d attached=%d\n", a.mgr.Count(), a.mgr.Attached())
				runtime.WindowShow(a.ctx)
				time.Sleep(6 * time.Second)
				fmt.Println("SELFTEST timeout waiting for the window to come back")
				a.mgr.KillAll()
				os.Exit(1)
			}()
		})
	case "resumed", "still-attached":
		a.mgr.KillAll()
		os.Exit(0)
	case "failed":
		a.mgr.KillAll()
		os.Exit(1)
	}
}
