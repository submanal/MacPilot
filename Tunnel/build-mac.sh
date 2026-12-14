#!/bin/bash
set -eu
cd "$(dirname "$0")"
export GOOS=darwin CGO_ENABLED=1
case "$(uname -m)" in
  arm64) export GOARCH=arm64 ;;
  x86_64) export GOARCH=amd64 ;;
  *) exit 1 ;;
esac
export CC="$(xcrun --sdk macosx -f clang)"
export CGO_CFLAGS="-isysroot $(xcrun --sdk macosx --show-sdk-path) -mmacosx-version-min=14.0"
export CGO_LDFLAGS="$CGO_CFLAGS"
go build -trimpath -buildmode=c-archive -o libMacPilot.a .
