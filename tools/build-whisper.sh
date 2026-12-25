#!/bin/bash
# Fetches whisper.cpp and builds it as static libraries for build.sh to link.
# Needs git and cmake (brew install cmake). Everything lands in third_party/,
# which is not committed.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="v1.9.6"
SRC="third_party/whisper.cpp"
OUT="third_party/build"

if [ ! -d "$SRC" ]; then
    mkdir -p third_party
    git clone --depth 1 --branch "$TAG" https://github.com/ggml-org/whisper.cpp "$SRC"
fi

cmake -S "$SRC" -B "$OUT" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DBUILD_SHARED_LIBS=OFF \
    -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_OPENMP=OFF >/dev/null
cmake --build "$OUT" --config Release -j 6 >/dev/null
find "$OUT" -name '*.a' | sort
