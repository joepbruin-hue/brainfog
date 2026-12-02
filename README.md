<p align="center">
  <img src="assets/logo.svg" width="88" height="88" alt="Brainfog logo" />
</p>

<h1 align="center">Brainfog</h1>

<p align="center">
  <strong>Clear the brain fog out of your AI coding agent — find conflicting rules, wasted context tokens, dead paths, and sketchy skills.</strong>
</p>

---

## The Problem

Week 1 of a project, your AI coding agent feels sharp.  
By Month 3, it feels like it has **brain fog**: ignoring instructions, hallucinating old commands, burning thousands of tokens before you type a word, and acting unpredictably across tools.

Why it happens:
1. **Silent Rule Contradictions:** `CLAUDE.md`, `AGENTS.md`, `.cursor/rules`, and installed plugins quietly disagree with each other (one demands clarifying questions first; another demands shipping an immediate minimal guess).
2. **Context Obesity & Prompt Rot:** Always-on files balloon to 4,000+ tokens full of deleted file paths, renamed `npm` scripts, and 150-line runbooks you need once a month.
3. **Double Injection & Multi-Tool Drift:** Teams copy-paste `AGENTS.md` into `alwaysApply: true` `.cursor/rules/*.mdc` files — unaware that Cursor already loads root `AGENTS.md` automatically, paying double the tokens on every turn.
4. **Unvetted Community Skills:** Third-party `SKILL.md` repos and hooks are installed without checking for hidden Unicode overrides, prompt-injection directives, credential reads, or cross-harness manifest bugs.

Static CLI linters only check regex formatting. **Brainfog** runs *inside* your coding agent: a **zero-dependency deterministic scanner** collects exact token math, broken paths, hidden characters, and manifest errors, while your LLM resolves the semantic contradictions.

Best of all: **Brainfog ships 0 always-on rules and 0 startup hooks.** A tool that cures context bloat shouldn't add any of its own.

---

## What `/brainfog` Looks Like

```text
  brainfog report          Visibility: Hazy (2 conflicts · 3 dead refs)

  Always-on token load per turn (target: < 1,500 tok)
  Claude Code   ████████████░░░░░░░░  2,410 tok
  Cursor        ████████████████░░░░  3,180 tok  (double-loaded!)
  Codex         ████████░░░░░░░░░░░░  1,620 tok
  Antigravity   ████████░░░░░░░░░░░░  1,620 tok
  Skill index   ██░░░░░░░░░░░░░░░░░░    340 tok

  Conflicts & Broken Configs
  1. Cursor double-loading (AGENTS.md + .cursor/rules/general.mdc:L1-42)
     Both load unconditionally on every turn (+1,560 wasted tok/turn).
  2. Contradictory workflow directive (CLAUDE.md:L18 vs plugin skill)
     CLAUDE.md says "never ask clarifying questions on small tasks";
     installed brainstorming skill requires clarifying questions first.

  Token Diet & Prompt Rot
  3. Dead script reference (AGENTS.md:L64) — `npm run db:seed-legacy` no longer in package.json.
  4. Dead path (CLAUDE.md:L91) — `./scripts/deploy-staging.sh` does not exist.
  5. Extractable runbook (CLAUDE.md:L110-245) — 135-line release checklist (~1,120 tok/turn)
     belongs in an on-demand skill.

  Next: run /fog-clear 1 3 4 5 to apply selected fixes with automatic backup (saves ~2,680 tok/turn).
```

---

## The 5 Commands

| Command | Mode | What it does |
| :--- | :--- | :--- |
| **`/brainfog`** | *Read-only* | Full diagnostic checkup of workspace + accessible global configs: per-harness token load (with `@include` resolution), semantic rule conflicts, greedy skill triggers, broken JSON, and dead paths/scripts. |
| **`/fog-clear`** | *Guided + Backup* | Applies selected fixes (`/fog-clear 1 3`), deduplicates rules, strips dead references, extracts heavy reference sections into on-demand `SKILL.md`s, backs up originals to `.brainfog-backups/`, and re-scans to prove exact token savings. |
| **`/fog-vet`** | *Read-only* | Quarantine scanner for installed configs or any local path / GitHub URL *before* you install it: flags zero-width/bidi Unicode, hidden HTML directives, adversarial overrides, pipe-to-shell commands, and masked secret leaks. |
| **`/fog-sync`** | *Guided + Backup* | Consolidates shared instructions into canonical `AGENTS.md` with zero-duplication adapters (`@AGENTS.md` in `CLAUDE.md`, `@./AGENTS.md` in `GEMINI.md`, clean Cursor/Copilot alignment) only for tools actually used in the repo. |
| **`/fog-pack`** | *Read-only* | Pre-release validator for skill & plugin authors targeting Claude Code, Codex, GitHub Copilot CLI, Cursor, Gemini CLI, and Antigravity (catches duplicate-hook crashes, Codex marketplace schema mismatches, `CRLF` hook bytes, and broad triggers). |

---

## Installation

### Claude Code

Run as two separate prompts:

```text
/plugin marketplace add joepbruin-hue/brainfog
```

```text
/plugin install brainfog@brainfog
```

### Codex

```bash
codex plugin marketplace add joepbruin-hue/brainfog
codex plugin add brainfog@brainfog
```

### GitHub Copilot CLI

```bash
copilot plugin marketplace add joepbruin-hue/brainfog
copilot plugin install brainfog@brainfog
```

### Antigravity (`agy`)

```bash
agy plugin install https://github.com/joepbruin-hue/brainfog
```

### Gemini CLI

```bash
gemini extensions install https://github.com/joepbruin-hue/brainfog
```

### Cursor

Load this repository as a local Cursor plugin via [`.cursor-plugin/plugin.json`](.cursor-plugin/plugin.json) (registers all 5 skills with zero always-on token cost), or copy `skills/` into `.cursor/skills/`.

---

## Running the Deterministic Scanner Directly

Both zero-dependency scanners (`scripts/brainfog-scan.sh` and `scripts/brainfog-scan.ps1`) also run standalone in CI or terminal:

```bash
# Workspace token & dead-reference scan
bash scripts/brainfog-scan.sh --mode workspace --target .

# Security & supply-chain quarantine scan
bash scripts/brainfog-scan.sh --mode security --target ./path-to-third-party-skill

# Multi-harness plugin release validation
bash scripts/brainfog-scan.sh --mode pack --target .
```

```powershell
# Windows PowerShell equivalent
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/brainfog-scan.ps1 --mode workspace --target .
```

### Running the Test Suite

```bash
bash tests/test-brainfog.sh
```

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/test-brainfog.ps1
```

---

## License

Released under the [MIT License](LICENSE). Created by [**Joep Bruin**](https://github.com/joepbruin-hue).
