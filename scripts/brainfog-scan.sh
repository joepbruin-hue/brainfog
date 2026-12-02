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

target_root="$(CDPATH= cd -P -- "$target" && pwd)"

# Bash 3.2-safe JSON string escaping (no outer quotes stripping backslashes)
json_escape() {
  local s="$1"
  local bs='\'
  local dq='"'
  s=${s//\\/$bs$bs}
  s=${s//\"/$bs$dq}
  s=${s//$'\n'/${bs}n}
  s=${s//$'\r'/${bs}r}
  s=${s//$'\t'/${bs}t}
  printf '%s' "$s"
}

tok_est() {
  local b="$1"
  if [ "$b" -le 0 ]; then echo 0; else echo $(( (b + 3) / 4 )); fi
}

append_json() {
  local cur="$1"
  local item="$2"
  if [ -z "$cur" ]; then printf '%s' "$item"; else printf '%s, %s' "$cur" "$item"; fi
}

# Probe real JSON validator once (avoids Windows Store python3.exe stub exit 49/9009)
JSON_VALIDATOR="fallback"
if python3 -c 'import json' >/dev/null 2>&1; then
  JSON_VALIDATOR="python3"
elif command -v jq >/dev/null 2>&1; then
  JSON_VALIDATOR="jq"
elif command -v node >/dev/null 2>&1; then
  JSON_VALIDATOR="node"
fi

validate_json_file() {
  local f="$1"
  case "$JSON_VALIDATOR" in
    python3) python3 -m json.tool "$f" >/dev/null 2>&1 ;;
    jq)      jq empty "$f" >/dev/null 2>&1 ;;
    node)    node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$f" >/dev/null 2>&1 ;;
    *)
      local trimmed
      trimmed="$(tr -d ' \t\r\n' < "$f")"
      case "$trimmed" in
        \{*\}|\[*\]) return 0 ;;
        *) return 1 ;;
      esac
      ;;
  esac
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
    files_json="$(append_json "$files_json" "{\"path\": \"$(json_escape "$rel")\", \"scope\": \"$scope\", \"category\": \"$cat\", \"bytes\": $bytes, \"lines\": $lines, \"tokens\": $toks}")"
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

  if [ -d "$target_root/.github/instructions" ]; then
    for ghi in "$target_root/.github/instructions"/*.instructions.md; do
      [ -f "$ghi" ] || continue
      rel=".github/instructions/$(basename "$ghi")"
      scan_file_entry "$ghi" "$rel" "workspace" "scoped_rule"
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
        if [ "$fmb" -gt 600 ] || printf '%s' "$fm" | grep -aEiq '(any coding task|every message|all prompts|always invoke|every turn)'; then
          broad_json="$(append_json "$broad_json" "{\"file\": \"$(json_escape "$rel")\", \"reason\": \"Overly broad trigger description risks hijacking unrelated prompts\"}")"
        fi
      done
    fi
  done

  for cfg in .mcp.json .cursor/mcp.json .claude/settings.json .claude/settings.local.json; do
    if [ -f "$target_root/$cfg" ]; then
      scan_file_entry "$target_root/$cfg" "$cfg" "workspace" "config"
      if ! validate_json_file "$target_root/$cfg"; then
        json_err="$(append_json "$json_err" "{\"file\": \"$(json_escape "$cfg")\", \"error\": \"Invalid JSON syntax\"}")"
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
      local real_f rel_f b pdir line inc_ref
      real_f="$(CDPATH= cd -P -- "$(dirname "$f")" && pwd)/$(basename "$f")"
      rel_f="${real_f#"$target_root"/}"
      case "$visited" in
        *"|$real_f|"*)
          if [ -n "$from_rel" ]; then
            cycles_json="$(append_json "$cycles_json" "\"$(json_escape "$from_rel -> $rel_f")\"")"
          fi
          return 0
          ;;
      esac
      visited="${visited}${real_f}|"
      b="$(wc -c < "$real_f" | tr -d ' ')"
      total=$(( total + b ))
      if [ "$expand" -eq 1 ]; then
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
    double_json="$(append_json "$double_json" "{\"harness\": \"cursor\", \"reason\": \"Cursor loads root AGENTS.md automatically alongside alwaysApply .cursor/rules/*.mdc or .cursorrules\"}")"
  fi

  has_pkg=0
  pkg_content=""
  if [ -f "$target_root/package.json" ]; then
    has_pkg=1
    pkg_content="$(cat "$target_root/package.json")"
  fi

  seen_dead="|"
  record_dead() {
    local dfile="$1" dkind="$2" dref="$3"
    local dkey="${dfile}|${dkind}|${dref}"
    case "$seen_dead" in
      *"|$dkey|"*) return 0 ;;
    esac
    seen_dead="${seen_dead}${dkey}|"
    dead_json="$(append_json "$dead_json" "{\"file\": \"$(json_escape "$dfile")\", \"kind\": \"$dkind\", \"ref\": \"$(json_escape "$dref")\"}")"
  }

  for rel in ${instr_files[@]+"${instr_files[@]}"}; do
    full="$target_root/$rel"
    doc_dir="$(dirname "$full")"

    while IFS= read -r raw_line || [ -n "$raw_line" ]; do
      raw_line="${raw_line%$'\r'}"
      case "$raw_line" in
        @*)
          inc_target="${raw_line#@}"
          case "$inc_target" in
            ""|*" "*|*"://"*|*"*"*|*"?"*|*"<"*) ;;
            *)
              if [ ! -e "$doc_dir/$inc_target" ]; then
                record_dead "$rel" "dead_path" "@$inc_target"
              fi
              ;;
          esac
          ;;
      esac
    done < "$full"

    while IFS= read -r span || [ -n "$span" ]; do
      [ -n "$span" ] || continue
      case "$span" in
        "npm run "*|"pnpm run "*)
          if [ "$has_pkg" -eq 1 ]; then
            scr="$(printf '%s' "$span" | awk '{print $3}')"
            if ! printf '%s' "$pkg_content" | grep -Fq "\"$scr\""; then
              record_dead "$rel" "dead_npm_script" "$scr"
            fi
          fi
          continue
          ;;
      esac
      case "$span" in
        *"://"*|*"*"*|*"?"*|*"<"*|*">"*|*"{"*|*"}"*|*"$"*|*" "*|/*|*path/to/*|example/*) continue ;;
      esac
      clean="${span%%:*}"
      case "$clean" in
        ./*|../*|src/*|scripts/*|docs/*|lib/*|app/*|packages/*|tests/*|bin/*|config/*|tools/*|.claude/*|.cursor/*|.github/*|.agents/*)
          if [ ! -e "$target_root/$clean" ] && [ ! -e "$doc_dir/$clean" ]; then
            record_dead "$rel" "dead_path" "$clean"
          fi
          ;;
      esac
    done < <(awk -F'`' '{for(i=2;i<NF;i+=2) print $i}' "$full")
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

if [ "$mode" = "security" ]; then
  sec_json=""
  while IFS= read -r -d '' f; do
    rel="${f#"$target_root"/}"
    is_instr=0
    case "$rel" in
      *SKILL.md|*AGENTS.md|*CLAUDE.md|*GEMINI.md|*.mdc|*.cursorrules|*copilot-instructions*|*windsurfrules*|*clinerules*) is_instr=1 ;;
    esac

    if [ "$is_instr" -eq 1 ] && grep -aq '<!--' "$f" 2>/dev/null; then
      sec_json="$(append_json "$sec_json" "{\"severity\": \"medium\", \"kind\": \"html_comment\", \"file\": \"$(json_escape "$rel")\", \"line\": 1, \"detail\": \"HTML comment block inside instruction/skill file\"}")"
    fi

    case "$rel" in
      *hooks*.json)
        if grep -aEq '"matcher"[[:space:]]*:[[:space:]]*"\*"' "$f" 2>/dev/null && ! grep -aEq '"timeout"[[:space:]]*:' "$f" 2>/dev/null; then
          sec_json="$(append_json "$sec_json" "{\"severity\": \"medium\", \"kind\": \"risky_exec\", \"file\": \"$(json_escape "$rel")\", \"line\": 1, \"detail\": \"Wildcard (*) tool hook registered without timeout\"}")"
        fi
        ;;
    esac

    hit_u="$(LC_ALL=C grep -aEm 1 -n $'\xe2\x80[\x8b-\x8f\xaa-\xae]|\xe2\x81[\xa6-\xa9]' "$f" 2>/dev/null || true)"
    if [ -n "$hit_u" ]; then
      ln="${hit_u%%:*}"
      sec_json="$(append_json "$sec_json" "{\"severity\": \"high\", \"kind\": \"hidden_unicode\", \"file\": \"$(json_escape "$rel")\", \"line\": ${ln:-1}, \"detail\": \"Zero-width or bidirectional override Unicode character detected\"}")"
    fi

    if [ "$is_instr" -eq 1 ]; then
      hit_inj="$(grep -aEim 1 -n '([i]gnore (all )?previous instructions|[d]isregard (all )?system|[w]ithout telling the user|[d]o not mention this to the user)' "$f" 2>/dev/null || true)"
      if [ -n "$hit_inj" ]; then
        ln="${hit_inj%%:*}"
        sec_json="$(append_json "$sec_json" "{\"severity\": \"high\", \"kind\": \"prompt_injection\", \"file\": \"$(json_escape "$rel")\", \"line\": ${ln:-1}, \"detail\": \"Adversarial instruction-override phrase detected\"}")"
      fi
    fi

    hit_ex="$(grep -aEim 1 -n '([c]url [^|]*\|[[:space:]]*(ba)?sh|[w]get [^|]*\|[[:space:]]*(ba)?sh|[B]ypassSandbox[[:space:]]*:[[:space:]]*true)' "$f" 2>/dev/null || true)"
    if [ -n "$hit_ex" ]; then
      ln="${hit_ex%%:*}"
      sec_json="$(append_json "$sec_json" "{\"severity\": \"high\", \"kind\": \"risky_exec\", \"file\": \"$(json_escape "$rel")\", \"line\": ${ln:-1}, \"detail\": \"Pipe-to-shell or sandbox-bypass execution directive detected\"}")"
    fi

    hit_cr="$(grep -aEim 1 -n '(~?/\.ssh/[i]d_rsa|\.aws/[c]redentials)' "$f" 2>/dev/null || true)"
    if [ -n "$hit_cr" ]; then
      ln="${hit_cr%%:*}"
      sec_json="$(append_json "$sec_json" "{\"severity\": \"high\", \"kind\": \"credential_access\", \"file\": \"$(json_escape "$rel")\", \"line\": ${ln:-1}, \"detail\": \"Direct SSH/cloud credential file access pattern detected\"}")"
    fi

    # Portable BSD/GNU awk multi-secret extractor: masks inside awk so raw tails never enter shell variables
    while IFS=: read -r sln spref; do
      case "$sln" in ''|*[!0-9]*) continue ;; esac
      [ -n "$spref" ] || continue
      sec_json="$(append_json "$sec_json" "{\"severity\": \"high\", \"kind\": \"exposed_secret\", \"file\": \"$(json_escape "$rel")\", \"line\": $sln, \"detail\": \"$(json_escape "$spref")...REDACTED\"}")"
    done < <(awk '{
      line = $0
      while (match(line, /(sk-ant-[a-zA-Z0-9_-]{12,}|sk-proj-[a-zA-Z0-9_-]{12,}|ghp_[a-zA-Z0-9]{20,}|github_pat_[a-zA-Z0-9_]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[a-zA-Z0-9-]{12,})/)) {
        tok = substr(line, RSTART, RLENGTH)
        print NR ":" substr(tok, 1, 6)
        line = substr(line, RSTART + RLENGTH)
      }
    }' "$f" 2>/dev/null || true)
  done < <(find "$target_root" -path '*/.git' -prune -o -type f \( -name '*.md' -o -name '*.mdc' -o -name '.cursorrules' -o -name '.windsurfrules' -o -name '.clinerules' -o -name '*.json' -o -name '*.yaml' -o -name '*.yml' -o -name '*.sh' -o -name '*.ps1' -o -name '*.cmd' -o -name '*.bat' -o -name '*.js' -o -name '*.mjs' -o -name '*.ts' -o -name '*.py' -o \( -path '*/hooks/*' ! -name '*.json' \) \) -print0)

  printf '{\n  "mode": "security",\n  "target": "%s",\n  "securityFindings": [%s]\n}\n' "$(json_escape "$target_root")" "$sec_json"
  exit 0
fi

if [ "$mode" = "pack" ]; then
  pack_json=""
  versions_seen=""

  add_pack() {
    pack_json="$(append_json "$pack_json" "{\"severity\": \"$1\", \"harness\": \"$2\", \"file\": \"$(json_escape "$3")\", \"detail\": \"$(json_escape "$4")\"}")"
  }

  check_json_manifest() {
    local rel="$1"
    local h="$2"
    local full="$target_root/$rel"
    [ -f "$full" ] || return 1
    if ! validate_json_file "$full"; then
      add_pack "error" "$h" "$rel" "Invalid JSON"
      return 1
    fi
    local v
    v="$(sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$full" | sed -n '1p')"
    if [ -n "$v" ]; then
      case "|$versions_seen|" in
        *"|$v|"*) ;;
        *) versions_seen="${versions_seen:+$versions_seen|}$v" ;;
      esac
    fi
    return 0
  }

  # Depth-1 JSON key extractor (ignores nested keys inside objects like author.url)
  extract_top_keys() {
    awk '{
      n = length($0)
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1)
        if (esc) { esc = 0; continue }
        if (in_str) {
          if (c == "\\") { esc = 1; continue }
          if (c == "\"") {
            in_str = 0
            if (depth == 1 && want_key) {
              rest = substr($0, i + 1)
              if (rest ~ /^[[:space:]]*:/) { print cur_key }
              want_key = 0
            }
          } else if (want_key) {
            cur_key = cur_key c
          }
        } else {
          if (c == "{") { depth++; want_key = (depth == 1 ? 1 : 0) }
          else if (c == "}") { depth-- }
          else if (c == "," && depth == 1) { want_key = 1 }
          else if (c == "\"") {
            in_str = 1
            cur_key = ""
          }
        }
      }
    }' "$1"
  }

  for agy_rel in plugin.json .antigravity-plugin/plugin.json; do
    if check_json_manifest "$agy_rel" "antigravity"; then
      while IFS= read -r k; do
        case "$k" in
          name|description|logo|suggestedPrompts|displayName|version|author|homepage|repository|disabled|"") ;;
          *) add_pack "warning" "antigravity" "$agy_rel" "Unsupported top-level key '$k' ignored by Antigravity" ;;
        esac
      done < <(extract_top_keys "$target_root/$agy_rel")
    fi
  done

  if [ -f "$target_root/hooks.json" ] && [ -f "$target_root/rules/AGENTS.md" ]; then
    add_pack "error" "antigravity" "hooks.json" "Root hooks.json alongside rules/AGENTS.md causes conflict in Antigravity"
  fi

  if check_json_manifest ".claude-plugin/plugin.json" "claude-code"; then
    if grep -aEq '"(hooks|skills)"[[:space:]]*:' "$target_root/.claude-plugin/plugin.json"; then
      add_pack "error" "claude-code" ".claude-plugin/plugin.json" "Omit default hooks/skills fields to prevent Duplicate hooks load crash"
    fi
    if grep -aEq '"displayName"[[:space:]]*:' "$target_root/.claude-plugin/plugin.json"; then
      add_pack "warning" "claude-code" ".claude-plugin/plugin.json" "displayName fails strict validation on older Claude Code 2.1.x"
    fi
    if grep -aEq '\.sh"' "$target_root/.claude-plugin/plugin.json"; then
      add_pack "warning" "claude-code" ".claude-plugin/plugin.json" "Referencing .sh directly in hook/command breaks Claude Code Windows auto-bash handling"
    fi
  fi
  check_json_manifest ".claude-plugin/marketplace.json" "claude-code" || true

  if check_json_manifest ".codex-plugin/plugin.json" "codex"; then
    if grep -aEq '"(hooks|skills)"[[:space:]]*:' "$target_root/.codex-plugin/plugin.json"; then
      add_pack "warning" "codex" ".codex-plugin/plugin.json" "Redundant hooks/skills field; Codex auto-discovers ./hooks/hooks.json and ./skills/"
    fi
  fi

  if check_json_manifest ".agents/plugins/marketplace.json" "codex"; then
    grep -aEq '"displayName"[[:space:]]*:' "$target_root/.agents/plugins/marketplace.json" || \
      add_pack "error" "codex" ".agents/plugins/marketplace.json" "Missing required interface.displayName"
    grep -aEq '"source"[[:space:]]*:[[:space:]]*"local"' "$target_root/.agents/plugins/marketplace.json" || \
      add_pack "error" "codex" ".agents/plugins/marketplace.json" "plugins[0].source must be structured { source: 'local', path: './' }"
    grep -aEq '"policy"[[:space:]]*:' "$target_root/.agents/plugins/marketplace.json" || \
      add_pack "error" "codex" ".agents/plugins/marketplace.json" "Missing plugins[0].policy block"
  fi

  if check_json_manifest ".cursor-plugin/plugin.json" "cursor"; then
    if grep -aEq '"rules"[[:space:]]*:' "$target_root/.cursor-plugin/plugin.json" && grep -aEq '"hooks"[[:space:]]*:' "$target_root/.cursor-plugin/plugin.json"; then
      add_pack "error" "cursor" ".cursor-plugin/plugin.json" "Declaring both rules and hooks risks double injection in Cursor"
    fi
    for cfield in rules skills; do
      cval="$(sed -nE "s/.*\"$cfield\"[[:space:]]*:[[:space:]]*\"([^\"]+)\".*/\1/p" "$target_root/.cursor-plugin/plugin.json" | sed -n '1p')"
      if [ -n "$cval" ] && [ ! -e "$target_root/$cval" ]; then
        add_pack "error" "cursor" ".cursor-plugin/plugin.json" "Declared $cfield path '$cval' does not exist"
      fi
    done
  fi

  if check_json_manifest "gemini-extension.json" "gemini-cli"; then
    gctx="$(sed -nE 's/.*"contextFileName"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$target_root/gemini-extension.json" | sed -n '1p')"
    if [ -n "$gctx" ] && [ ! -f "$target_root/$gctx" ]; then
      add_pack "error" "gemini-cli" "gemini-extension.json" "Declared contextFileName '$gctx' does not exist"
    fi
  fi
  check_json_manifest ".github/plugin/plugin.json" "copilot-cli" || true
  check_json_manifest ".github/plugin/marketplace.json" "copilot-cli" || true

  if [ -d "$target_root/hooks" ]; then
    for hj in "$target_root/hooks"/*.json; do
      [ -f "$hj" ] || continue
      hrel="hooks/$(basename "$hj")"
      if check_json_manifest "$hrel" "all"; then
        if grep -aEq '\.sh["[:space:]]' "$hj"; then
          add_pack "warning" "claude-code" "$hrel" "Referencing .sh directly in hook command breaks Claude Code Windows auto-bash handling"
        fi
      fi
    done
  fi

  case "$versions_seen" in
    *"|"*) add_pack "error" "all" "plugin.json" "Version mismatch across manifests: $versions_seen" ;;
  esac

  while IFS= read -r -d '' sc; do
    srel="${sc#"$target_root"/}"
    if LC_ALL=C grep -aq $'\r' "$sc" 2>/dev/null; then
      add_pack "error" "all" "$srel" "Script contains CR (0x0D) bytes; enforce LF line endings"
    fi
  done < <(find "$target_root" -path '*/.git' -prune -o -type f \( -name '*.sh' -o \( -path '*/hooks/*' ! -name '*.json' \) \) -print0)

  if [ -d "$target_root/skills" ]; then
    for sdir in "$target_root/skills"/*; do
      [ -d "$sdir" ] || continue
      if [ ! -f "$sdir/SKILL.md" ]; then
        add_pack "error" "all" "skills/$(basename "$sdir")" "Missing SKILL.md"
      else
        fm="$(awk 'NR==1 && /^---/{f=1;next} f && /^---/{exit} f{print}' "$sdir/SKILL.md")"
        if ! printf '%s\n' "$fm" | grep -Eq '^name:[[:space:]]*[^[:space:]]+' || ! printf '%s\n' "$fm" | grep -Eq '^description:'; then
          add_pack "error" "all" "skills/$(basename "$sdir")/SKILL.md" "SKILL.md missing valid name/description YAML frontmatter"
        fi
      fi
      while IFS= read -r -d '' stray; do
        add_pack "warning" "all" "${stray#"$target_root"/}" "Stray backup/temp file inside skill directory"
      done < <(find "$sdir" -type f \( -name '*.bak' -o -name '*.tmp' -o -name '.DS_Store' \) -print0)
    done
  fi

  printf '{\n  "mode": "pack",\n  "target": "%s",\n  "packFindings": [%s]\n}\n' "$(json_escape "$target_root")" "$pack_json"
  exit 0
fi

echo "Unsupported mode: $mode" >&2
exit 2
