package main

import (
	"os"
	"strings"
	"testing"
)

func TestG1RoundTrip(t *testing.T) {
	p := t.TempDir() + "/a"
	if err := writeText(p, "hello\nworld\n"); err != nil {
		t.Fatal(err)
	}
	s, err := readText(p)
	if err != nil || s != "hello\nworld\n" {
		t.Fatal(s, err)
	}
}
func TestG2Missing(t *testing.T) {
	_, err := readText(t.TempDir() + "/missing")
	if err == nil || !strings.HasPrefix(err.Error(), "file not found: ") {
		t.Fatal(err)
	}
}
func TestG3UTF8(t *testing.T) {
	p := t.TempDir() + "/a"
	text := "日本語 ✓ 🎉\n"
	if err := writeText(p, text); err != nil {
		t.Fatal(err)
	}
	s, err := readText(p)
	b, e := os.ReadFile(p)
	if err != nil || e != nil || s != text || string(b) != text {
		t.Fatal(s, err, e)
	}
}
func TestG4InvalidUTF8(t *testing.T) {
	p := t.TempDir() + "/a"
	if err := os.WriteFile(p, []byte{0xff, 0xfe, 0x41}, 0600); err != nil {
		t.Fatal(err)
	}
	_, err := readText(p)
	if err == nil || !strings.HasPrefix(err.Error(), "not valid UTF-8: ") {
		t.Fatal(err)
	}
}
func TestG5ExactGrant(t *testing.T) {
	s := map[string]struct{}{"/dir/a": {}}
	if !isGranted(s, "/dir/a") || isGranted(s, "/dir/b") || isGranted(s, "/dir/./a") {
		t.Fatal(s)
	}
}
func TestG6CLI(t *testing.T) {
	for _, c := range []struct {
		args      []string
		cwd, want string
		ok        bool
	}{{[]string{"bin", "--flag", "x.txt"}, "/w", "/w/x.txt", true}, {[]string{"bin"}, "/w", "", false}, {[]string{"bin", "link/../n.txt"}, "/w", "/w/link/../n.txt", true}, {[]string{"bin", "x"}, "", "", false}} {
		p, ok := cliPath(c.args, c.cwd)
		if p != c.want || ok != c.ok {
			t.Fatal(p, ok, c)
		}
	}
}
func TestG7Absolutize(t *testing.T) {
	for _, c := range []struct{ p, w string }{{"a/../b", "/w/a/../b"}, {"/x/../y", "/x/../y"}} {
		p, ok := absolutizeIn(c.p, "/w")
		if !ok || p != c.w {
			t.Fatal(p, ok)
		}
	}
}
