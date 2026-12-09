#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT_DIR"

# Regression guard added 2026-12-09 (KORV Labs maintenance).
# The pre-rename owner must not be an operational address anywhere. The only
# allowed mentions are the legacy-origin acceptance lines (so checkouts made
# before the rename stay updatable), marked with legacy-owner-allowlist.
legacy_hits=$(grep -rn 'karnel-termuxOFC' . --exclude-dir=.git --exclude='repository-owner.sh' \
  | grep -v 'legacy-owner-allowlist' || true)
if [[ -n "$legacy_hits" ]]; then
  printf 'Legacy owner still referenced outside the allowlist:\n%s\n' "$legacy_hits" >&2
  exit 1
fi

# Operational endpoints point at the current owner.
grep -qF 'REPO="https://github.com/Korv-LabsOFC/karnel-termux"' install.sh
grep -qF 'github.com/Korv-LabsOFC/karnel-termux' package.json
grep -qF 'api.github.com/repos/Korv-LabsOFC/karnel-termux' karnel/cli/commands/update.sh
grep -qF 'raw.githubusercontent.com/Korv-LabsOFC/karnel-termux' karnel/bin/karnel
grep -qF 'raw.githubusercontent.com/Korv-LabsOFC/karnel-plugins' karnel/tools/plugins/install.sh

# Installer hardening stays in place.
grep -q '^set -euo pipefail$' install.sh

# NOTE: release.yml should assert the embedded RELEASE_COMMIT after its sed
# (grep -Fxq "RELEASE_COMMIT=\"$commit\"" karnel-termux-install.sh), but the
# GitHub integration used for this change cannot write workflow files
# (403), so that two-line workflow change is tracked as a pending follow-up
# instead of being asserted here.

# Origin acceptance: current + legacy owners, https/ssh, optional .git.
(
  # shellcheck source=../install.sh
  source "$ROOT_DIR/install.sh"
  for origin in \
    'https://github.com/Korv-LabsOFC/karnel-termux' \
    'https://github.com/Korv-LabsOFC/karnel-termux.git' \
    'git@github.com:Korv-LabsOFC/karnel-termux' \
    'git@github.com:Korv-LabsOFC/karnel-termux.git' \
    'ssh://git@github.com/Korv-LabsOFC/karnel-termux.git' \
    'https://github.com/karnel-termuxOFC/karnel-termux' \
    'git@github.com:karnel-termuxOFC/karnel-termux.git' \
    'https://github.com/israelmarques1024-dotcom/karnel-termux.git'; do
    _is_trusted_origin "$origin" || { printf 'origin should be trusted: %s\n' "$origin" >&2; exit 1; }
  done
  for origin in \
    '' \
    'https://github.com/someone-else/karnel-termux' \
    'https://github.com/Korv-LabsOFC/other-repo' \
    'https://github.com.evil.example/Korv-LabsOFC/karnel-termux' \
    'git@github.com.evil.example:Korv-LabsOFC/karnel-termux'; do
    if _is_trusted_origin "$origin"; then
      printf 'origin must not be trusted: %s\n' "$origin" >&2
      exit 1
    fi
  done
)

printf 'Repository owner: current owner everywhere, legacy origins still accepted\n'
