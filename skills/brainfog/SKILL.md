---
name: brainfog
description: >
  Diagnose AI agent brain fog in the current project and global setup:
  computes per-harness always-on token load, finds contradictory rules,
  over-broad skill triggers, broken JSON configs, and dead file/script paths.
  Read-only report. Use for /brainfog, "check my CLAUDE.md/AGENTS.md",
  "why is my agent ignoring rules", or "audit my context tokens".
---

# Brainfog Diagnostic Checkup

Diagnose why an AI coding agent is confused, ignoring instructions, or burning unnecessary context tokens.

**Strict Read-Only Boundary:** Inspect and report only. Do **not** create, edit, or delete any project or user configuration file during `/brainfog`.

## 1. Gather Deterministic Facts

Locate this plugin's `scripts/` folder (`../../scripts/` relative to this `SKILL.md`) and run the scanner against the active workspace (add `--include-global` when global config access is permitted; if sandboxed, re-run without `--include-global` and note that global paths were skipped):

- **macOS / Linux / Git Bash:**
  `bash "<plugin-root>/scripts/brainfog-scan.sh" --mode workspace --target "<workspace>" --include-global`
- **Windows PowerShell:**
  `powershell -NoProfile -ExecutionPolicy Bypass -File "<plugin-root>/scripts/brainfog-scan.ps1" --mode workspace --target "<workspace>" --include-global`

*Fallback (no shell tool available):* Manually list and read `AGENTS.md`, `CLAUDE.md`, `CLAUDE.local.md`, `GEMINI.md`, `.cursorrules`, `.cursor/rules/*.mdc`, `.github/copilot-instructions.md`, `.mcp.json`, and `skills/*/SKILL.md`, estimating tokens as `ceil(bytes / 4)` and checking referenced paths/scripts against disk and `package.json`.

## 2. Perform Semantic Conflict & Bloat Analysis

Read every discovered instruction file (`always_on` and `scoped_rule`) plus installed skill descriptions, and check for:

1. **Direct Contradictions:** Rules that pull the agent in opposite directions across files or plugins (e.g., one file says *"ask clarifying questions before coding"* while another says *"build the minimal version immediately without asking"*, or conflicting style/test/comment mandates).
2. **Duplicate / Double-Loaded Rules:** Same instructions pasted across `AGENTS.md`, `CLAUDE.md`, and `.cursor/rules/*.mdc` (especially `doubleInjections` where Cursor loads root `AGENTS.md` alongside an `alwaysApply: true` `.mdc` copy), or `@include` cycles (`includeCycles`).
3. **Trigger Hijacks (`broadSkillTriggers`):** Skills whose frontmatter `description` is overly broad or over 500 characters, causing them to fire on unrelated prompts.
4. **Prompt Rot (`deadReferences` & `jsonErrors`):** Confirm each flagged `dead_path` or `dead_npm_script` in context (drop obvious prose false positives) and report broken JSON configs.
5. **Reference Bloat in Always-On Files:** Long runbooks, API schemas, or migration guides (>40 lines) sitting inside always-on `CLAUDE.md` / `AGENTS.md` that only apply to occasional tasks and belong in an on-demand `SKILL.md`.

## 3. Output Format

Match the user's language (e.g., Dutch or English). Start with the **Visibility Card** using plain ASCII bars (`<1,500` tokens & 0 conflicts = `Clear`, `1,500–3,000` tokens = `Hazy`, `>3,000` tokens or active conflicts = `Dense Fog`):

```text
  brainfog report          Visibility: Hazy (2 conflicts · 3 dead refs)

  Always-on token load per turn (target: < 1,500 tok)
  Claude Code   ████████████░░░░░░░░  2,410 tok
  Cursor        ████████████████░░░░  3,180 tok  (double-loaded!)
  Codex         ████████░░░░░░░░░░░░  1,620 tok
  Antigravity   ████████░░░░░░░░░░░░  1,620 tok
  Skill index   ██░░░░░░░░░░░░░░░░░░    340 tok
```

*(Omit harnesses with 0 tokens unless relevant.)*

Then list numbered findings across all groups (`1`, `2`, `3`... so the user can pass numbers directly to `/fog-clear`), skipping empty groups:
- **Conflicts & Broken Configs (Fix first):** Contradictory directives, broken JSON, `@include` cycles, Cursor double-injection, skill trigger hijacks.
- **Token Diet & Prompt Rot:** Dead file/script references, duplicated blocks, and heavy reference sections convertible into on-demand skills (state `~<N> tok/turn saved` per item).

Each finding must name exact `file:line`, the concrete failure symptom, and the minimal fix.

End with one actionable line:
- Findings present: `Next: run /fog-clear 1 2 ... to apply selected fixes with automatic backup (saves ~<total> tokens/turn), or /fog-sync to align multi-tool files.`
- Nothing found: `Visibility: Clear. Zero conflicts, zero dead references.`
