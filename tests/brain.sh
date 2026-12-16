#!/usr/bin/env bash
set -eo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)
TESTS_RUN=0
TESTS_FAILED=0

cleanup() {
  rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

export HOME="$TEST_ROOT/home"
export XDG_DATA_HOME="$TEST_ROOT/data"
export KARNEL_PATH="$ROOT_DIR/karnel"
mkdir -p "$HOME" "$XDG_DATA_HOME"

source "$KARNEL_PATH/utils/bootstrap.sh"
source "$KARNEL_PATH/utils/env.sh"
source "$KARNEL_PATH/utils/colors.sh"
source "$KARNEL_PATH/utils/log.sh"
source "$KARNEL_PATH/cli/karnel.sh"
source "$KARNEL_PATH/cli/commands/brain.sh"

pass() {
  ((TESTS_RUN += 1))
  printf '  ok:    %s\n' "$1" >&2
}

fail() {
  ((TESTS_FAILED += 1))
  printf '  FAIL:  %s\n' "$1" >&2
}

# ── init: cria o brain local sem gh ────────────────────────────
brain_init >/dev/null 2>&1
if [[ -d "$BRAIN_DIR" ]]; then pass "brain_init cria o diretorio do brain"; else fail "brain_init nao criou $BRAIN_DIR"; fi

# ── brain_save em modo nao-interativo aponta para add ──────────
out=$(brain_save 2>&1 </dev/null || true)
if [[ "$out" == *"karnel brain add"* ]]; then pass "brain_save nao-interativo sugere 'brain add'"; else fail "brain_save nao-interativo nao sugere add"; fi

# ── add: cria memoria em general (padrao) ──────────────────────
brain_add "Fix: o comando brain add foi adicionado" >/dev/null 2>&1
file=$(find "$BRAIN_DIR" -name "*.md" | head -1)
if [[ -n "$file" ]] && grep -q "o comando brain add foi adicionado" "$file"; then pass "brain add salva o texto na memoria"; else fail "brain add nao salvou o texto"; fi

# ── add: categoria e tags via flags ─────────────────────────────
brain_add "Memoria com tags sobre react hooks" --tags react,hooks --category dev >/dev/null 2>&1
devfile=$(find "$BRAIN_DIR/dev" -name "*.md" | head -1)
if [[ -n "$devfile" ]] && grep -q "react, hooks" "$devfile"; then pass "brain add respeita --category/--tags"; else fail "brain add ignora --category/--tags"; fi

# ── slug curto resolve mesmo com prefixo de data ────────────────
short_slug=$(basename "$file" .md | sed 's/^[0-9-]*_//')
if _brain_find_memory "$short_slug" >/dev/null; then pass "_brain_find_memory resolve slug curto"; else fail "_brain_find_memory nao resolve slug curto"; fi

if brain_show "$short_slug" >/dev/null 2>&1; then pass "brain show aceita slug curto"; else fail "brain show rejeitou slug curto"; fi

second_short=$(basename "$devfile" .md | sed 's/^[0-9-]*_//')
if brain_relate "$short_slug" "$second_short" >/dev/null 2>&1; then pass "brain relate aceita slug curto"; else fail "brain relate rejeitou slug curto"; fi

related_both=$(grep -l "related:" "$file" "$devfile" 2>/dev/null | wc -l)
if [[ "$related_both" -eq 2 ]]; then pass "relate grava relacionamentos reciprocos"; else fail "relate nao gravou ambos relacionamentos"; fi

# ── same-day title collisions must never overwrite an existing memory ─────────
brain_add "primeiro conteudo" --title collision >/dev/null 2>&1
collision_file=$(find "$BRAIN_DIR" -name "*_collision.md" | head -1)
if brain_add "segundo conteudo" --title collision >/dev/null 2>&1; then
  fail "brain add sobrescreveu memoria com titulo repetido"
elif [[ -n "$collision_file" ]] && grep -q "primeiro conteudo" "$collision_file"; then
  pass "brain add preserva memoria com titulo repetido"
else
  fail "brain add nao preservou memoria original"
fi

# ── empty slugs stay distinct from literal titles and resolve literally ──
empty_slug_date=$(date +%Y-%m-%d)
brain_add "repro body" --title '!!!' >/dev/null 2>&1
bang_file=$(find "$BRAIN_DIR/general" -maxdepth 1 -name "${empty_slug_date}_untitled_*.md" | head -1)
if [[ -n "$bang_file" ]] && grep -q "repro body" "$bang_file"; then pass "brain add assigns a fallback slug to punctuation-only titles"; else fail "brain add did not save punctuation-only title"; fi

brain_add "second punctuation body" --title '???' >/dev/null 2>&1
question_file=$(find "$BRAIN_DIR/general" -maxdepth 1 -name "${empty_slug_date}_untitled_*.md" | grep -vFx "$bang_file" | head -1)
if [[ -n "$bang_file" && -n "$question_file" && "$bang_file" != "$question_file" ]] && grep -q "second punctuation body" "$question_file"; then
  pass "different empty-slug titles do not collide on the same day"
else
  fail "different empty-slug titles collided on the same day"
fi

# The literal title is the old fallback slug, which used to collide with ???.
question_slug=$(basename "$question_file" .md | sed "s/^${empty_slug_date}_//")
literal_title=${question_slug//_/-}
brain_add "literal title body" --title "$literal_title" >/dev/null 2>&1
literal_slug=$(_brain_memory_slug "$literal_title")
literal_file="$BRAIN_DIR/general/${empty_slug_date}_${literal_slug}.md"
if [[ -n "$question_file" && -n "$literal_file" && "$question_file" != "$literal_file" ]] && grep -q "second punctuation body" "$question_file" && grep -q "literal title body" "$literal_file"; then
  pass "punctuation-only fallback coexists with its former literal-title collision"
else
  fail "punctuation-only fallback collided with the literal title"
fi

# These distinct 9-byte titles have the same legacy 32-bit cksum.
checksum_title_a='!,:.::,,:'
checksum_title_b='??!!...?!'
legacy_checksum_a=$(printf '%s' "$checksum_title_a" | cksum)
legacy_checksum_b=$(printf '%s' "$checksum_title_b" | cksum)
checksum_slug_a=$(_brain_memory_slug "$checksum_title_a")
checksum_slug_b=$(_brain_memory_slug "$checksum_title_b")
checksum_file_a="$BRAIN_DIR/general/${empty_slug_date}_${checksum_slug_a}.md"
checksum_file_b="$BRAIN_DIR/general/${empty_slug_date}_${checksum_slug_b}.md"
brain_add "first checksum-collision body" --title "$checksum_title_a" >/dev/null 2>&1
brain_add "second checksum-collision body" --title "$checksum_title_b" >/dev/null 2>&1
if [[ "$legacy_checksum_a" == "$legacy_checksum_b" && "$checksum_slug_a" != "$checksum_slug_b" && -f "$checksum_file_a" && -f "$checksum_file_b" ]] && grep -q "first checksum-collision body" "$checksum_file_a" && grep -q "second checksum-collision body" "$checksum_file_b"; then
  pass "distinct punctuation titles with the same legacy cksum get distinct fallback slugs"
else
  fail "distinct punctuation titles with the same legacy cksum collided"
fi

if brain_show '!!!' >/dev/null 2>&1; then pass "brain show finds punctuation-only title"; else fail "brain show cannot find punctuation-only title"; fi

# A three-character filename would match the old find -name '???.md' pattern.
bug_file="$BRAIN_DIR/general/bug.md"
{
  _brain_frontmatter bug "" general ""
  echo
  echo "bug decoy body"
} >"$bug_file"
resolved_question=$(_brain_find_memory '???')
if [[ "$resolved_question" == "$question_file" ]]; then pass "wildcard-looking slug resolves to its exact fallback file"; else fail "wildcard-looking slug resolved to ${resolved_question:-nothing}, expected $question_file"; fi

show_question=$(brain_show '???' 2>&1 || true)
if [[ "$show_question" == *"second punctuation body"* && "$show_question" != *"bug decoy body"* ]]; then pass "brain show displays the exact punctuation-title target"; else fail "brain show selected the wrong wildcard-like target"; fi
show_literal=$(brain_show "$literal_title" 2>&1 || true)
if [[ "$show_literal" == *"literal title body"* && "$show_literal" != *"second punctuation body"* ]]; then pass "brain show distinguishes the literal fallback-looking title"; else fail "brain show selected the wrong literal-title target"; fi

if brain_relate '???' "$literal_title" >/dev/null 2>&1; then
  question_basename=$(basename "$question_file" .md)
  literal_basename=$(basename "$literal_file" .md)
  if grep -Fq "$literal_basename" "$question_file" && grep -Fq "$question_basename" "$literal_file" && ! grep -q '^related:' "$bug_file"; then
    pass "brain relate links the requested files, not the three-character decoy"
  else
    fail "brain relate changed the wrong files for a wildcard-looking slug"
  fi
else
  fail "brain relate rejected the punctuation-title target"
fi

editor_stub="$TEST_ROOT/editor.sh"
cat >"$editor_stub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >"$EDITOR_TEST_LOG"
EOF
chmod +x "$editor_stub"
if EDITOR_TEST_LOG="$TEST_ROOT/editor-target" EDITOR="$editor_stub" brain_edit '???' >/dev/null 2>&1 && [[ "$(cat "$TEST_ROOT/editor-target" 2>/dev/null)" == "$question_file" ]]; then
  pass "brain edit opens the exact punctuation-title target"
else
  fail "brain edit opened the wrong wildcard-like target"
fi

if brain_add "replacement body" --title '!!!' >/dev/null 2>&1; then
  fail "brain add accepted duplicate punctuation-only title"
elif [[ -n "$bang_file" ]] && grep -q "repro body" "$bang_file"; then
  pass "brain add preserves punctuation-only memory on duplicate title"
else
  fail "brain add changed punctuation-only memory on duplicate title"
fi

if (read_confirm() { printf -v "$2" y; return 0; }; brain_delete '???' >/dev/null 2>&1) && [[ ! -e "$question_file" && -e "$bug_file" && -e "$literal_file" ]]; then
  pass "brain delete removes the exact punctuation-title target, not the decoy"
else
  fail "brain delete selected the wrong wildcard-like target"
fi

if brain_ls >/dev/null 2>&1; then pass "brain ls lista memorias"; else fail "brain ls falhou"; fi
# Leave the optional open-memory choice blank so the test never waits on stdin.
if printf '\n' | brain_search "react" >/dev/null 2>&1; then pass "brain search encontra memorias"; else fail "brain search falhou"; fi

echo
echo "brain: $TESTS_RUN passed, $TESTS_FAILED failed"
[[ "$TESTS_FAILED" -eq 0 ]]
