#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASH_COMPLETION="$ROOT_DIR/scripts/completion.bash"
ZSH_COMPLETION="$ROOT_DIR/scripts/completion.zsh"

fail() {
  printf 'Completion catalog mismatch: %s\n' "$1" >&2
  exit 1
}

sorted_words() {
  local words="$1"
  # Intentional word splitting: completion catalogs are space-delimited identifiers.
  # shellcheck disable=SC2086
  printf '%s\n' $words | sort
}

assert_same_words() {
  local label="$1"
  local expected="$2"
  local actual="$3"
  local expected_sorted actual_sorted

  expected_sorted=$(sorted_words "$expected")
  actual_sorted=$(sorted_words "$actual")
  [[ "$expected_sorted" == "$actual_sorted" ]] || {
    printf 'Expected %s:\n%s\nActual %s:\n%s\n' "$label" "$expected_sorted" "$label" "$actual_sorted" >&2
    fail "$label"
  }
}

expected_commands=""
for command_file in "$ROOT_DIR"/karnel/cli/commands/*.sh; do
  command_name=${command_file##*/}
  expected_commands+=" ${command_name%.sh}"
done

bash_commands=$(sed -n 's/^  local commands="\([^"]*\)"/\1/p' "$BASH_COMPLETION")
zsh_commands=$(sed -n '/^_karnel_commands()/,/^}/s/^    '\''\([^:]*\):.*$/\1/p' "$ZSH_COMPLETION" | tr '\n' ' ')
assert_same_words "Bash top-level commands" "$expected_commands" "$bash_commands"
assert_same_words "Zsh top-level commands" "$expected_commands" "$zsh_commands"

expected_agent_commands="ask chat run exec config settings status info help --help -h"
expected_agent_options="-p --prompt -m --model -u --endpoint -t --temperature --max-tokens -w --workspace -n --max-iterations -y --yes --plan --build --help -h"
expected_agent_config_options="model endpoint temperature max_tokens max_iterations confirm_commands context_window server_command workspace --help -h"
bash_agent_commands=$(sed -n 's/^  local agent_commands="\([^"]*\)"/\1/p' "$BASH_COMPLETION")
bash_agent_options=$(sed -n 's/^  local agent_options="\([^"]*\)"/\1/p' "$BASH_COMPLETION")
bash_agent_config_options=$(sed -n 's/^  local agent_config_options="\([^"]*\)"/\1/p' "$BASH_COMPLETION")
zsh_agent_commands=$(sed -n '/^_karnel_agent()/,/^}/s/^  local agent_commands="\([^"]*\)"/\1/p' "$ZSH_COMPLETION")
zsh_agent_options=$(sed -n '/^_karnel_agent()/,/^}/s/^  local agent_options="\([^"]*\)"/\1/p' "$ZSH_COMPLETION")
zsh_agent_config_options=$(sed -n '/^_karnel_agent()/,/^}/s/^  local agent_config_options="\([^"]*\)"/\1/p' "$ZSH_COMPLETION")
assert_same_words "Bash agent subcommands and aliases" "$expected_agent_commands" "$bash_agent_commands"
assert_same_words "Zsh agent subcommands and aliases" "$expected_agent_commands" "$zsh_agent_commands"
assert_same_words "Bash agent ask/run options" "$expected_agent_options" "$bash_agent_options"
assert_same_words "Zsh agent ask/run options" "$expected_agent_options" "$zsh_agent_options"
assert_same_words "Bash agent config options" "$expected_agent_config_options" "$bash_agent_config_options"
assert_same_words "Zsh agent config options" "$expected_agent_config_options" "$zsh_agent_config_options"

_init_completion() {
  words=("${COMP_WORDS[@]}")
  cword=$COMP_CWORD
  cur="${words[cword]}"
  prev="${words[cword-1]:-}"
}
source "$BASH_COMPLETION"
bash_completion_output() {
  local -a COMP_WORDS=("$@")
  local COMP_CWORD=$((${#COMP_WORDS[@]} - 1))
  COMPREPLY=()
  _karnel_completions
  printf '%s\n' "${COMPREPLY[@]}"
}
assert_same_words "Bash agent subcommand suggestions" "$expected_agent_commands" "$(bash_completion_output karnel agent '')"
assert_same_words "Bash agent ask suggestions" "$expected_agent_options" "$(bash_completion_output karnel agent ask '')"
assert_same_words "Bash agent chat alias suggestions" "$expected_agent_options" "$(bash_completion_output karnel agent chat '')"
assert_same_words "Bash agent run suggestions" "$expected_agent_options" "$(bash_completion_output karnel agent run '')"
assert_same_words "Bash agent exec alias suggestions" "$expected_agent_options" "$(bash_completion_output karnel agent exec '')"
assert_same_words "Bash agent config suggestions" "$expected_agent_config_options" "$(bash_completion_output karnel agent config '')"
assert_same_words "Bash agent settings alias suggestions" "$expected_agent_config_options" "$(bash_completion_output karnel agent settings '')"

if command -v zsh >/dev/null 2>&1; then
  EXPECTED_AGENT_COMMANDS="$expected_agent_commands" \
    EXPECTED_AGENT_OPTIONS="$expected_agent_options" \
    EXPECTED_AGENT_CONFIG_OPTIONS="$expected_agent_config_options" \
    KARNEL_COMPLETION_FILE="$ZSH_COMPLETION" zsh -f <<'ZSH'
compdef() { :; }
typeset -ga COMPLETIONS
compadd() {
  local candidate
  for candidate in "$@"; do
    [[ "$candidate" == -- ]] && continue
    COMPLETIONS+=("$candidate")
  done
}
source "$KARNEL_COMPLETION_FILE" || exit 1
assert_candidates() {
  local label="$1" expected_words="$2"
  local -a expected actual_sorted expected_sorted
  expected=( ${(z)expected_words} )
  actual_sorted=( "${(@o)COMPLETIONS}" )
  expected_sorted=( "${(@o)expected}" )
  if [[ "${(j: :)actual_sorted}" != "${(j: :)expected_sorted}" ]]; then
    print -u2 -- "Zsh completion mismatch: $label"
    print -u2 -- "Expected: ${(j: :)expected_sorted}"
    print -u2 -- "Actual: ${(j: :)actual_sorted}"
    exit 1
  fi
  print -r -- "ok - Zsh $label"
}
run_completion() {
  COMPLETIONS=()
  _karnel
}
expect_completion() {
  local label="$1" expected_words="$2"
  run_completion
  assert_candidates "$label" "$expected_words"
}
expect_no_completion() {
  local label="$1"
  run_completion
  if (( ${#COMPLETIONS[@]} != 0 )); then
    print -u2 -- "Zsh completion mismatch: expected no options after $label, got ${(j: :)COMPLETIONS}"
    exit 1
  fi
  print -r -- "ok - Zsh suppresses options after $label"
}
words=(karnel agent '')
CURRENT=3
expect_completion "agent subcommands and aliases" "$EXPECTED_AGENT_COMMANDS"
words=(karnel agent ask '')
CURRENT=4
expect_completion "agent ask options" "$EXPECTED_AGENT_OPTIONS"
words=(karnel agent chat '')
CURRENT=4
expect_completion "agent chat alias options" "$EXPECTED_AGENT_OPTIONS"
words=(karnel agent run '')
CURRENT=4
expect_completion "agent run options" "$EXPECTED_AGENT_OPTIONS"
words=(karnel agent exec '')
CURRENT=4
expect_completion "agent exec alias options" "$EXPECTED_AGENT_OPTIONS"
words=(karnel agent config '')
CURRENT=4
expect_completion "agent config keys" "$EXPECTED_AGENT_CONFIG_OPTIONS"
words=(karnel agent settings '')
CURRENT=4
expect_completion "agent settings alias keys" "$EXPECTED_AGENT_CONFIG_OPTIONS"
words=(karnel agent ask --model '')
CURRENT=5
expect_no_completion "--model"
words=(karnel agent run -u '')
CURRENT=5
expect_no_completion "-u"
ZSH
elif [[ "${CI:-}" == true ]]; then
  fail "Zsh is required in CI for behavioral completion tests"
else
  printf 'Zsh behavior tests skipped: zsh is not installed\n'
fi

expected_plugin_commands=$(sed -n '/^  case "\$subcmd" in$/,/^  \*)$/p' "$ROOT_DIR/karnel/cli/commands/plugin.sh" | sed -nE 's/^[[:space:]]*([[:alnum:]_|-]+)\)$/\1/p' | tr '|' ' ')
bash_plugin_commands=$(sed -n '/^    plugin)/,/^    backup)/p' "$BASH_COMPLETION" | sed -n 's/.*compgen -W "\([^"]*\)".*/\1/p' | sed -n '1p')
zsh_plugin_commands=$(sed -n '/^    plugin)/,/^    backup)/p' "$ZSH_COMPLETION" | sed -n 's/.*_karnel_add "\([^"]*\)".*/\1/p' | sed -n '1p')
assert_same_words "Bash plugin subcommands" "$expected_plugin_commands" "$bash_plugin_commands"
assert_same_words "Zsh plugin subcommands" "$expected_plugin_commands" "$zsh_plugin_commands"

expected_modules=""
for module_file in "$ROOT_DIR"/karnel/modules/*.sh; do
  module_name=${module_file##*/}
  expected_modules+=" ${module_name%.sh}"
done

bash_modules=$(sed -n 's/^  local modules="\([^"]*\)"/\1/p' "$BASH_COMPLETION")
zsh_modules=$(sed -n '/^_karnel_modules()/,/^}/s/^    '\''\([^:]*\):.*$/\1/p' "$ZSH_COMPLETION" | tr '\n' ' ')
assert_same_words "Bash modules" "$expected_modules" "$bash_modules"
assert_same_words "Zsh modules" "$expected_modules" "$zsh_modules"
grep -qF 'local install_targets="$modules supabase"' "$BASH_COMPLETION"
grep -qF 'local update_targets="$modules supabase karnel"' "$BASH_COMPLETION"
grep -qF 'compadd -- supabase karnel' "$ZSH_COMPLETION"

ai_ids=$(awk '
  /^AI_TOOLS_REGISTRY=\(/ { registry = 1; next }
  registry && /^\)/ { exit }
  registry && /"/ {
    line = $0
    sub(/^[[:space:]]*"/, "", line)
    sub(/:.*/, "", line)
    print line
  }
' "$ROOT_DIR/karnel/tools/ai/all.sh")

bash_ai_ids=$(sed -n 's/^  local ai_tools="\([^"]*\)"/\1/p' "$BASH_COMPLETION" | sed -n '1p')
zsh_ai_ids=$(sed -n 's/^  local ai_tools="\([^"]*\)"/\1/p' "$ZSH_COMPLETION" | sed -n '1p')
assert_same_words "Bash AI tools" "$ai_ids" "$bash_ai_ids"
assert_same_words "Zsh AI tools" "$ai_ids" "$zsh_ai_ids"

catalog_has_id() {
  local id="$1"
  local catalog="$2"
  [[ " $catalog " == *" $id "* ]]
}

installer_count=0
for installer in "$ROOT_DIR"/karnel/tools/*/*/install.sh; do
  [[ -f "$installer" ]] || continue
  tool_dir=${installer%/install.sh}
  tool_id=${tool_dir##*/}
  module_dir=${tool_dir%/*}
  module_id=${module_dir##*/}
  if [[ "$module_id" != "ai" ]]; then
    bash_tool_ids=$(sed -n "s/^    ${module_id}) tools=\"\([^\"]*\)\".*/\1/p" "$BASH_COMPLETION")
    zsh_tool_ids=$(sed -n "s/^    ${module_id}) tools=\"\([^\"]*\)\".*/\1/p" "$ZSH_COMPLETION")
    catalog_has_id "$tool_id" "$bash_tool_ids" || fail "Bash $module_id flag --$tool_id"
    catalog_has_id "$tool_id" "$zsh_tool_ids" || fail "Zsh $module_id flag --$tool_id"
  fi
  installer_count=$((installer_count + 1))
done

command_count=$(sorted_words "$expected_commands" | wc -l)
module_count=$(sorted_words "$expected_modules" | wc -l)
ai_count=$(printf '%s\n' "$ai_ids" | sed '/^$/d' | wc -l)
printf 'Completion catalogs: %d commands, %d modules, %d AI tools, %d installers verified\n' \
  "$command_count" "$module_count" "$ai_count" "$installer_count"
