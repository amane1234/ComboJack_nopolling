#!/bin/sh
# Build and run the tests; no hardware or root needed.
set -e
cd "$(dirname "$0")/.."
out=$(mktemp -d)
clang -fobjc-arc -Wall -Wno-deprecated-declarations -Wno-unused-function "-ICombo Jack" Tests/jack_test.m \
    -framework Foundation -framework CoreAudio -framework IOKit -o "$out/jack_test"
"$out/jack_test"
rm -rf "$out"
