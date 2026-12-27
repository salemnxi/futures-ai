#!/bin/zsh
# Runs all tests. Optimised build in its own folder; groups run side by side.
cd "${0:A:h}/.."
swift build --build-tests -c release -Xswiftc -enable-testing --scratch-path .build/test 2>&1 | grep -E "error|warning: unused|Compiling|Build" | tail -5
swift test -c release -Xswiftc -enable-testing --scratch-path .build/test --skip-build --parallel --num-workers 6 "$@"
