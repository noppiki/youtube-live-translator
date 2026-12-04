#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"

if [[ -n "${JAVA_BIN:-}" ]]; then
  java_bin="$JAVA_BIN"
elif command -v java >/dev/null 2>&1; then
  java_bin="$(command -v java)"
elif [[ -x /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin/java ]]; then
  java_bin=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin/java
else
  echo "Java is required to run TLC." >&2
  exit 2
fi

tla2tools="${TLA2TOOLS:-$HOME/.local/share/mise/installs/http-tla2tools/1.7.4/tla2tools.jar}"
if [[ ! -f "$tla2tools" ]]; then
  echo "tla2tools.jar not found; set TLA2TOOLS to its path." >&2
  exit 2
fi

run_tlc() {
  local spec="$1"
  local cfg="$2"
  local output="$3"
  local metadir
  metadir="$(mktemp -d)"
  set +e
  "$java_bin" -XX:+UseParallelGC -cp "$tla2tools" tlc2.TLC \
    -nowarning -workers 1 -metadir "$metadir" -config "$cfg" "$spec" >"$output" 2>&1
  local status=$?
  set -e
  rm -rf "$metadir"
  return "$status"
}

outdir="$(mktemp -d)"
trap 'rm -rf "$outdir"' EXIT

if ! run_tlc BackendDeploy.tla BackendDeploy.cfg "$outdir/correct.out"; then
  echo "correct backend deployment model failed; see $outdir/correct.out before cleanup by rerunning with a shell copy" >&2
  cat "$outdir/correct.out" >&2
  exit 1
fi
grep -q "Model checking completed. No error has been found." "$outdir/correct.out"

if run_tlc BackendDeployBrokenDirect.tla BackendDeployBrokenDirect.cfg "$outdir/direct.out"; then
  echo "broken direct-publication variant unexpectedly passed" >&2
  exit 1
fi
grep -q "Invariant VisibleSetConsistent is violated" "$outdir/direct.out"

if run_tlc BackendDeployBrokenEarlyPublish.tla BackendDeployBrokenEarlyPublish.cfg "$outdir/early.out"; then
  echo "broken early-publication variant unexpectedly passed" >&2
  exit 1
fi
grep -q "Invariant ActiveComplete is violated" "$outdir/early.out"

if run_tlc BackendDeployBrokenCleanup.tla BackendDeployBrokenCleanup.cfg "$outdir/cleanup.out"; then
  echo "broken active-cleanup variant unexpectedly passed" >&2
  exit 1
fi
grep -q "Invariant ActiveReleaseExists is violated" "$outdir/cleanup.out"

echo "backend deployment formal checks passed: correct model passes; all broken variants fail their invariants"
