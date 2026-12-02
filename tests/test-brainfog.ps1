$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

function Fail($msg) {
    Write-Error "FAIL: $msg"
    exit 1
}

function Assert-True($cond, $msg) {
    if (-not $cond) { Fail $msg }
}

# --- Task 1 checks: Core repo files + --mode workspace scanner ---
Assert-True (Test-Path ".gitattributes") ".gitattributes missing"
Assert-True (Test-Path "LICENSE") "LICENSE missing"
Assert-True ((Get-Content -Raw "LICENSE") -match "Joep Bruin") "LICENSE missing Joep Bruin attribution"
Assert-True ((Test-Path "assets/logo.svg") -and (Get-Item "assets/logo.svg").Length -gt 0) "assets/logo.svg missing"
Assert-True (Test-Path "scripts/brainfog-scan.ps1") "scripts/brainfog-scan.ps1 missing"
Assert-True (Test-Path "scripts/brainfog-scan.sh") "scripts/brainfog-scan.sh missing"

$shBytes = [System.IO.File]::ReadAllBytes((Join-Path $RepoRoot "scripts/brainfog-scan.sh"))
Assert-True (-not ($shBytes -contains 13)) "scripts/brainfog-scan.sh must use LF line endings only"

$tmpBase = Join-Path ([System.IO.Path]::GetTempPath()) ("brainfog test " + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmpBase | Out-Null

try {
    # Fixture 1A: Workspace with @include, Cursor duplicate, dead path, dead npm script, broken JSON, broad skill, and safe examples
    $ws1 = Join-Path $tmpBase "space workspace"
    New-Item -ItemType Directory -Force -Path "$ws1/src", "$ws1/.cursor/rules", "$ws1/.claude/skills/greedy" | Out-Null
    [System.IO.File]::WriteAllText("$ws1/src/real.ts", "export const x = 1;`n")
    [System.IO.File]::WriteAllText("$ws1/package.json", '{"name":"demo","scripts":{"build":"tsc","test":"vitest"}}')
    [System.IO.File]::WriteAllText("$ws1/AGENTS.md", ("# Shared Project Rules`n`n" + ("Keep modules small and focused. " * 20) + "`n" + 'See `src/real.ts`, `./scripts/missing-deploy.sh`, `https://example.com/a/b`, `src/*.ts`, `path/to/demo.ts`, and `/fog-clear`. Run `npm run build` and `npm run vanished-script`.' + "`n"))
    [System.IO.File]::WriteAllText("$ws1/CLAUDE.md", "@AGENTS.md`nExtra Claude note.`n")
    [System.IO.File]::WriteAllText("$ws1/.cursor/rules/dup.mdc", "---`ndescription: Dup`nalwaysApply: true`n---`nDuplicate always-on rule.`n")
    [System.IO.File]::WriteAllText("$ws1/.mcp.json", "{ invalid json ")
    [System.IO.File]::WriteAllText("$ws1/.claude/skills/greedy/SKILL.md", "---`nname: greedy`ndescription: Use on any coding task and every message automatically.`n---`nBody`n")

    $rawJson = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "scripts/brainfog-scan.ps1") --mode workspace --target $ws1
    Assert-True ($LASTEXITCODE -eq 0) "workspace scan exited non-zero"
    $res = $rawJson | ConvertFrom-Json

    Assert-True ($res.mode -eq "workspace") "mode should be workspace"
    # Claude Code should expand @AGENTS.md, so claudeCode tokens > codex tokens (which only loads AGENTS.md) > 50
    Assert-True ($res.harnessTokens.codex -gt 50) "codex tokens should reflect AGENTS.md"
    Assert-True ($res.harnessTokens.claudeCode -gt $res.harnessTokens.codex) "claudeCode tokens must expand @AGENTS.md include"
    Assert-True ($res.doubleInjections.Count -ge 1) "Expected Cursor doubleInjection when AGENTS.md + alwaysApply .mdc coexist"

    $deadRefs = @($res.deadReferences | ForEach-Object { "$($_.kind):$($_.ref)" })
    Assert-True ($deadRefs -contains "dead_path:./scripts/missing-deploy.sh") "Expected dead_path for ./scripts/missing-deploy.sh (got: $($deadRefs -join ', '))"
    Assert-True ($deadRefs -contains "dead_npm_script:vanished-script") "Expected dead_npm_script for vanished-script (got: $($deadRefs -join ', '))"
    Assert-True (-not ($deadRefs -match "real\.ts|example\.com|\*\.ts|path/to|fog-clear|dead_npm_script:build")) "False positive in deadReferences: $($deadRefs -join ', ')"

    Assert-True ($res.jsonErrors.Count -ge 1) "Expected jsonErrors for broken .mcp.json"
    Assert-True ($res.broadSkillTriggers.Count -ge 1) "Expected broadSkillTriggers for greedy SKILL.md"

    # Fixture 1B: Mutual @include cycle termination check (CLAUDE.md <-> AGENTS.md)
    $wsCycle = Join-Path $tmpBase "cycle ws"
    New-Item -ItemType Directory -Force -Path $wsCycle | Out-Null
    [System.IO.File]::WriteAllText("$wsCycle/CLAUDE.md", "@AGENTS.md`nHello`n")
    [System.IO.File]::WriteAllText("$wsCycle/AGENTS.md", "@CLAUDE.md`nWorld`n")

    $cycleJson = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "scripts/brainfog-scan.ps1") --mode workspace --target $wsCycle
    Assert-True ($LASTEXITCODE -eq 0) "cycle scan exited non-zero"
    $cycleRes = $cycleJson | ConvertFrom-Json
    Assert-True ($cycleRes.includeCycles.Count -ge 1) "Expected includeCycles detection on mutual @include"
} finally {
    Remove-Item -Recurse -Force $tmpBase -ErrorAction SilentlyContinue
}

Write-Output "PASS: Task 1 workspace scanner checks passed"
