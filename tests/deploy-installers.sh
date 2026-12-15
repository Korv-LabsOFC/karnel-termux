#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

export PREFIX="$TEST_ROOT/prefix"
export KARNEL_CACHE="$TEST_ROOT/cache"
export HOME="$TEST_ROOT/home"
export KARNEL_DATA="$TEST_ROOT/data"
export PATH="$PREFIX/bin:$PATH"
mkdir -p "$PREFIX/bin" "$KARNEL_CACHE"

# Load the real npm helper so the wrapper under test actually exists;
# a no-op import leaves karnel_npm undefined and hides install failures.
import() {
  if [[ "${1:-}" == "@/utils/npm" ]]; then
    # shellcheck source=../karnel/utils/npm.sh
    source "$ROOT_DIR/karnel/utils/npm.sh"
  fi
}
log_info() { :; }
log_success() { :; }
log_warn() { :; }
log_error() { :; }
loading() { shift; "$@"; }
command() {
  if [[ "$1" == "-v" && "$2" == "railway" ]]; then
    return 1
  fi
  builtin command "$@"
}
npm() { return 1; }
pkg() { :; }
proot-distro() { return 0; }
curl() {
  if [[ "$*" == *"releases/latest"* ]]; then
    printf '%s\n' '{"tag_name":"v1.0.0"}'
    return 0
  fi
  return 1
}

# shellcheck source=../karnel/tools/deploy/railway/install.sh
source "$ROOT_DIR/karnel/tools/deploy/railway/install.sh"

if ! install_railway; then
  printf 'FAIL: Railway did not fall back to Ubuntu Proot\n' >&2
  exit 1
fi
grep -qF '# Karnel Railway PRoot wrapper' "$PREFIX/bin/railway" || {
  printf 'FAIL: Railway Proot wrapper was not created\n' >&2
  exit 1
}
_railway_proot_wrapper_owned || {
  printf 'FAIL: generated Railway wrapper was not recognized by its hash\n' >&2
  exit 1
}

[[ "$RAILWAY_DATA_DIR" == "$TEST_ROOT/data/deploy/railway" ]] || {
  printf 'FAIL: Railway data path escaped the temporary fixture\n' >&2
  exit 1
}
# Inventory the directory first so the nested markers, not the new directory,
# are what invalidate ownership.
mkdir -p "$RAILWAY_DATA_DIR/nested"
_railway_write_data_metadata || {
  printf 'FAIL: could not inventory the nested Railway fixture\n' >&2
  exit 1
}
for metadata in .karnel-managed .karnel-manifest .karnel-inventory; do
  printf 'third-party nested %s\n' "$metadata" >"$RAILWAY_DATA_DIR/nested/$metadata"
done
uninstall_railway
[[ ! -e "$PREFIX/bin/railway" ]] || {
  printf 'FAIL: managed Railway wrapper was not removed after data changed\n' >&2
  exit 1
}
for metadata in .karnel-managed .karnel-manifest .karnel-inventory; do
  [[ -f "$RAILWAY_DATA_DIR/nested/$metadata" ]] || {
    printf 'FAIL: uninstall removed nested third-party metadata $metadata\n' >&2
    exit 1
  }
  rm -f "$RAILWAY_DATA_DIR/nested/$metadata"
done
# Keep the inventoried directory so removing the marker files restores the
# original ownership snapshot before the cleanup assertion.
uninstall_railway
[[ ! -e "$RAILWAY_DATA_DIR" ]] || {
  printf 'FAIL: intact Railway data was not cleaned after nested files were removed\n' >&2
  exit 1
}
if ! install_railway; then
  printf 'FAIL: Railway Proot reinstall failed after the nested-metadata fixture\n' >&2
  exit 1
fi
_railway_proot_wrapper_owned || {
  printf 'FAIL: reinstalled Railway wrapper was not recognized by its hash\n' >&2
  exit 1
}

cp "$PREFIX/bin/railway" "$TEST_ROOT/managed-railway-wrapper"
printf '%s\n' '# post-install local change' >>"$PREFIX/bin/railway"
printf '%s\n' 'third-party Railway data' >"$RAILWAY_DATA_DIR/third-party.txt"
if _railway_proot_wrapper_owned; then
  printf 'FAIL: modified Railway wrapper still matched its ownership hash\n' >&2
  exit 1
fi
uninstall_railway
[[ -f "$PREFIX/bin/railway" && -f "$RAILWAY_DATA_DIR/third-party.txt" ]] || {
  printf 'FAIL: uninstall removed a changed wrapper or third-party Railway data\n' >&2
  exit 1
}
if _railway_install_proot; then
  printf 'FAIL: PRoot install accepted a non-empty unowned Railway data directory\n' >&2
  exit 1
fi
[[ -f "$PREFIX/bin/railway" && -f "$RAILWAY_DATA_DIR/third-party.txt" ]] || {
  printf 'FAIL: refused PRoot install modified unowned Railway files\n' >&2
  exit 1
}

cp "$TEST_ROOT/managed-railway-wrapper" "$PREFIX/bin/railway"
rm -f "$RAILWAY_DATA_DIR/third-party.txt"
uninstall_railway
[[ ! -e "$PREFIX/bin/railway" && ! -e "$RAILWAY_DATA_DIR" ]] || {
  printf 'FAIL: intact Karnel-owned Railway wrapper and data were not cleaned\n' >&2
  exit 1
}

cat >"$PREFIX/bin/railway" <<'EOF'
#!/usr/bin/env bash
# Karnel Railway PRoot wrapper
printf '%s\n' 'third-party executable'
EOF
chmod +x "$PREFIX/bin/railway"
uninstall_railway
[[ -f "$PREFIX/bin/railway" ]] || {
  printf 'FAIL: comment-only marker caused an unowned Railway command to be removed\n' >&2
  exit 1
}
rm -f "$PREFIX/bin/railway"

# A marker for a symlinked wrapper must not authorize it after its target changes.
symlink_target="$TEST_ROOT/railway-symlink-target"
printf '%s\n' '#!/usr/bin/env bash' '# Karnel Railway PRoot wrapper' >"$symlink_target"
chmod +x "$symlink_target"
ln -s "$symlink_target" "$PREFIX/bin/railway"
mkdir -p "$(dirname "$_RAILWAY_WRAPPER_MARKER")"
sha256sum "$PREFIX/bin/railway" >"$_RAILWAY_WRAPPER_MARKER"
_railway_proot_wrapper_owned || {
  printf 'FAIL: symlinked Railway wrapper with a matching hash was rejected\n' >&2
  exit 1
}
printf '%s\n' '# post-install local change' >>"$symlink_target"
cp "$symlink_target" "$TEST_ROOT/railway-symlink-target-expected"
cp "$_RAILWAY_WRAPPER_MARKER" "$TEST_ROOT/railway-wrapper-marker-expected"
if _railway_proot_wrapper_owned; then
  printf 'FAIL: symlinked Railway wrapper with a divergent hash was accepted\n' >&2
  exit 1
fi
uninstall_railway
[[ -L "$PREFIX/bin/railway" && "$(readlink "$PREFIX/bin/railway")" == "$symlink_target" && -f "$symlink_target" && -f "$_RAILWAY_WRAPPER_MARKER" ]] &&
  cmp -s "$symlink_target" "$TEST_ROOT/railway-symlink-target-expected" &&
  cmp -s "$_RAILWAY_WRAPPER_MARKER" "$TEST_ROOT/railway-wrapper-marker-expected" || {
  printf 'FAIL: uninstall removed a symlinked Railway wrapper with a divergent hash\n' >&2
  exit 1
}
rm -f "$PREFIX/bin/railway" "$symlink_target" "$_RAILWAY_WRAPPER_MARKER"

mkdir -p "$RAILWAY_DATA_DIR"
: >"$RAILWAY_DATA_DIR/.karnel-proot"
printf '%s\n' 'managed Railway data' >"$RAILWAY_DATA_DIR/managed.txt"
_railway_write_data_metadata || {
  printf 'FAIL: could not write Railway data ownership metadata\n' >&2
  exit 1
}
printf '%s\n' 'modified Railway data' >"$RAILWAY_DATA_DIR/managed.txt"
uninstall_railway
[[ -f "$RAILWAY_DATA_DIR/managed.txt" ]] || {
  printf 'FAIL: uninstall removed Railway data after its hash changed\n' >&2
  exit 1
}
printf '%s\n' 'managed Railway data' >"$RAILWAY_DATA_DIR/managed.txt"
uninstall_railway
[[ ! -e "$RAILWAY_DATA_DIR" ]] || {
  printf 'FAIL: intact Karnel-owned Railway data was not cleaned\n' >&2
  exit 1
}

mkdir -p "$(dirname "$RAILWAY_DATA_DIR")" "$TEST_ROOT/third-party-data"
printf '%s\n' 'outside Railway data' >"$TEST_ROOT/third-party-data/keep.txt"
ln -s "$TEST_ROOT/third-party-data" "$RAILWAY_DATA_DIR"
if _railway_install_proot; then
  printf 'FAIL: PRoot install accepted a symlinked Railway data path\n' >&2
  exit 1
fi
uninstall_railway
[[ -L "$RAILWAY_DATA_DIR" && -f "$TEST_ROOT/third-party-data/keep.txt" ]] || {
  printf 'FAIL: unowned Railway data symlink or its target was changed\n' >&2
  exit 1
}
rm -f "$RAILWAY_DATA_DIR"

printf '%s\n' 'not a directory' >"$RAILWAY_DATA_DIR"
if _railway_install_proot; then
  printf 'FAIL: PRoot install accepted a non-directory Railway data path\n' >&2
  exit 1
fi
[[ -f "$RAILWAY_DATA_DIR" && "$(<"$RAILWAY_DATA_DIR")" == 'not a directory' ]] || {
  printf 'FAIL: PRoot install changed a non-directory Railway data path\n' >&2
  exit 1
}
rm -f "$RAILWAY_DATA_DIR"

source "$ROOT_DIR/karnel/utils/install.sh"
source "$ROOT_DIR/karnel/tools/deploy/vercel/install.sh"
source "$ROOT_DIR/karnel/tools/deploy/netlify/install.sh"

printf '#!/usr/bin/env bash\n' >"$PREFIX/bin/vercel"
printf '#!/usr/bin/env bash\n' >"$PREFIX/bin/netlify"
chmod +x "$PREFIX/bin/vercel" "$PREFIX/bin/netlify"
mkdir -p "$(dirname "$VERCEL_MARKER")"
: >"$VERCEL_MARKER"
: >"$NETLIFY_MARKER"

if uninstall_vercel; then
  printf 'FAIL: Vercel uninstall accepted an existence-only marker\n' >&2
  exit 1
fi
if uninstall_netlify; then
  printf 'FAIL: Netlify uninstall accepted an existence-only marker\n' >&2
  exit 1
fi
[[ -x "$PREFIX/bin/vercel" && -x "$PREFIX/bin/netlify" ]] || {
  printf 'FAIL: unowned deploy CLIs were removed\n' >&2
  exit 1
}

record_managed_file "$PREFIX/bin/vercel" "$VERCEL_MARKER"
record_managed_file "$PREFIX/bin/netlify" "$NETLIFY_MARKER"
npm() { [[ "$1" == uninstall ]] || return 1; }
uninstall_vercel
uninstall_netlify
[[ ! -e "$VERCEL_MARKER" && ! -e "$NETLIFY_MARKER" ]] || {
  printf 'FAIL: deploy ownership markers were not removed after uninstall\n' >&2
  exit 1
}

printf 'Deploy installer contracts: passed\n'
