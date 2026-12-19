#!/usr/bin/env bash
# Swift runner: the official Swift toolchain for Linux, for Swift packages
# (SwiftPM build and test, source archives for a Swift registry). Xcode
# projects need macOS: a macOS runner with `image: native` in the cicd action.
set -Eeuo pipefail
swift --version
