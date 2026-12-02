---
name: fog-clear
description: >
  Guided, backup-protected cleanup of bloated or conflicting agent instruction
  files (CLAUDE.md, AGENTS.md, GEMINI.md, .cursor/rules). Deduplicates rules,
  removes dead references, and extracts heavy blocks into on-demand SKILL.md
  files. Use for /fog-clear, "clean up my CLAUDE.md", or "fix brainfog findings".
---

# Fog Clear — Surgical Instruction Cleanup

Resolve numbered findings from `/brainfog` (e.g., `/fog-clear 1 3`) or slim down bloated instruction files safely.

## Hard Safety Boundaries

1. **Workspace-First Scope:** Edit workspace files by default.
   - **Never** directly edit installed third-party plugin cache directories (`~/.claude/plugins/...`, `~/.gemini/config/plugins/...`, etc.) — plugin updates overwrite them. When a third-party plugin causes a conflict, recommend disabling/replacing the plugin or adding an explicit workspace override.
   - Only edit user-owned global files (`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`, `~/.gemini/GEMINI.md`) when the user explicitly confirms global edits.
2. **Explicit Approval Gate:** Before modifying any file, present the concise surgical plan:
   - Which files will be edited or created (e.g., extracting a 120-line deployment runbook from `CLAUDE.md` into `.claude/skills/deploy/SKILL.md` or `.agents/skills/deploy/SKILL.md`).
   - One clear A/B question for any genuine rule contradiction where user intent could go either way.
   - Projected always-on token reduction per turn.
   Wait for the user's go-ahead before writing.
3. **Mandatory Timestamped Backups (`.brainfog-backups/`):**
   - For workspace files: copy every file before editing into `<workspace>/.brainfog-backups/<YYYYMMDD-HHMMSS>/<relative-path>`, and ensure `.brainfog-backups/` is listed in `<workspace>/.git/info/exclude` (when `.git` exists) so backups stay untracked without dirtying `.gitignore`.
   - For user-owned global files: back up into `~/.brainfog-backups/<YYYYMMDD-HHMMSS>/` so personal global configs never enter a project repository.

## Execution & Verification

1. If `brainfog-scan` (`../../scripts/brainfog-scan.sh` or `brainfog-scan.ps1` with `--mode workspace`) has not run yet in this session, run it first to capture the baseline `harnessTokens`.
2. After user approval and backup creation, apply minimal, lossless edits:
   - Remove verified dead file/script references or update them to their current paths.
   - Merge duplicate rules and preserve every distinct constraint, convention, and safety guardrail.
   - When extracting task-specific reference blocks (>40 lines) out of always-on files into an on-demand `SKILL.md`, give the new skill a precise, narrow `description` so it loads only when relevant.
3. Re-run `brainfog-scan --mode workspace` (or recompute via fallback) and report:
   - Exact **Before → After** always-on tokens per harness and percentage saved.
   - Backup location (`.brainfog-backups/<timestamp>/`) for one-step rollback.
