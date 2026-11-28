package main

import (
	"os"
	"os/exec"
	"syscall"

	"github.com/creack/pty"
)

// ptyProcess is a login shell on a pseudo-terminal.
type ptyProcess struct {
	cmd  *exec.Cmd
	file *os.File
}

func spawnShell(cols, rows uint16) (process, error) {
	shell := os.Getenv("SHELL")
	if shell == "" {
		shell = "/bin/sh"
	}
	cmd := exec.Command(shell, "-l")
	cmd.Env = append(os.Environ(), "TERM=xterm-256color", "COLORTERM=truecolor")
	if home, err := os.UserHomeDir(); err == nil {
		cmd.Dir = home
	}
	file, err := pty.StartWithSize(cmd, &pty.Winsize{Cols: cols, Rows: rows})
	if err != nil {
		return nil, err
	}
	return &ptyProcess{cmd: cmd, file: file}, nil
}

func (p *ptyProcess) Read(b []byte) (int, error)  { return p.file.Read(b) }
func (p *ptyProcess) Write(b []byte) (int, error) { return p.file.Write(b) }
func (p *ptyProcess) Resize(cols, rows uint16) error {
	return pty.Setsize(p.file, &pty.Winsize{Cols: cols, Rows: rows})
}
func (p *ptyProcess) Kill() error {
	_ = p.cmd.Process.Signal(syscall.SIGHUP)
	return p.file.Close()
}
func (p *ptyProcess) Wait() int32 {
	err := p.cmd.Wait()
	_ = p.file.Close()
	if exit, ok := err.(*exec.ExitError); ok {
		return int32(exit.ExitCode())
	}
	return 0
}
