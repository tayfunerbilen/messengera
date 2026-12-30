#!/bin/bash
# Builds the optional second recogniser into a folder. Needs Rust.
#   build.sh <checkout of https://github.com/dkaraush/tinyasr> <tr-az.tzf> <silero_vad.onnx> <output folder, usually ~/.era/ear>
set -eu
repo="$1"
model="$2"
vad="$3"
out="$4"
here="$(cd "$(dirname "$0")" && pwd)"
(cd "$repo" && cargo build --release --features c-api)
mkdir -p "$out"
clang -O2 -Wall -I "$repo/include" -o "$out/ear" "$here/ear.c" "$repo/target/release/libtinyasr.a" -framework Accelerate -framework CoreFoundation -lc++
cp "$model" "$out/tr-az.tzf"
cp "$vad" "$out/silero_vad.onnx"
cp "$repo/LICENSE" "$out/LICENSE-tinyasr"
