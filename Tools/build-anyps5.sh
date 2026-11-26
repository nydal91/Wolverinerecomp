#!/usr/bin/env bash
# Build AnyPS5: relinker (no deps) and the full runtime (system libraries,
# AGC -> Vulkan driver, RDNA2 -> SPIR-V shader recompiler).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
A="$ROOT/AnyPS5"
JOBS="${JOBS:-10}"

if [ ! -f "$A/3rdparty/SDL2/CMakeLists.txt" ]; then
    git -C "$A" submodule update --init --recursive --depth 1 --jobs 8
fi

cmake -S "$A" -B "$A/build-relinker" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DANYPS5_RELINKER_ONLY=ON -DBUILD_TESTING=OFF
cmake --build "$A/build-relinker" --parallel "$JOBS"

cmake -S "$A" -B "$A/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF \
    -DCMAKE_C_COMPILER=gcc -DCMAKE_CXX_COMPILER=g++ \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
cmake --build "$A/build" --parallel "$JOBS"
cmake --build "$A/build" --target libs --parallel "$JOBS"
echo "Libraries: $A/build/core/libs/libs"
