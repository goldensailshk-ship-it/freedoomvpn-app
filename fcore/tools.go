//go:build tools

// Tool dependencies: gomobile bind needs golang.org/x/mobile in this module.
package fcore

import (
	_ "golang.org/x/mobile/bind"
	_ "golang.org/x/mobile/cmd/gobind"
	_ "golang.org/x/mobile/cmd/gomobile"
)
