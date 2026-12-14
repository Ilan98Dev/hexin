package main

import _ "embed"

// embeddedBackend is the installation backend compiled into the binary, so a
// single downloaded file can install Hexin without a separate .sh download.
//
//go:embed hexin-shell-install.sh
var embeddedBackend []byte
