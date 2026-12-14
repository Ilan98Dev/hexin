package main

import _ "embed"

// embeddedBackend is the disk installer compiled into the binary, so the ISO
// only needs to ship hexin-installer (and its payload).
//
//go:embed hexin-install.sh
var embeddedBackend []byte
