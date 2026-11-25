package main

import (
	"context"
	"fmt"
	"sync"

	"github.com/wailsapp/wails/v2/pkg/runtime"
)

type App struct {
	ctx             context.Context
	dlg             dialogs
	mu              sync.Mutex
	granted         map[string]struct{}
	initial         string
	epoch, dirtySeq uint64
	dirty, quitting bool
}

func newApp(d dialogs, initial string) *App {
	a := &App{dlg: d, initial: initial, granted: make(map[string]struct{})}
	if initial != "" {
		a.granted[initial] = struct{}{}
	}
	return a
}
func (a *App) startup(ctx context.Context) { a.ctx = ctx }
func (a *App) InitialPath() string         { return a.initial }
func (a *App) grant(p string) {
	if p != "" {
		a.mu.Lock()
		defer a.mu.Unlock()
		a.granted[p] = struct{}{}
	}
}
func (a *App) PickOpenPath() (string, error) {
	p, err := a.dlg.OpenFile()
	if err == nil {
		a.grant(p)
	}
	return p, err
}
func (a *App) PickSavePath(suggested string) (string, error) {
	p, err := a.dlg.SaveFile(suggested)
	if err == nil {
		a.grant(p)
	}
	return p, err
}
func (a *App) ConfirmOpenPath(path string) (string, error) {
	p, err := absolutize(path)
	if err != nil {
		return "", err
	}
	ok, err := a.dlg.Confirm("Open " + p + "?")
	if err != nil || !ok {
		return "", err
	}
	a.grant(p)
	return p, nil
}
func (a *App) ConfirmDiscard() (bool, error) { return a.dlg.Confirm("Discard unsaved changes?") }
func (a *App) permitted(p string) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return isGranted(a.granted, p)
}
func (a *App) ReadTextFile(path string) (string, error) {
	if !a.permitted(path) {
		return "", fmt.Errorf("path not permitted: %s", path)
	}
	return readText(path)
}
func (a *App) WriteTextFile(path, contents string) error {
	if !a.permitted(path) {
		return fmt.Errorf("path not permitted: %s", path)
	}
	return writeText(path, contents)
}
func (a *App) StartDirtySession() uint64 {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.epoch++
	a.dirtySeq = 0
	a.dirty = false
	return a.epoch
}
func (a *App) SetDirty(epoch, seq uint64, dirty bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if epoch == a.epoch && seq > a.dirtySeq {
		a.dirtySeq = seq
		a.dirty = dirty
	}
}
func (a *App) Quit() { a.mu.Lock(); a.quitting = true; a.mu.Unlock(); runtime.Quit(a.ctx) }
func (a *App) beforeClose(_ context.Context) bool {
	a.mu.Lock()
	quitting, dirty := a.quitting, a.dirty
	a.mu.Unlock()
	if quitting || !dirty {
		return false
	}
	ok, err := a.dlg.Confirm("Discard unsaved changes?")
	return err != nil || !ok
}
