---
name: fog-sync
description: >
  Synchronize multi-tool AI instruction files (AGENTS.md, CLAUDE.md, GEMINI.md,
  .cursor/rules, and .github/copilot-instructions.md) around canonical AGENTS.md
  without copy-paste drift or Cursor double-injection. Use for /fog-sync or
  "sync my CLAUDE.md and AGENTS.md".
---

# Fog Sync — Zero-Duplication Multi-Harness Alignment

Keep project instructions aligned across AI coding tools from a single canonical source of truth (`AGENTS.md`).

## Architecture Rules (Preventing Double-Loading)

- **Canonical Source (`AGENTS.md`):** Codex, modern Cursor, and Antigravity all load root `AGENTS.md` natively. Shared project rules live here once.
- **Opt-In Adapter Shims Only:** Only update or create adapter files for harnesses **already present** in the repository (or explicitly requested by the user) — never litter a repo with config files for tools the team does not use:
  - **Claude Code (`CLAUDE.md`):** Use `@AGENTS.md` at the top (Claude Code natively expands `@` file imports), followed only by genuinely Claude-specific notes if any exist.
  - **Gemini CLI (`GEMINI.md`):** Use `@./AGENTS.md` (plus any Gemini-only notes).
  - **Cursor (`.cursor/rules/*.mdc` & `.cursorrules`):** Because Cursor already loads root `AGENTS.md`, **never** generate an `alwaysApply: true` duplicate copy in `.cursor/rules/`. Migrate general `alwaysApply: true` rules into `AGENTS.md`, and keep `.cursor/rules/*.mdc` strictly for glob-scoped file-type rules (`globs: *.tsx`, etc.).
  - **GitHub Copilot (`.github/copilot-instructions.md`):** Because Copilot does not expand `@AGENTS.md`, write a concise synced copy only if `.github/copilot-instructions.md` already exists or the user requested Copilot support.

## Safety & Execution Steps

1. Run `brainfog-scan --mode workspace --target "<workspace>"` (`../../scripts/brainfog-scan.sh` or `brainfog-scan.ps1`) to inventory existing instruction files and current `harnessTokens`.
2. Read all existing workspace instruction files, identify unique rules vs. drifted duplicates, and show the user the proposed consolidation plan (including any conflict requiring an A/B decision).
3. Wait for explicit user confirmation.
4. Back up every file to be modified or removed into `<workspace>/.brainfog-backups/<YYYYMMDD-HHMMSS>/` and add `.brainfog-backups/` to `.git/info/exclude` (when `.git` exists).
5. Write the consolidated `AGENTS.md` and relevant shims, then re-run `brainfog-scan --mode workspace` to confirm zero `doubleInjections`, zero `includeCycles`, and clean per-harness token counts.
