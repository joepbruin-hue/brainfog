---
name: fog-pack
description: >
  Pre-release validator for AI skill and plugin repositories targeting Claude Code,
  Codex, GitHub Copilot CLI, Cursor, Gemini CLI, and Antigravity. Catches manifest
  schema traps, duplicate-hook crashes, CRLF hook bugs, and over-broad SKILL.md
  triggers. Use for /fog-pack or "validate my plugin repo before release".
---

# Fog Pack — Multi-Harness Plugin Release Validator

Validate a skill or plugin repository before publishing to GitHub or agent marketplaces.

**Default Boundary:** Read-only audit. Only edit manifests, line endings, or skills if the user asks to fix reported issues.

## 1. Run Deterministic Pack & Security Scans

Run both `pack` and `security` modes of `brainfog-scan` (`../../scripts/brainfog-scan.sh` or `brainfog-scan.ps1`) against the target plugin repository:

- **macOS / Linux / Git Bash:**
  ```bash
  bash "<plugin-root>/scripts/brainfog-scan.sh" --mode pack --target "<plugin-repo>"
  bash "<plugin-root>/scripts/brainfog-scan.sh" --mode security --target "<plugin-repo>"
  ```
- **Windows PowerShell:**
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File "<plugin-root>/scripts/brainfog-scan.ps1" --mode pack --target "<plugin-repo>"
  powershell -NoProfile -ExecutionPolicy Bypass -File "<plugin-root>/scripts/brainfog-scan.ps1" --mode security --target "<plugin-repo>"
  ```

If `.git` exists in `<plugin-repo>`, also check `git ls-files -s` to verify executable scripts (`hooks/*` non-JSON files and `*.sh` runners) carry mode `100755`.

## 2. Evaluate Skill Trigger Precision

Read the YAML frontmatter of every `skills/*/SKILL.md` in `<plugin-repo>`:
- Does each `description` clearly state **when** to invoke and **when not** to invoke?
- Will it coexist cleanly alongside workflow frameworks like `Superpowers` without auto-firing on generic coding prompts?

## 3. Output Format

Present a harness-by-harness compatibility matrix (`PASS`, `WARN`, `FAIL`, or `N/A — manifest not included`):

| Harness | Entry Manifest | Status | Notes |
| :--- | :--- | :--- | :--- |
| Claude Code | `.claude-plugin/plugin.json` | ... | ... |
| Codex | `.codex-plugin/` + `.agents/plugins/marketplace.json` | ... | ... |
| GitHub Copilot CLI | `.github/plugin/plugin.json` | ... | ... |
| Cursor | `.cursor-plugin/plugin.json` | ... | ... |
| Gemini CLI | `gemini-extension.json` | ... | ... |
| Antigravity | `plugin.json` / `.antigravity-plugin/plugin.json` | ... | ... |

Follow with numbered error/warning details (`file` + exact fix) and a clear `Verdict: Ready to ship` or `Verdict: Fix N error(s) before release`.
