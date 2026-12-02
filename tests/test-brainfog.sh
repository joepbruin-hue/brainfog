#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT="$PWD"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -f ".gitattributes" ] || fail ".gitattributes missing"
[ -f "LICENSE" ] || fail "LICENSE missing"
grep -q "Joep Bruin" LICENSE || fail "LICENSE missing Joep Bruin"
[ -s "assets/logo.svg" ] || fail "assets/logo.svg missing"
[ -s "scripts/brainfog-scan.sh" ] || fail "scripts/brainfog-scan.sh missing"
[ -s "scripts/brainfog-scan.ps1" ] || fail "scripts/brainfog-scan.ps1 missing"

tmp_base="$(mktemp -d "${TMPDIR:-/tmp}/brainfog test.XXXXXX")"
trap 'rm -rf "$tmp_base"' EXIT

ws1="$tmp_base/space workspace"
mkdir -p "$ws1/src" "$ws1/.cursor/rules" "$ws1/.claude/skills/greedy"
printf 'export const x = 1;\n' > "$ws1/src/real.ts"
printf '{"name":"demo","scripts":{"build":"tsc","test":"vitest"}}\n' > "$ws1/package.json"
printf '# Shared Project Rules\nSee `src/real.ts`, `./scripts/missing-deploy.sh`, `https://example.com/a/b`, `src/*.ts`, `path/to/demo.ts`, and `/fog-clear`. Run `npm run build` and `npm run vanished-script`.\n' > "$ws1/AGENTS.md"
printf '@AGENTS.md\nExtra Claude note.\n' > "$ws1/CLAUDE.md"
printf -- '---\ndescription: Dup\nalwaysApply: true\n---\nDuplicate always-on rule.\n' > "$ws1/.cursor/rules/dup.mdc"
printf '{ invalid json ' > "$ws1/.mcp.json"
printf -- '---\nname: greedy\ndescription: Use on any coding task automatically.\n---\nBody\n' > "$ws1/.claude/skills/greedy/SKILL.md"

out1="$("$BASH" "$REPO_ROOT/scripts/brainfog-scan.sh" --mode workspace --target "$ws1")"
case "$out1" in
  *'"mode": "workspace"'*'"missing-deploy.sh"'*'"vanished-script"'*'"doubleInjections"'*'"jsonErrors"'*'"broadSkillTriggers"'*) ;;
  *) fail "workspace scan output missing expected fields: $out1" ;;
esac
case "$out1" in
  *'"real.ts"'*|*'example.com'*|*'path/to'*|*'fog-clear'*) fail "false positive in deadReferences: $out1" ;;
esac

ws_cycle="$tmp_base/cycle ws"
mkdir -p "$ws_cycle"
printf '@AGENTS.md\nHello\n' > "$ws_cycle/CLAUDE.md"
printf '@CLAUDE.md\nWorld\n' > "$ws_cycle/AGENTS.md"
out_cycle="$("$BASH" "$REPO_ROOT/scripts/brainfog-scan.sh" --mode workspace --target "$ws_cycle")"
case "$out_cycle" in
  *'"includeCycles": ['*']'*) ;;
  *) fail "cycle scan missing includeCycles: $out_cycle" ;;
esac

echo "PASS: Task 1 workspace scanner checks passed"
