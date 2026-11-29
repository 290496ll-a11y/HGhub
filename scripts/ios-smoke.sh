#!/usr/bin/env bash
set -euo pipefail

# Smoke-test the debug build in an iOS Simulator: launch it with --hghub-ios-selftest
# (see src-tauri/src/ios_selftest.rs), take a screenshot at each stage marker it
# prints on stderr, then collect its report, frontend journal and system log.
BUNDLE_ID="$(node -p "require('./src-tauri/tauri.conf.json').identifier")"
APP="artifacts/simulator/HGhub.app"
OUT="artifacts/smoke"
rm -rf "$OUT"
mkdir -p "$OUT"

UDID="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted((r for r in devices if ".iOS-" in r), reverse=True):
    phones = [d for d in devices[runtime] if d.get("isAvailable") and d["name"].startswith("iPhone")]
    if phones:
        print(phones[0]["udid"])
        break
')"
if [[ -z "$UDID" ]]; then
  echo 'No available iPhone simulator on this runner' >&2
  xcrun simctl list devices available
  exit 1
fi
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"

collect() {
  xcrun simctl io "$UDID" screenshot "$OUT/99-final.png" >/dev/null 2>&1 || true
  local container
  container="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data 2>/dev/null || true)"
  if [[ -n "$container" ]]; then
    cp "$container/Documents/hghub-ios-selftest.json" "$OUT/report.json" 2>/dev/null || true
    find "$container" -name debug.log -exec cp {} "$OUT/debug.log" \; 2>/dev/null || true
  fi
  xcrun simctl spawn "$UDID" log show --last 10m --predicate 'process == "HGhub"' --style compact \
    >"$OUT/system.log" 2>/dev/null || true
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
  for name in app-stderr.log app-stdout.log report.json debug.log; do
    if [[ -f "$OUT/$name" ]]; then
      echo "----- $name -----"
      head -n 80 "$OUT/$name"
    fi
  done
}
trap collect EXIT

xcrun simctl launch --stdout="$PWD/$OUT/app-stdout.log" --stderr="$PWD/$OUT/app-stderr.log" \
  "$UDID" "$BUNDLE_ID" --hghub-ios-selftest

wait_for() {
  for ((i = 0; i < $2; i++)); do
    grep -q "HGHUB_SELFTEST $1" "$OUT/app-stderr.log" 2>/dev/null && return 0
    sleep 1
  done
  return 1
}
shot() {
  sleep "$2"
  xcrun simctl io "$UDID" screenshot "$OUT/$1.png" >/dev/null
}

wait_for locked 120 || { echo 'App never locked landscape' >&2; exit 1; }
shot 01-landscape 3
wait_for login-open 90 || { echo 'App never opened the login window' >&2; exit 1; }
shot 02-login 6
wait_for done 150 || { echo 'Self-test did not finish' >&2; exit 1; }
shot 03-after 2

node -e '
const report = require("./artifacts/smoke/report.json");
const failed = [
  ["orientation.lock", report.orientation?.lock, "ok"],
  ["orientation.release", report.orientation?.release, "ok"],
  ["login.supported", report.login?.supported, true],
  ["login.held", report.login?.held, "cancelled"],
].filter(([, actual, expected]) => actual !== expected);
const completed = report.login?.completed;
if (!Array.isArray(completed?.cookies) || !completed.cookies.includes("_gh_sess")) {
  failed.push(["login.completed", JSON.stringify(completed)]);
}
if (failed.length) {
  console.error("iOS self-test failed: " + failed.map(([name, actual]) => `${name}=${JSON.stringify(actual)}`).join("; "));
  process.exit(1);
}
console.log("iOS self-test passed: " + JSON.stringify(report));
'
