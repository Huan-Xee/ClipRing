//go:build !windows

package main

// Non-Windows builds exercise the same persistence logic on generated fixtures.
func hProtect(b []byte) ([]byte, error)   { return b, nil }
func hUnprotect(b []byte) ([]byte, error) { return b, nil }

func hCurrentSequence() uint32 { return 0 }
