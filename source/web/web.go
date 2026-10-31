//go:build embedui

// Package web embeds the Svelte build output (ui/dist -> web/dist).
package web

import (
	"embed"
	"io/fs"
)

//go:embed dist
var embeddedFiles embed.FS

var Files fs.FS = embeddedFiles
