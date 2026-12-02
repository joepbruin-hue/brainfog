#!/usr/bin/env bash
set -euo pipefail

mode=""
target="$PWD"
include_global=0

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)
      [ $# -ge 2 ] || { echo "Missing value for --mode" >&2; exit 2; }
      mode="$2"
      shift 2
      ;;
    --target)
      [ $# -ge 2 ] || { echo "Missing value for --target" >&2; exit 2; }
      target="$2"
      shift 2
      ;;
    --include-global)
      include_global=1
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

[ -n "$mode" ] || { echo "Usage: brainfog-scan --mode <workspace|security|pack> [--target <dir>] [--include-global]" >&2; exit 2; }
[ -d "$target" ] || { echo "Target directory does not exist: $target" >&2; exit 2; }

target_root="$(cd "$target" && pwd)"

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

tok_est() {
  local b="$1"
  if [ "$b" -le 0 ]; then echo 0; else echo $(( (b + 3) / 4 )); fi
}

if [ "$mode" = "workspace" ]; then
  files_json=""
  dead_json=""
  json_err=""
  broad_json=""
  double_json=""
  cycles_json=""
  skill_idx_tokens=0
  has_always_mdc=0

  append_item() {
    local cur="$1"
    local item="$2"
    if [ -z "$cur" ]; then printf '%s' "$item"; else printf '%s, %s' "$cur" "$item"; fi
  }

  scan_file_entry() {
    local full="$1"
    local rel="$2"
    local scope="$3"
    local cat="$4"
    [ -f "$full" ] || return 0
    local bytes lines toks
    bytes="$(wc -c < "$full" | tr -d ' ')"
    lines="$(wc -l < "$full" | tr -d ' ')"
    toks="$(tok_est "$bytes")"
    files_json="$(append_item "$files_json" "{\"path\": \"$(json_escape "$rel")\", \"scope\": \"$scope\", \"category\": \"$cat\", \"bytes\": $bytes, \"lines\": $lines, \"tokens\": $toks}")"
  }

  instr_files=()
  for rel in AGENTS.md CLAUDE.md CLAUDE.local.md GEMINI.md .cursorrules .github/copilot-instructions.md .windsurfrules .clinerules; do
    if [ -f "$target_root/$rel" ]; then
      scan_file_entry "$target_root/$rel" "$rel" "workspace" "always_on"
      instr_files+=("$rel")
    fi
  done

  if [ -d "$target_root/.cursor/rules" ]; then
    for mdc in "$target_root/.cursor/rules"/*.mdc; do
      [ -f "$mdc" ] || continue
      rel=".cursor/rules/$(basename "$mdc")"
      if awk 'NR==1 && /^---/{f=1;next} f && /^---/{exit} f && /^[[:space:]]*alwaysApply:[[:space:]]*true/{found=1} END{exit !found}' "$mdc"; then
        scan_file_entry "$mdc" "$rel" "workspace" "always_on"
        has_always_mdc=1
      else
        scan_file_entry "$mdc" "$rel" "workspace" "scoped_rule"
      fi
      instr_files+=("$rel")
    done
  fi

  for sroot in .claude/skills .agents/skills skills; do
    if [ -d "$target_root/$sroot" ]; then
      for sm in "$target_root/$sroot"/*/SKILL.md; do
        [ -f "$sm" ] || continue
        rel="${sm#"$target_root"/}"
        scan_file_entry "$sm" "$rel" "workspace" "skill"
        fm="$(awk 'NR==1 && /^---/{f=1;next} f && /^---/{exit} f{print}' "$sm")"
        fmb="${#fm}"
        skill_idx_tokens=$(( skill_idx_tokens + $(tok_est "$fmb") ))
        if [ "$fmb" -gt 600 ] || printf '%s' "$fm" | grep -Eiq '(any coding task|every message|all prompts|always invoke|every turn)'; then
          broad_json="$(append_item "$broad_json" "{\"file\": \"$(json_escape "$rel")\", \"reason\": \"Overly broad trigger description risks hijacking unrelated prompts\"}")"
        fi
      done
    fi
  done

  for cfg in .mcp.json .cursor/mcp.json .claude/settings.json .claude/settings.local.json; do
    if [ -f "$target_root/$cfg" ]; then
      scan_file_entry "$target_root/$cfg" "$cfg" "workspace" "config"
      valid=1
      if command -v python3 >/dev/null 2>&1; then
        python3 -m json.tool "$target_root/$cfg" >/dev/null 2>&1 || valid=0
      elif command -v jq >/dev/null 2>&1; then
        jq empty "$target_root/$cfg" >/dev/null 2>&1 || valid=0
      elif command -v node >/dev/null 2>&1; then
        node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$target_root/$cfg" >/dev/null 2>&1 || valid=0
      else
        # Lightweight balanced-brace fallback when no JSON CLI is installed
        trimmed="$(tr -d ' \t\r\n' < "$target_root/$cfg")"
        case "$trimmed" in
          \{*\}|\[*\]) ;;
          *) valid=0 ;;
        esac
      fi
      if [ "$valid" -eq 0 ]; then
        json_err="$(append_item "$json_err" "{\"file\": \"$(json_escape "$cfg")\", \"error\": \"Invalid JSON syntax\"}")"
      fi
    fi
  done

  if [ "$include_global" -eq 1 ] && [ -n "${HOME:-}" ]; then
    for grel in .claude/CLAUDE.md .codex/AGENTS.md .gemini/GEMINI.md; do
      [ -f "$HOME/$grel" ] && scan_file_entry "$HOME/$grel" "~/$grel" "global" "always_on"
    done
  fi

  measure_harness() {
    local expand="$1"
    shift
    local visited="|"
    local total=0
    visit_doc() {
      local f="$1"
      local from_rel="$2"
      [ -f "$f" ] || return 0
      local real_f rel_f
      real_f="$(cd "$(dirname "$f")" && pwd)/$(basename "$f")"
      rel_f="${real_f#"$target_root"/}"
      case "$visited" in
        *"|$real_f|"*)
          if [ -n "$from_rel" ]; then
            cycles_json="$(append_item "$cycles_json" "\"$(json_escape "$from_rel -> $rel_f")\"")"
          fi
          return 0
          ;;
      esac
      visited="${visited}${real_f}|"
      local b
      b="$(wc -c < "$real_f" | tr -d ' ')"
      total=$(( total + b ))
      if [ "$expand" -eq 1 ]; then
        local pdir inc_ref
        pdir="$(dirname "$real_f")"
        while IFS= read -r line || [ -n "$line" ]; do
          line="${line%$'\r'}"
          case "$line" in
            @*)
              inc_ref="${line#@}"
              if [ -f "$pdir/$inc_ref" ]; then
                visit_doc "$pdir/$inc_ref" "$rel_f"
              fi
              ;;
          esac
        done < "$real_f"
      fi
    }
    for entry in "$@"; do
      [ -n "$entry" ] && visit_doc "$target_root/$entry" ""
    done
    HARNESS_TOK="$(tok_est "$total")"
  }

  HARNESS_TOK=0
  measure_harness 1 "CLAUDE.md" "CLAUDE.local.md"; tok_claude="$HARNESS_TOK"
  cursor_args=("AGENTS.md" ".cursorrules")
  if [ -d "$target_root/.cursor/rules" ]; then
    for mdc in "$target_root/.cursor/rules"/*.mdc; do
      [ -f "$mdc" ] || continue
      if awk 'NR==1 && /^---/{f=1;next} f && /^---/{exit} f && /^[[:space:]]*alwaysApply:[[:space:]]*true/{found=1} END{exit !found}' "$mdc"; then
        cursor_args+=(".cursor/rules/$(basename "$mdc")")
      fi
    done
  fi
  measure_harness 0 "${cursor_args[@]}"; tok_cursor="$HARNESS_TOK"
  measure_harness 0 "AGENTS.md"; tok_codex="$HARNESS_TOK"
  measure_harness 0 ".github/copilot-instructions.md" "AGENTS.md"; tok_copilot="$HARNESS_TOK"
  measure_harness 1 "GEMINI.md"; tok_gemini="$HARNESS_TOK"
  measure_harness 1 "AGENTS.md" "GEMINI.md"; tok_agy="$HARNESS_TOK"

  if [ -f "$target_root/AGENTS.md" ] && { [ "$has_always_mdc" -eq 1 ] || [ -f "$target_root/.cursorrules" ]; }; then
    double_json="$(append_item "$double_json" "{\"harness\": \"cursor\", \"reason\": \"Cursor loads root AGENTS.md automatically alongside alwaysApply .cursor/rules/*.mdc or .cursorrules\"}")"
  fi

  has_pkg=0
  pkg_content=""
  if [ -f "$target_root/package.json" ]; then
    has_pkg=1
    pkg_content="$(cat "$target_root/package.json")"
  fi

  for rel in "${instr_files[@]}"; do
    full="$target_root/$rel"
    doc_dir="$(dirname "$full")"
    while IFS= read -r span || [ -n "$span" ]; do
      [ -n "$span" ] || continue
      case "$span" in
        "npm run "*|"pnpm run "*)
          if [ "$has_pkg" -eq 1 ]; then
            scr="$(printf '%s' "$span" | awk '{print $3}')"
            if ! printf '%s' "$pkg_content" | grep -Fq "\"$scr\""; then
              dead_json="$(append_item "$dead_json" "{\"file\": \"$(json_escape "$rel")\", \"kind\": \"dead_npm_script\", \"ref\": \"$(json_escape "$scr")\"}")"
            fi
          fi
          continue
          ;;
      esac
      case "$span" in
        *"://"*|*"*"*|*"?"*|*"<"*|*">"*|*" "*|/*|*path/to/*|example/*) continue ;;
      esac
      clean="${span%%:*}"
      case "$clean" in
        ./*|../*|src/*|scripts/*|docs/*|lib/*|app/*|packages/*|tests/*|bin/*|config/*|tools/*|.claude/*|.cursor/*|.github/*|.agents/*)
          if [ ! -e "$target_root/$clean" ] && [ ! -e "$doc_dir/$clean" ]; then
            dead_json="$(append_item "$dead_json" "{\"file\": \"$(json_escape "$rel")\", \"kind\": \"dead_path\", \"ref\": \"$(json_escape "$clean")\"}")"
          fi
          ;;
      esac
    done < <(awk -F'`' '{for(i=2;i<=NF;i+=2) print $i}' "$full")
  done

  printf '{\n'
  printf '  "mode": "workspace",\n'
  printf '  "target": "%s",\n' "$(json_escape "$target_root")"
  printf '  "files": [%s],\n' "$files_json"
  printf '  "harnessTokens": {"claudeCode": %d, "cursor": %d, "codex": %d, "copilot": %d, "geminiCli": %d, "antigravity": %d},\n' "$tok_claude" "$tok_cursor" "$tok_codex" "$tok_copilot" "$tok_gemini" "$tok_agy"
  printf '  "skillIndexTokens": %d,\n' "$skill_idx_tokens"
  printf '  "doubleInjections": [%s],\n' "$double_json"
  printf '  "includeCycles": [%s],\n' "$cycles_json"
  printf '  "deadReferences": [%s],\n' "$dead_json"
  printf '  "jsonErrors": [%s],\n' "$json_err"
  printf '  "broadSkillTriggers": [%s]\n' "$broad_json"
  printf '}\n'
  exit 0
fi

echo "Unsupported mode: $mode" >&2
exit 2
