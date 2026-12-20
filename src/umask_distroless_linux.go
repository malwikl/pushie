//go:build distroless

package main

import "syscall"

func init() {
	syscall.Umask(0027)
}
