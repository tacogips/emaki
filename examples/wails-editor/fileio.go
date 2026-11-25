package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf8"
)

func absolutizeIn(p, cwd string) (string, bool) {
	if filepath.IsAbs(p) {
		return p, true
	}
	if cwd == "" {
		return "", false
	}
	return cwd + string(os.PathSeparator) + p, true
}
func absolutize(p string) (string, error) {
	cwd, err := os.Getwd()
	if err != nil {
		return "", fmt.Errorf("invalid path: %s: %w", p, err)
	}
	result, _ := absolutizeIn(p, cwd)
	return result, nil
}
func cliPath(args []string, cwd string) (string, bool) {
	for _, p := range args[1:] {
		if !strings.HasPrefix(p, "-") {
			return absolutizeIn(p, cwd)
		}
	}
	return "", false
}
func readText(p string) (string, error) {
	b, err := os.ReadFile(p)
	if errors.Is(err, fs.ErrNotExist) {
		return "", fmt.Errorf("file not found: %s", p)
	}
	if err != nil {
		return "", fmt.Errorf("read failed: %s: %w", p, err)
	}
	if !utf8.Valid(b) {
		return "", fmt.Errorf("not valid UTF-8: %s", p)
	}
	return string(b), nil
}
func writeText(p, s string) error {
	if err := os.WriteFile(p, []byte(s), 0o644); err != nil {
		return fmt.Errorf("write failed: %s: %w", p, err)
	}
	return nil
}
func isGranted(set map[string]struct{}, p string) bool { _, ok := set[p]; return ok }
