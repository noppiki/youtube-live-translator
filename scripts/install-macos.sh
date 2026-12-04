#!/bin/bash
set -euo pipefail

EXTENSION_ID="${1:-}"
APP_DIR="$HOME/Library/Application Support/YouTubeLiveTranslator"
VENV="$APP_DIR/.venv"
SERVER="$APP_DIR/server.py"
PLIST="$HOME/Library/LaunchAgents/com.noppiki.youtube-live-translator.plist"
LOG_DIR="$APP_DIR/logs"
BIN_DIR="$APP_DIR/bin"
FLUID_SRC="$APP_DIR/fluid-bridge-src"
NATIVE_DIR="$APP_DIR/native"
NATIVE_SCRIPT="$NATIVE_DIR/launcher.py"
NATIVE_WRAPPER="$NATIVE_DIR/host"
NATIVE_HOST_DIR="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
NATIVE_MANIFEST="$NATIVE_HOST_DIR/com.noppiki.youtube_live_translator.json"
RAW_BASE="https://raw.githubusercontent.com/noppiki/youtube-live-translator/main"
BACKENDS_DIR="$APP_DIR/backends"
BACKEND_RELEASES="$APP_DIR/backend-releases"
BACKEND_LOCK="$APP_DIR/.backend-install.lock"
backend_lock_tmp=""
backend_lock_acquired=0
backend_staging=""
backend_release=""
backend_release_committed=0
backend_link_tmp=""
backend_shim_tmp=""

cleanup_backend_installer() {
  if [[ -n "$backend_link_tmp" ]]; then
    rm -f "$backend_link_tmp" 2>/dev/null || true
  fi
  if [[ -n "$backend_shim_tmp" ]]; then
    rm -f "$backend_shim_tmp" 2>/dev/null || true
  fi
  if [[ -n "$backend_staging" && "$backend_staging" == "$BACKEND_RELEASES"/.staging-* && -d "$backend_staging" ]]; then
    rm -rf "$backend_staging" 2>/dev/null || true
  fi
  if [[ "$backend_release_committed" != 1 && -n "$backend_release" && "$backend_release" == "$BACKEND_RELEASES"/release-* && -d "$backend_release" ]]; then
    rm -rf "$backend_release" 2>/dev/null || true
  fi
  if [[ -n "$backend_lock_tmp" ]]; then
    rm -f "$backend_lock_tmp" 2>/dev/null || true
  fi
  if [[ "$backend_lock_acquired" == 1 && -f "$BACKEND_LOCK" && "$(cat "$BACKEND_LOCK" 2>/dev/null || true)" == "$$" ]]; then
    rm -f "$BACKEND_LOCK" 2>/dev/null || true
  fi
  return 0
}
trap cleanup_backend_installer EXIT

acquire_backend_lock() {
  mkdir -p "$APP_DIR"
  backend_lock_tmp="$APP_DIR/.backend-install.lock.$$"
  printf '%s\n' "$$" > "$backend_lock_tmp"

  local waited=0
  while (( waited < 300 )); do
    if ln "$backend_lock_tmp" "$BACKEND_LOCK" 2>/dev/null; then
      rm -f "$backend_lock_tmp"
      backend_lock_tmp=""
      backend_lock_acquired=1
      return 0
    fi

    local existing_pid
    existing_pid="$(cat "$BACKEND_LOCK" 2>/dev/null || true)"
    if [[ "$existing_pid" =~ ^[0-9]+$ ]] && kill -0 "$existing_pid" 2>/dev/null; then
      sleep 1
      waited=$((waited + 1))
    else
      rm -f "$BACKEND_LOCK"
    fi
  done

  echo "⚠ Timed out waiting for another backend installer to finish."
  return 1
}

release_backend_lock() {
  if [[ "$backend_lock_acquired" == 1 && -f "$BACKEND_LOCK" && "$(cat "$BACKEND_LOCK" 2>/dev/null || true)" == "$$" ]]; then
    rm -f "$BACKEND_LOCK" 2>/dev/null || true
  fi
  backend_lock_acquired=0
}

cleanup_backend_residue() {
  local path
  for path in "$BACKEND_RELEASES"/.staging-*; do
    [[ -e "$path" ]] || continue
    rm -rf "$path"
  done
  for path in "$BACKENDS_DIR"/.current.tmp.* "$BACKENDS_DIR"/.init.tmp.*; do
    [[ -e "$path" ]] || continue
    rm -f "$path"
  done

  local active_name=""
  if [[ -L "$BACKENDS_DIR/.current" ]]; then
    active_name="$(basename "$(readlink "$BACKENDS_DIR/.current")")"
  fi
  for path in "$BACKEND_RELEASES"/release-*; do
    [[ -d "$path" ]] || continue
    [[ "${path##*/}" == "$active_name" ]] && continue
    if [[ -n "$(find "$path" -mtime +1 -print 2>/dev/null || true)" ]]; then
      rm -rf "$path"
    fi
  done
}

write_backend_shim() {
  backend_shim_tmp="$BACKENDS_DIR/.init.tmp.$$"
  cat > "$backend_shim_tmp" <<'PY'
"""Load the atomically published backend release."""
from pathlib import Path

_release = (Path(__file__).parent / ".current").resolve()
__path__ = [str(_release)]
exec(compile((_release / "__init__.py").read_bytes(), str(_release / "__init__.py"), "exec"), globals())
PY
  mv -f "$backend_shim_tmp" "$BACKENDS_DIR/__init__.py"
  backend_shim_tmp=""
}

install_backend_release() {
  acquire_backend_lock
  mkdir -p "$BACKENDS_DIR" "$BACKEND_RELEASES"
  cleanup_backend_residue

  local release_id
  release_id="$(date +%Y%m%d%H%M%S)-$$-$RANDOM"
  backend_staging="$BACKEND_RELEASES/.staging-$release_id"
  backend_release="$BACKEND_RELEASES/release-$release_id"
  mkdir "$backend_staging"

  local backend_file
  for backend_file in __init__.py asr.py runtime.py translation.py; do
    curl -fsSL "$RAW_BASE/local-server/backends/${backend_file}" -o "$backend_staging/${backend_file}"
    [[ -s "$backend_staging/${backend_file}" ]]
  done
  cat > "$backend_staging/MANIFEST" <<EOF
release=$release_id
files=__init__.py asr.py runtime.py translation.py
EOF

  mv "$backend_staging" "$backend_release"
  backend_staging=""

  backend_link_tmp="$BACKENDS_DIR/.current.tmp.$$"
  ln -s "../backend-releases/release-$release_id" "$backend_link_tmp"
  "$VENV/bin/python" -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$backend_link_tmp" "$BACKENDS_DIR/.current"
  backend_link_tmp=""
  backend_release_committed=1

  write_backend_shim
  release_backend_lock
}

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  echo "This installer currently supports Apple Silicon Macs only."
  exit 1
fi

echo "▶ YouTube Live Translator local engine"
mkdir -p "$APP_DIR" "$LOG_DIR" "$BIN_DIR" "$NATIVE_DIR" "$HOME/Library/LaunchAgents"

if ! command -v uv >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "▶ Installing uv with Homebrew..."
    brew install uv
  else
    echo "▶ Installing uv..."
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$PATH"
  fi
fi

echo "▶ Creating/updating isolated Python environment..."
uv venv --python 3.12 "$VENV"
uv pip install --python "$VENV/bin/python" "mlx-qwen3-asr>=0.4.3" "mlx-lm>=0.28" "aiohttp>=3.10" "numpy>=2.0"

echo "▶ Installing local routing server..."
curl -fsSL "$RAW_BASE/local-server/server.py" -o "$SERVER"
install_backend_release

echo "▶ Preparing Qwen3-ASR 0.6B..."
"$VENV/bin/python" - <<'PY'
from mlx_qwen3_asr import Session
Session(model="moona3k/mlx-qwen3-asr-0.6b-4bit")
print("Qwen3-ASR ready.")
PY

echo "▶ Preparing PLaMo 3 Translate 2B..."
"$VENV/bin/python" - <<'PY'
from mlx_lm import load
load(
    "pfnet/plamo-3-translate-2b-MLX-4bit",
    trust_remote_code=True,
    tokenizer_config={"trust_remote_code": True},
)
print("PLaMo 3 Translate model ready.")
PY

if command -v swift >/dev/null 2>&1; then
  echo "▶ Building FluidAudio bridge (first build can take several minutes)..."
  mkdir -p "$FLUID_SRC/Sources/FluidBridge"
  curl -fsSL "$RAW_BASE/fluid-bridge/Package.swift" -o "$FLUID_SRC/Package.swift"
  curl -fsSL "$RAW_BASE/fluid-bridge/Sources/FluidBridge/main.swift" -o "$FLUID_SRC/Sources/FluidBridge/main.swift"

  # Package.swift is pinned to a verified FluidAudio revision. Remove an older
  # resolved dependency so upgrades from previous installer versions cannot
  # accidentally keep compiling against stale APIs.
  rm -f "$FLUID_SRC/Package.resolved"
  swift package resolve --package-path "$FLUID_SRC"

  if swift build -c release --package-path "$FLUID_SRC"; then
    cp "$FLUID_SRC/.build/release/FluidBridge" "$BIN_DIR/fluid-bridge"
    chmod +x "$BIN_DIR/fluid-bridge"
    echo "✓ FluidAudio bridge installed."
  else
    echo "⚠ FluidAudio bridge build failed. Qwen3-ASR will still work."
    echo "  See the build output above, then rerun this installer after fixing Swift/Xcode."
  fi
else
  echo "⚠ Swift toolchain not found. Skipping FluidAudio."
  echo "  Install Xcode Command Line Tools/Xcode, then rerun this installer."
fi

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.noppiki.youtube-live-translator</string>
  <key>ProgramArguments</key>
  <array>
    <string>$VENV/bin/python</string>
    <string>$SERVER</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$LOG_DIR/server.log</string>
  <key>StandardErrorPath</key>
  <string>$LOG_DIR/server.err.log</string>
</dict>
</plist>
EOF

echo "▶ Registering local engine service..."
launchctl bootout "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/com.noppiki.youtube-live-translator" >/dev/null 2>&1 || true

echo "▶ Installing Chrome Native Messaging launcher..."
curl -fsSL "$RAW_BASE/native-host/launcher.py" -o "$NATIVE_SCRIPT"

cat > "$NATIVE_WRAPPER" <<EOF
#!/bin/bash
exec "$VENV/bin/python" "$NATIVE_SCRIPT"
EOF
chmod +x "$NATIVE_WRAPPER"

if [[ -n "$EXTENSION_ID" ]]; then
  mkdir -p "$NATIVE_HOST_DIR"
  CURRENT_ID="$EXTENSION_ID" NATIVE_MANIFEST="$NATIVE_MANIFEST" NATIVE_WRAPPER="$NATIVE_WRAPPER" "$VENV/bin/python" - <<'PY'
import json
import os
from pathlib import Path

manifest = Path(os.environ["NATIVE_MANIFEST"])
wrapper = os.environ["NATIVE_WRAPPER"]
current = f"chrome-extension://{os.environ['CURRENT_ID']}/"

origins = []
if manifest.exists():
    try:
        existing = json.loads(manifest.read_text())
        origins = [x for x in existing.get("allowed_origins", []) if isinstance(x, str)]
    except Exception:
        pass

if current not in origins:
    origins.append(current)

payload = {
    "name": "com.noppiki.youtube_live_translator",
    "description": "Start the local AI service for YouTube Live Translator",
    "path": wrapper,
    "type": "stdio",
    "allowed_origins": origins[-8:],
}
manifest.write_text(json.dumps(payload, indent=2) + "\n")
print(f"Registered Native Messaging for {current}")
PY
  echo "✓ One-click launcher registered for extension: $EXTENSION_ID"
else
  echo "⚠ Extension ID was not supplied."
  echo "  Local AI will still auto-start, but the one-click launcher cannot be repaired for this extension ID."
fi

echo
echo "✓ Installed/updated."
echo "  Local API (when started): http://127.0.0.1:8765"
echo "  Qwen3-ASR: ready"
if [[ -x "$BIN_DIR/fluid-bridge" ]]; then
  echo "  FluidAudio bridge: ready (models download from the extension on first preparation)"
else
  echo "  FluidAudio bridge: unavailable"
fi
echo "  Logs: $LOG_DIR"
echo
echo "Reload the Chrome extension, then press 'ローカルAI起動'."
