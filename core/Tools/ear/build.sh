#!/bin/bash
# Builds the optional second recogniser for Turkish into a folder. Needs Rust.
#   build.sh <checkout of https://github.com/dkaraush/tinyasr> <tr-az.tzf> <silero_vad.onnx> <output folder, usually ~/.era/ear>
# Both models lie in the checkout, packed:
#   git clone https://github.com/dkaraush/tinyasr.git && gunzip -k tinyasr/models/tr-az.tzf.gz tinyasr/models/silero_vad.onnx.gz
#   core/Tools/ear/build.sh tinyasr tinyasr/models/tr-az.tzf tinyasr/models/silero_vad.onnx ~/.era/ear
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
