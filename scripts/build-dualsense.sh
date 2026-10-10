#!/usr/bin/env bash
set -euo pipefail
if [[ ${MSYSTEM:-} != UCRT64 ]]; then
  echo 'Run this script in the MSYS2 UCRT64 shell.' >&2
  exit 1
fi
source_dir=$(cygpath -m "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)")
root=$(cygpath -m "${1:-$(dirname "$source_dir")}")
export PATH="/ucrt64/bin:/c/Program Files/nodejs:$root/deps/wix:$PATH"
export WIX="$root/deps/wix/"
export BUILD_VERSION=${BUILD_VERSION:-2.0.0+dualsense}
export BRANCH=${BRANCH:-main}
# Prepared FFmpeg is optional; without it CMake downloads one itself.
ffmpeg_args=()
[[ -d $root/deps/ffmpeg ]] && ffmpeg_args=(-DFFMPEG_PREPARED_BINARIES="$root/deps/ffmpeg")
cmake -S "$source_dir" -B "$root/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_WERROR=ON -DBUILD_TESTS=ON -DBUILD_DOCS=OFF \
  -DZLIB="$(cygpath -m /ucrt64/bin/zlib1.dll)" \
  -DBUILD_SUNSHINE_VIRTUAL_DISPLAY_DRIVER=OFF -DBUILD_VIRTUALDISPLAY_PROBE=OFF \
  -DBUILD_VIRTUALDISPLAY_TOOLS=OFF -DBUILD_VIRTUALDISPLAY_VULKAN_LAYER=OFF \
  -DSUNSHINE_ENABLE_WEBRTC=ON -DWEBRTC_ROOT="$root/deps/webrtc" \
  -DWEBRTC_INCLUDE_DIR="$root/deps/webrtc/include" \
  -DWEBRTC_LIBRARY="$root/deps/webrtc/lib/libwebrtc.dll.a" \
  -DSUNSHINE_LIBVIRTUALDISPLAY_PREBUILT_DIR="$root/deps/display/libvirtualdisplay-1.6.3-windows-x64" \
  -DSUNSHINE_TRUEHDR_RUNTIME_DIR="$root/deps/truehdr" -DSUNSHINE_REQUIRE_TRUEHDR_RUNTIME=ON \
  ${ffmpeg_args[@]+"${ffmpeg_args[@]}"} \
  -DSUNSHINE_NPM_EXECUTABLE="${SUNSHINE_NPM_EXECUTABLE:-C:/Program Files/nodejs/npm.cmd}" \
  -DSUNSHINE_ASSETS_DIR=assets \
  -DSUNSHINE_BUNDLE_VHF_GAMEPAD_DRIVER=ON -DSUNSHINE_LIBVIRTUALGAMEPAD_PREBUILT_DIR="$root/deps/vhf" \
  -DSUNSHINE_VHF_GAMEPAD_SIGNED_INSTALLER="$root/deps/vhf-signed/VibepolloSetup-v2.0.0.exe" \
  -DSUNSHINE_VHF_GAMEPAD_RELEASE_TAG=v0.1.0-beta.6 \
  -DSUNSHINE_VHF_GAMEPAD_RELEASE_ASSET_SHA256=a45a8ae27d2764ad26a4b89d43d1e2dc43510d84bddd5899aac7c80499754782 \
  -DSUNSHINE_VHF_GAMEPAD_SOURCE_REVISION=4b56fb9da177f320fb2d7ddb1b6262e5d55d2750 \
  -DSUNSHINE_VHF_GAMEPAD_DRIVER_VER=09/22/2026,0.1.0.39 -DSUNSHINE_VHF_GAMEPAD_PROTOCOL_VERSION=2
cmake --build "$root/build" --target package_installer test_component_input_validation test_component_stream_protocol test_component_native_amf_policy test_component_pyrowave_policy --parallel "${BUILD_JOBS:-8}"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$source_dir/tests/unit/platform/windows/dualsense-package.regression.ps1" \
  -Msi "$root/build/cpack_artifacts/Vibepollo.msi" -Dark "$root/deps/wix/dark.exe" \
  -RuntimeScript "$source_dir/src_assets/windows/misc/gamepad/dualsense-runtime.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$source_dir/tests/unit/platform/windows/vhf-package.regression.ps1" \
  -Msi "$root/build/cpack_artifacts/Vibepollo.msi" -Dark "$root/deps/wix/dark.exe"
"$root/build/tests/test_component_input_validation.exe"
"$root/build/tests/test_component_stream_protocol.exe"
"$root/build/tests/test_component_native_amf_policy.exe"
"$root/build/tests/test_component_pyrowave_policy.exe"

# Isolated regression programs: no running VIIPER, drivers or audio devices touched.
regressions="$source_dir/tests/unit/platform/windows"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$regressions/dualsense-runtime.regression.ps1"
g++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -I "$source_dir" "$regressions/viiper-request.regression.cpp" -lws2_32 \
  -o "$root/build/tests/viiper-request.regression.exe"
"$root/build/tests/viiper-request.regression.exe"
g++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -I "$source_dir" "$regressions/dualsense-tone.regression.cpp" \
  -lole32 -lavrt -lcfgmgr32 -lws2_32 -lksuser \
  -o "$root/build/tests/dualsense-tone.regression.exe"
"$root/build/tests/dualsense-tone.regression.exe"
