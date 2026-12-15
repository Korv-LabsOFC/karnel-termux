#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
trap 'rm -rf -- "$TEST_ROOT"' EXIT

FIXTURE_ROOT="$TEST_ROOT/fixture"
KARNEL_ROOT="$FIXTURE_ROOT/karnel"
PREFIX="$TEST_ROOT/prefix"
HOME="$TEST_ROOT/home"
STUB_BIN="$TEST_ROOT/stub-bin"
TOOL_BIN="$TEST_ROOT/tool-bin"
SYSTEM_PATH="${PATH:-/usr/bin:/bin}"
SYSTEM_BASH=$(command -v bash)
SYSTEM_PYTHON=$(command -v python3)

mkdir -p "$FIXTURE_ROOT" "$PREFIX/bin" "$HOME/.ssh" "$STUB_BIN" "$TOOL_BIN"
cp -a "$ROOT_DIR/karnel" "$KARNEL_ROOT"
cp "$ROOT_DIR/package.json" "$FIXTURE_ROOT/package.json"
rm -rf -- "$KARNEL_ROOT/tools"
mkdir -p "$KARNEL_ROOT/tools/ai/fixture-ai" "$KARNEL_ROOT/tools/test/doctor-symlink-fixture" "$KARNEL_ROOT/tools/ui/banner"
cp "$ROOT_DIR/karnel/tools/ui/banner/install.sh" "$KARNEL_ROOT/tools/ui/banner/install.sh"

cat >"$KARNEL_ROOT/tools/ai/all.sh" <<'EOF'
"Fixture:doctor integration test:karnel-fixture-ai"
EOF
cat >"$KARNEL_ROOT/tools/ai/fixture-ai/install.sh" <<'EOF'
#!/usr/bin/env bash
local BIN_NAME="karnel-fixture-ai"
EOF
cat >"$KARNEL_ROOT/tools/ai/fixture-ai/karnel-fixture-ai.py" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$KARNEL_ROOT/tools/ai/fixture-ai/karnel-fixture-ai.py"
cat >"$TOOL_BIN/karnel-fixture-ai" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$TOOL_BIN/karnel-fixture-ai"

cat >"$KARNEL_ROOT/tools/test/doctor-symlink-fixture/install.sh" <<'EOF'
#!/usr/bin/env bash
local BIN_NAME="doctor-symlink-fixture"
EOF
cat >"$KARNEL_ROOT/tools/test/doctor-symlink-fixture/doctor-symlink-fixture.py" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$KARNEL_ROOT/tools/test/doctor-symlink-fixture/doctor-symlink-fixture.py"

THIRD_PARTY_TARGET="$TEST_ROOT/third-party/vendor-tool"
LINK="$PREFIX/bin/doctor-symlink-fixture"
EXPECTED="$KARNEL_ROOT/tools/test/doctor-symlink-fixture/doctor-symlink-fixture.py"
AI_EXPECTED="$KARNEL_ROOT/tools/ai/fixture-ai/karnel-fixture-ai.py"
BANNER_EXPECTED="$KARNEL_ROOT/tools/ui/banner/banner.py"
CLI_SHIM="$TEST_ROOT/karnel-cli-shim"
mkdir -p "$(dirname "$THIRD_PARTY_TARGET")"
cat >"$THIRD_PARTY_TARGET" <<'EOF'
#!/bin/sh
printf '%s\n' 'third-party fixture'
EOF
chmod 755 "$THIRD_PARTY_TARGET"
cat >"$CLI_SHIM" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod 755 "$CLI_SHIM"
cat >"$BANNER_EXPECTED" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$BANNER_EXPECTED"
ln -s "$THIRD_PARTY_TARGET" "$LINK"
ln -s "$CLI_SHIM" "$PREFIX/bin/karnel"
ln -s "$AI_EXPECTED" "$PREFIX/bin/karnel-fixture-ai"
ln -s "$BANNER_EXPECTED" "$PREFIX/bin/banner"
printf '%s\n' 'fixture SSH key' >"$HOME/.ssh/id_ed25519"
printf '%s\n' '# ===== Karnel Banner =====' '# ===== /Karnel Banner =====' >"$HOME/.bashrc"

# Keep every CLI-managed path inside this temporary fixture. Stub commands that
# could otherwise install packages, alter Python, or contact the network.
write_stub() {
  local name="$1" status="$2"
  cat >"$STUB_BIN/$name" <<EOF
#!/usr/bin/env bash
exit $status
EOF
  chmod +x "$STUB_BIN/$name"
}
write_stub pkg 0
write_stub apt-get 0
write_stub dpkg 0
write_stub termux-setup-storage 0
write_stub curl 1
write_stub nslookup 1
write_stub host 1

cat >"$STUB_BIN/pip" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  check) exit 0 ;;
  cache) printf '%s\n' 'Files removed: 0'; exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB_BIN/pip"

for python_name in python3.12 python3.11 python3.10 python3.9 python3 python; do
  cat >"$STUB_BIN/$python_name" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) printf '%s\n' 'Python 3.12.0'; exit 0 ;;
  -m)
    case "${2:-}" in
      pip) printf '%s\n' 'pip 24.0 from fixture'; exit 0 ;;
      venv|ensurepip) exit 0 ;;
    esac
    ;;
  -c)
    case "${2:-}" in
      *psutil*) printf '%s\n' 'fixture' ;;
    esac
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "$STUB_BIN/$python_name"
done

export HOME PREFIX
export KARNEL_CONFIG="$TEST_ROOT/config"
export KARNEL_CACHE="$TEST_ROOT/cache"
export KARNEL_DATA="$TEST_ROOT/data"
export XDG_CONFIG_HOME="$TEST_ROOT/xdg/config"
export XDG_CACHE_HOME="$TEST_ROOT/xdg/cache"
export XDG_DATA_HOME="$TEST_ROOT/xdg/data"
export XDG_STATE_HOME="$TEST_ROOT/xdg/state"
export XDG_RUNTIME_DIR="$TEST_ROOT/xdg/runtime"
export TERMUX_VERSION=fixture
export KARNEL_READ_ONLY=1
export PATH="$PREFIX/bin:$STUB_BIN:$SYSTEM_PATH:$TOOL_BIN"
mkdir -p "$KARNEL_CONFIG" "$KARNEL_CACHE" "$KARNEL_DATA" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_RUNTIME_DIR"

CLI="$KARNEL_ROOT/bin/karnel"
FIX_DESCRIPTION="Replace Karnel tool symlink(s): $LINK -> $THIRD_PARTY_TARGET (replacement: $EXPECTED)"
TARGET_SHA=$(sha256sum "$THIRD_PARTY_TARGET" | awk '{print $1}')

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_target_unchanged() {
  [[ -L "$LINK" ]] || fail 'doctor --fix removed the third-party executable symlink'
  [[ "$(readlink "$LINK")" == "$THIRD_PARTY_TARGET" ]] || fail 'doctor --fix changed the third-party symlink target'
  [[ "$(sha256sum "$THIRD_PARTY_TARGET" | awk '{print $1}')" == "$TARGET_SHA" ]] || fail 'doctor --fix changed the third-party target SHA-256'
}

reset_fixture_link() {
  rm -f -- "$LINK"
  ln -s "$THIRD_PARTY_TARGET" "$LINK"
}

run_noninteractive() {
  local name="$1" auto="$2" log="$TEST_ROOT/$1.log"
  if ! env KARNEL_AUTO="$auto" "$SYSTEM_BASH" "$CLI" doctor termux --fix >"$log" 2>&1 </dev/null; then
    cat "$log" >&2
    fail "doctor --fix failed in $name mode"
  fi
  grep -Fq "Skipping destructive fix (non-interactive): $FIX_DESCRIPTION" "$log" || {
    cat "$log" >&2
    fail "doctor --fix did not fail closed in $name mode"
  }
  assert_target_unchanged
}

run_noninteractive no-tty 0
reset_fixture_link
run_noninteractive auto 1
reset_fixture_link

run_interactive() {
  local mode="$1" log="$2"
  if ! "$SYSTEM_PYTHON" - "$CLI" "$LINK" "$THIRD_PARTY_TARGET" "$EXPECTED" "$mode" >"$log" 2>&1 <<'PY'
import os
import pty
import select
import subprocess
import sys
import time
import tty

cli, link, target, expected, mode = sys.argv[1:]
env = os.environ.copy()
env.pop("KARNEL_AUTO", None)
env["TERM"] = "xterm"
master, slave = pty.openpty()
tty.setraw(slave)
proc = subprocess.Popen(
    ["bash", cli, "doctor", "termux", "--fix"],
    stdin=slave,
    stdout=slave,
    stderr=slave,
    env=env,
    close_fds=True,
)
os.close(slave)
output = bytearray()
needle = f"Replace Karnel tool symlink(s): {link} -> {target} (replacement: {expected})".encode()
scan_from = 0
target_prompts = 0
deadline = time.monotonic() + 90
try:
    while True:
        if time.monotonic() > deadline:
            proc.kill()
            raise RuntimeError("interactive doctor timed out")
        ready, _, _ = select.select([master], [], [], 0.1)
        if ready:
            try:
                chunk = os.read(master, 65536)
            except OSError:
                chunk = b""
            if chunk:
                output.extend(chunk)
            elif proc.poll() is not None:
                break
        while True:
            start = output.find(b"DANGEROUS:", scan_from)
            if start < 0:
                break
            end = output.find(b"\n", start)
            if end < 0:
                break
            prompt = bytes(output[start:end])
            if needle in prompt:
                target_prompts += 1
                answer = b"y" if mode == "approve" else b"n"
            else:
                answer = b"n"
            os.write(master, answer)
            scan_from = end + 1
        if proc.poll() is not None and not ready:
            break
    rc = proc.wait(timeout=5)
finally:
    os.close(master)
    if proc.poll() is None:
        proc.kill()
        proc.wait()
sys.stdout.buffer.write(output)
if rc != 0:
    raise SystemExit(f"doctor --fix exited with status {rc}")
if target_prompts != 1:
    raise SystemExit(f"expected one exact-target prompt, saw {target_prompts}")
PY
  then
    cat "$log" >&2
    fail "interactive doctor --fix failed in $mode mode"
  fi
  grep -Fq "DANGEROUS: $FIX_DESCRIPTION. Apply?" "$log" || {
    cat "$log" >&2
    fail "interactive prompt did not show the exact target in $mode mode"
  }
}

run_interactive refuse "$TEST_ROOT/refuse.log"
assert_target_unchanged
reset_fixture_link
run_interactive approve "$TEST_ROOT/approve.log"
[[ "$(readlink "$LINK")" == "$EXPECTED" ]] || fail 'explicit interactive approval did not replace the fixture symlink'
[[ "$(sha256sum "$THIRD_PARTY_TARGET" | awk '{print $1}')" == "$TARGET_SHA" ]] || fail 'approved replacement modified the third-party target'

printf '%s\n' 'ok - doctor --fix preserves third-party symlinks without a TTY, under KARNEL_AUTO=1, and after refusal; prompts disclose the exact target before approval'
