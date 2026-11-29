#!/usr/bin/env bash
set -euo pipefail

# Build the debug .app for the iOS Simulator smoke test (see ios-smoke.sh).
# Same approach as build-ios-unsigned.sh: Tauri 2.10.1 has no ios --no-sign flag,
# so keep its build-options server alive for the generated Xcode "Build Rust Code"
# phase and let xcodebuild drive the project with signing disabled.
ROOT="$(pwd)"
CONFIGURATION=debug
LOG="$ROOT/ios-simulator-session.log"
ADDR_FILE="$(node -p "require('os').tmpdir() + '/' + require('./src-tauri/tauri.conf.json').identifier + '-server-addr'")"
rm -f "$ADDR_FILE"

pnpm tauri ios build --open --ci --debug --features custom-protocol >"$LOG" 2>&1 &
SESSION_PID=$!
cleanup() {
  kill "$SESSION_PID" 2>/dev/null || true
  cat "$LOG"
}
trap cleanup EXIT
for ((attempt = 0; attempt < 180; attempt++)); do
  if ! kill -0 "$SESSION_PID" 2>/dev/null; then
    echo 'Tauri build session exited before becoming ready' >&2
    exit 1
  fi
  if [[ -s "$ADDR_FILE" ]]; then
    break
  fi
  sleep 1
done
if [[ ! -s "$ADDR_FILE" ]]; then
  echo 'Timed out waiting for the Tauri build options server' >&2
  exit 1
fi

# XcodeGen names the configurations in lowercase; a simulator build only needs the host arch.
ARCH="$(uname -m)"
XCODE_TOOLCHAIN="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain"
xcodebuild build \
  -toolchain com.apple.dt.toolchain.XcodeDefault \
  -project src-tauri/gen/apple/huangguo-client.xcodeproj \
  -scheme huangguo-client_iOS \
  -configuration "$CONFIGURATION" \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$ROOT/build_simulator" \
  ARCHS="$ARCH" \
  TOOLCHAIN_DIR="$XCODE_TOOLCHAIN" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""

APP="$ROOT/build_simulator/Build/Products/$CONFIGURATION-iphonesimulator/HGhub.app"
test -s "$APP/Info.plist"
EXECUTABLE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")
test -s "$APP/$EXECUTABLE"
file "$APP/$EXECUTABLE" | grep 'Mach-O'
mkdir -p artifacts/simulator
rm -rf artifacts/simulator/HGhub.app
cp -R "$APP" artifacts/simulator/
