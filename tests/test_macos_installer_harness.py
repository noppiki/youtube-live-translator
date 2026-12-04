import os
import shlex
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest


ROOT = Path(__file__).parents[1]
INSTALLER = ROOT / "scripts" / "install-macos.sh"
BACKEND_FILES = ("__init__.py", "asr.py", "runtime.py", "translation.py")

pytestmark = pytest.mark.skipif(
    sys.platform != "darwin", reason="macOS installer harness requires macOS shell semantics"
)


def write_executable(path: Path, text: str) -> None:
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def make_stub_bin(tmp_path: Path) -> Path:
    stub = tmp_path / "stub-bin"
    stub.mkdir(exist_ok=True)
    root = shlex.quote(str(ROOT))

    write_executable(
        stub / "uname",
        """#!/bin/bash
if [[ "${1:-}" == "-m" ]]; then
  echo arm64
else
  echo Darwin
fi
""",
    )
    write_executable(
        stub / "uv",
        """#!/bin/bash
if [[ "${1:-}" == "venv" ]]; then
  venv=""
  for arg in "$@"; do
    venv="$arg"
  done
  mkdir -p "$venv/bin"
  cat > "$venv/bin/python" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "-" || $# -eq 0 ]]; then
  exit 0
fi
if [[ "$*" == *"os.replace"* && -n "${YTLT_PUBLISH_MARKER:-}" ]]; then
  /usr/bin/python3 "$@"
  status=$?
  : > "$YTLT_PUBLISH_MARKER"
  sleep "${YTLT_PUBLISH_SLEEP:-1}"
  exit "$status"
fi
exec /usr/bin/python3 "$@"
EOF
  chmod +x "$venv/bin/python"
fi
exit 0
""",
    )
    write_executable(
        stub / "swift",
        """#!/bin/bash
if [[ "${1:-}" == "package" && "${2:-}" == "resolve" ]]; then
  exit 0
fi
if [[ "${1:-}" == "build" ]]; then
  exit 1
fi
exit 0
""",
    )
    write_executable(stub / "launchctl", "#!/bin/bash\nexit 0\n")
    write_executable(
        stub / "lockf",
        """#!/bin/bash
echo "macOS Sonoma-compatible lockf stub: fd-only mode unsupported" >&2
exit 64
""",
    )
    write_executable(
        stub / "curl",
        f"""#!/bin/bash
out=""
url=""
while (($#)); do
  case "$1" in
    -o)
      out="$2"
      shift 2
      ;;
    http://*|https://*)
      url="$1"
      shift
      ;;
    *)
      shift
      ;;
  esac
done
if [[ -z "$out" || -z "$url" ]]; then
  echo "stub curl requires a URL and -o" >&2
  exit 2
fi
if [[ "$url" == *"/local-server/backends/"* ]]; then
  name="${{url##*/}}"
  if [[ "$name" == "${{YTLT_FAIL_BACKEND:-}}" ]]; then
    echo "simulated backend download failure: $name" >&2
    exit 22
  fi
  cp {root}/"local-server/backends/$name" "$out" || exit 22
  printf '\\n# backend-test-version: %s\\n' "${{YTLT_BACKEND_VERSION:-unversioned}}" >> "$out"
  if [[ "$name" == "${{YTLT_PAUSE_AFTER_BACKEND:-}}" ]]; then
    : > "${{YTLT_PAUSE_MARKER:-/tmp/ylt-installer-pause-marker}}"
    sleep "${{YTLT_PAUSE_SECONDS:-10}}"
  fi
  exit 0
fi
case "$url" in
  *"/local-server/server.py")
    cp {root}/local-server/server.py "$out"
    ;;
  *"/fluid-bridge/Package.swift")
    cp {root}/fluid-bridge/Package.swift "$out"
    ;;
  *"/fluid-bridge/Sources/FluidBridge/main.swift")
    cp {root}/fluid-bridge/Sources/FluidBridge/main.swift "$out"
    ;;
  *"/native-host/launcher.py")
    cp {root}/native-host/launcher.py "$out"
    ;;
  *)
    echo "unexpected stub curl URL: $url" >&2
    exit 22
    ;;
esac
""",
    )
    return stub


def installer_env(tmp_path: Path, home: Path, version: str, extra=None) -> dict:
    env = os.environ.copy()
    env["HOME"] = str(home)
    env["PATH"] = f"{make_stub_bin(tmp_path)}:{env['PATH']}"
    env["YTLT_BACKEND_VERSION"] = version
    if extra:
        env.update({key: str(value) for key, value in extra.items()})
    return env


def run_installer(tmp_path: Path, home: Path, version: str, extra=None) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["bash", str(INSTALLER)],
        env=installer_env(tmp_path, home, version, extra),
        text=True,
        capture_output=True,
        timeout=30,
    )


def app_dir(home: Path) -> Path:
    return home / "Library" / "Application Support" / "YouTubeLiveTranslator"


def active_release(home: Path) -> Path:
    return (app_dir(home) / "backends" / ".current").resolve()


def release_versions(release: Path) -> dict:
    versions = {}
    for name in BACKEND_FILES:
        text = (release / name).read_text(encoding="utf-8")
        marker = "# backend-test-version: "
        line = next((line for line in text.splitlines() if line.startswith(marker)), "")
        versions[name] = line.removeprefix(marker)
    return versions


def assert_complete_release(home: Path, version: str) -> Path:
    release = active_release(home)
    assert release.is_dir()
    assert release.parent == app_dir(home) / "backend-releases"
    assert release_versions(release) == {name: version for name in BACKEND_FILES}
    shim = (app_dir(home) / "backends" / "__init__.py").read_text(encoding="utf-8")
    assert "__path__" in shim
    assert "exec(compile" in shim
    return release


def seed_legacy_direct_backends(home: Path) -> dict:
    target = app_dir(home) / "backends"
    target.mkdir(parents=True)
    written = {}
    for name in BACKEND_FILES:
        content = (ROOT / "local-server" / "backends" / name).read_bytes() + b"\n# backend-test-version: legacy\n"
        (target / name).write_bytes(content)
        written[name] = content
    return written


def test_isolated_install_publishes_a_complete_backend_release(tmp_path):
    home = tmp_path / "home"
    result = run_installer(tmp_path, home, "v1")

    assert result.returncode == 0, result.stderr + result.stdout
    release = assert_complete_release(home, "v1")

    imported = subprocess.run(
        [
            sys.executable,
            "-c",
            "import backends; import backends.translation; "
            "assert callable(backends.create_asr_backend); "
            "assert backends.translation.MLX_REPO.startswith('pfnet/')",
        ],
        env={**os.environ, "PYTHONPATH": str(app_dir(home))},
        capture_output=True,
        text=True,
    )
    assert imported.returncode == 0, imported.stderr
    assert not list((app_dir(home) / "backend-releases").glob(".staging-*"))
    assert release.name.startswith("release-")


def test_failed_backend_download_preserves_the_existing_release(tmp_path):
    home = tmp_path / "home"
    first = run_installer(tmp_path, home, "v1")
    assert first.returncode == 0, first.stderr + first.stdout
    before = active_release(home)
    before_bytes = {name: (before / name).read_bytes() for name in BACKEND_FILES}

    failed = run_installer(tmp_path, home, "v2", {"YTLT_FAIL_BACKEND": "translation.py"})

    assert failed.returncode != 0
    assert active_release(home) == before
    assert {name: (before / name).read_bytes() for name in BACKEND_FILES} == before_bytes
    assert release_versions(before) == {name: "v1" for name in BACKEND_FILES}
    releases_root = app_dir(home) / "backend-releases"
    assert not list(releases_root.glob(".staging-*"))
    assert [path.name for path in releases_root.glob("release-*")] == [before.name]


def test_interrupted_upgrade_recovers_without_losing_the_previous_release(tmp_path):
    home = tmp_path / "home"
    first = run_installer(tmp_path, home, "v1")
    assert first.returncode == 0, first.stderr + first.stdout
    before = active_release(home)
    marker = tmp_path / "pause-marker"

    env = installer_env(
        tmp_path,
        home,
        "v2",
        {
            "YTLT_PAUSE_AFTER_BACKEND": "translation.py",
            "YTLT_PAUSE_MARKER": marker,
            "YTLT_PAUSE_SECONDS": "30",
        },
    )
    interrupted = subprocess.Popen(
        ["bash", str(INSTALLER)],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    deadline = time.time() + 5
    while not marker.exists() and time.time() < deadline:
        time.sleep(0.02)
    assert marker.exists(), "installer did not reach the staged-download interruption point"
    os.killpg(interrupted.pid, signal.SIGKILL)
    interrupted.wait(timeout=5)

    assert active_release(home) == before
    assert release_versions(before) == {name: "v1" for name in BACKEND_FILES}

    recovered = run_installer(tmp_path, home, "v3")
    assert recovered.returncode == 0, recovered.stderr + recovered.stdout
    assert_complete_release(home, "v3")
    assert not list((app_dir(home) / "backend-releases").glob(".staging-*"))


def test_concurrent_installer_waits_without_touching_active_release(tmp_path):
    home = tmp_path / "home"
    first = run_installer(tmp_path, home, "v1")
    assert first.returncode == 0, first.stderr + first.stdout
    marker = tmp_path / "concurrent-marker"

    env = installer_env(
        tmp_path,
        home,
        "v2",
        {
            "YTLT_PAUSE_AFTER_BACKEND": "asr.py",
            "YTLT_PAUSE_MARKER": marker,
            "YTLT_PAUSE_SECONDS": "2",
        },
    )
    running = subprocess.Popen(
        ["bash", str(INSTALLER)],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    deadline = time.time() + 5
    while not marker.exists() and time.time() < deadline:
        time.sleep(0.02)
    assert marker.exists(), "first installer did not reach the backend lock section"

    concurrent = run_installer(tmp_path, home, "v3")
    stdout, stderr = running.communicate(timeout=10)

    assert concurrent.returncode == 0, concurrent.stderr + concurrent.stdout
    assert running.returncode == 0, stderr + stdout
    assert_complete_release(home, "v3")


def test_termination_after_publication_keeps_the_active_release(tmp_path):
    home = tmp_path / "home"
    first = run_installer(tmp_path, home, "v1")
    assert first.returncode == 0, first.stderr + first.stdout
    marker = tmp_path / "publish-marker"

    env = installer_env(
        tmp_path,
        home,
        "v2",
        {"YTLT_PUBLISH_MARKER": marker, "YTLT_PUBLISH_SLEEP": "1"},
    )
    interrupted = subprocess.Popen(
        ["bash", str(INSTALLER)],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    deadline = time.time() + 5
    while not marker.exists() and time.time() < deadline:
        time.sleep(0.01)
    assert marker.exists(), "installer did not reach backend publication"
    interrupted.send_signal(signal.SIGTERM)
    stdout, stderr = interrupted.communicate(timeout=10)

    assert interrupted.returncode != 0
    release = active_release(home)
    assert release.is_dir(), stdout + stderr
    assert release_versions(release) == {name: "v2" for name in BACKEND_FILES}


def test_successful_upgrade_replaces_the_complete_set_atomically(tmp_path):
    home = tmp_path / "home"
    first = run_installer(tmp_path, home, "v1")
    assert first.returncode == 0, first.stderr + first.stdout
    second = run_installer(tmp_path, home, "v2")

    assert second.returncode == 0, second.stderr + second.stdout
    assert_complete_release(home, "v2")


def test_failed_migration_preserves_legacy_direct_backend_set(tmp_path):
    home = tmp_path / "home"
    legacy = seed_legacy_direct_backends(home)

    failed = run_installer(tmp_path, home, "v2", {"YTLT_FAIL_BACKEND": "translation.py"})

    assert failed.returncode != 0
    backends = app_dir(home) / "backends"
    assert not (backends / ".current").exists()
    assert {name: (backends / name).read_bytes() for name in BACKEND_FILES} == legacy

    migrated = run_installer(tmp_path, home, "v3")
    assert migrated.returncode == 0, migrated.stderr + migrated.stdout
    assert_complete_release(home, "v3")
