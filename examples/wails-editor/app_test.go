package main

import (
	"context"
	"errors"
	"os"
	"strings"
	"sync"
	"testing"
)

type fakeDialogs struct {
	open, save string
	yes        bool
	err        error
	calls      int
	message    string
}

func (f *fakeDialogs) OpenFile() (string, error)         { return f.open, f.err }
func (f *fakeDialogs) SaveFile(_ string) (string, error) { return f.save, f.err }
func (f *fakeDialogs) Confirm(s string) (bool, error)    { f.calls++; f.message = s; return f.yes, f.err }
func TestG8GrantAndCancel(t *testing.T) {
	p := t.TempDir() + "/a"
	if err := os.WriteFile(p, []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	d := &fakeDialogs{open: p}
	a := newApp(d, "")
	if _, err := a.ReadTextFile(p); err == nil || !strings.HasPrefix(err.Error(), "path not permitted: ") {
		t.Fatal(err)
	}
	if err := a.WriteTextFile(p, "x"); err == nil || !strings.HasPrefix(err.Error(), "path not permitted: ") {
		t.Fatal(err)
	}
	if _, err := a.PickOpenPath(); err != nil {
		t.Fatal(err)
	}
	if s, err := a.ReadTextFile(p); err != nil || s != "x" {
		t.Fatal(s, err)
	}
	d.open = ""
	if p, err := a.PickOpenPath(); err != nil || p != "" || a.permitted("") {
		t.Fatal(p, err)
	}
}
func TestG9KeymapGrant(t *testing.T) {
	dir := t.TempDir()
	p := dir + "/keymap.json"
	text := `{"version":1,"maps":{"i":[{"lhs":"jj","rhs":"<Esc>"}]}}`
	if err := os.WriteFile(p, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
	a := newApp(&fakeDialogs{open: p}, "")
	if _, err := a.PickOpenPath(); err != nil {
		t.Fatal(err)
	}
	if s, err := a.ReadTextFile(p); err != nil || s != text {
		t.Fatal(s, err)
	}
	if _, err := a.ReadTextFile(dir + "/other.json"); err == nil || !strings.HasPrefix(err.Error(), "path not permitted: ") {
		t.Fatal(err)
	}
}
func TestG10ConfirmAndSave(t *testing.T) {
	p := t.TempDir() + "/a"
	if err := os.WriteFile(p, []byte("a"), 0600); err != nil {
		t.Fatal(err)
	}
	d := &fakeDialogs{}
	a := newApp(d, "")
	if s, err := a.ConfirmOpenPath(p); err != nil || s != "" || a.permitted(p) {
		t.Fatal(s, err)
	}
	d.yes = true
	s, err := a.ConfirmOpenPath(p)
	if err != nil || s != p || d.message != "Open "+s+"?" {
		t.Fatal(s, err, d.message)
	}
	if _, err = a.ReadTextFile(s); err != nil {
		t.Fatal(err)
	}
	d.save = p + "-new"
	if _, err = a.PickSavePath("new"); err != nil {
		t.Fatal(err)
	}
	if err = a.WriteTextFile(d.save, "saved"); err != nil {
		t.Fatal(err)
	}
}
func TestG11DirtyOrdering(t *testing.T) {
	d := &fakeDialogs{}
	a := newApp(d, "")
	ctx := context.Background()
	if a.beforeClose(ctx) || d.calls != 0 {
		t.Fatal("clean")
	}
	e := a.StartDirtySession()
	a.SetDirty(e, 1, true)
	a.SetDirty(e, 3, true)
	a.SetDirty(e, 2, false)
	if !a.beforeClose(ctx) || d.calls != 1 {
		t.Fatal("reordered")
	}
	a.SetDirty(e, 4, false)
	if a.beforeClose(ctx) || d.calls != 1 {
		t.Fatal("clean update")
	}
	n := a.StartDirtySession()
	a.SetDirty(e, 99, true)
	if a.beforeClose(ctx) || d.calls != 1 {
		t.Fatal("stale epoch")
	}
	a.SetDirty(n, 1, true)
	d.yes = true
	if a.beforeClose(ctx) || d.calls != 2 {
		t.Fatal("accept")
	}
	d.err = errors.New("dialog")
	if !a.beforeClose(ctx) {
		t.Fatal("error")
	}
	a.mu.Lock()
	a.quitting = true
	a.mu.Unlock()
	before := d.calls
	if a.beforeClose(ctx) || d.calls != before {
		t.Fatal("quit")
	}
	a.mu.Lock()
	a.quitting = false
	a.mu.Unlock()
	n = a.StartDirtySession()
	var wg sync.WaitGroup
	for _, c := range []struct {
		s     uint64
		dirty bool
	}{{1, true}, {2, false}, {3, true}} {
		wg.Add(1)
		go func() { defer wg.Done(); a.SetDirty(n, c.s, c.dirty) }()
	}
	wg.Wait()
	a.mu.Lock()
	dirty := a.dirty
	a.mu.Unlock()
	if !dirty {
		t.Fatal("concurrent order")
	}
}
func TestG12SymlinkDotDot(t *testing.T) {
	dir := t.TempDir()
	if err := os.MkdirAll(dir+"/target/sub", 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(dir+"/target/sub", dir+"/link"); err != nil {
		t.Fatal(err)
	}
	for p, s := range map[string]string{dir + "/note.txt": "ROOT", dir + "/target/note.txt": "TARGET"} {
		if err := os.WriteFile(p, []byte(s), 0600); err != nil {
			t.Fatal(err)
		}
	}
	p, ok := cliPath([]string{"bin", "link/../note.txt"}, dir)
	if !ok || p != dir+"/link/../note.txt" {
		t.Fatal(p)
	}
	a := newApp(&fakeDialogs{yes: true}, p)
	if a.InitialPath() != p {
		t.Fatal(a.InitialPath())
	}
	if s, err := a.ReadTextFile(p); err != nil || s != "TARGET" {
		t.Fatal(s, err)
	}
	if err := a.WriteTextFile(p, "EDITED"); err != nil {
		t.Fatal(err)
	}
	root, _ := os.ReadFile(dir + "/note.txt")
	target, _ := os.ReadFile(dir + "/target/note.txt")
	if string(root) != "ROOT" || string(target) != "EDITED" {
		t.Fatal(string(root), string(target))
	}
	if _, err := a.ReadTextFile(dir + "/note.txt"); err == nil {
		t.Fatal("ungranted")
	}
	b := newApp(&fakeDialogs{yes: true}, "")
	confirmed, err := b.ConfirmOpenPath(p)
	if err != nil || confirmed != p {
		t.Fatal(confirmed, err)
	}
	if s, err := b.ReadTextFile(confirmed); err != nil || s != "EDITED" {
		t.Fatal(s, err)
	}
	plain, _ := cliPath([]string{"bin", "note.txt"}, dir)
	c := newApp(&fakeDialogs{}, plain)
	if s, err := c.ReadTextFile(plain); err != nil || s != "ROOT" {
		t.Fatal(s, err)
	}
	if err := c.WriteTextFile(plain, "PLAIN"); err != nil {
		t.Fatal(err)
	}
}
