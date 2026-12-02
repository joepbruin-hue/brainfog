$ErrorActionPreference = "Stop"

$mode = ""
$target = (Get-Location).Path
$includeGlobal = $false

for ($i = 0; $i -lt $args.Count; $i++) {
    switch ($args[$i]) {
        "--mode" {
            if ($i + 1 -ge $args.Count) { Write-Error "Missing value for --mode"; exit 2 }
            $mode = $args[++$i]
        }
        "--target" {
            if ($i + 1 -ge $args.Count) { Write-Error "Missing value for --target"; exit 2 }
            $target = $args[++$i]
        }
        "--include-global" {
            $includeGlobal = $true
        }
        default {
            Write-Error "Unknown argument: $($args[$i])"
            exit 2
        }
    }
}

if (-not $mode) {
    Write-Error "Usage: brainfog-scan --mode <workspace|security|pack> [--target <dir>] [--include-global]"
    exit 2
}

if (-not (Test-Path -LiteralPath $target)) {
    Write-Error "Target path does not exist: $target"
    exit 2
}

$targetRoot = (Resolve-Path -LiteralPath $target).Path.TrimEnd('\', '/')

function Get-TokenEstimate([int]$byteCount) {
    if ($byteCount -le 0) { return 0 }
    return [int][Math]::Ceiling($byteCount / 4.0)
}

function Get-RelPath([string]$baseDir, [string]$fullPath) {
    $normBase = $baseDir.Replace('\', '/').TrimEnd('/') + '/'
    $normFull = $fullPath.Replace('\', '/')
    if ($normFull.StartsWith($normBase, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $normFull.Substring($normBase.Length)
    }
    return $normFull
}

function Get-Frontmatter([string]$content) {
    if ($content -match "(?s)\A---\r?\n(.*?)\r?\n---") {
        return $Matches[1]
    }
    return ""
}

if ($mode -eq "workspace") {
    $filesList = New-Object System.Collections.Generic.List[object]
    $alwaysOnCursorMdc = New-Object System.Collections.Generic.List[string]
    $broadSkillTriggers = New-Object System.Collections.Generic.List[object]
    $jsonErrors = New-Object System.Collections.Generic.List[object]
    $deadReferences = New-Object System.Collections.Generic.List[object]
    $doubleInjections = New-Object System.Collections.Generic.List[object]
    $includeCycles = New-Object System.Collections.Generic.List[string]
    $skillIndexTokens = 0

    function Add-ScannedFile([string]$fullPath, [string]$scope, [string]$category, [string]$baseForRel) {
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { return $null }
        $bytes = [System.IO.File]::ReadAllBytes($fullPath)
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        $lineCount = if ($bytes.Length -eq 0) { 0 } else { ($text -split "\r?\n").Count }
        $rel = Get-RelPath $baseForRel $fullPath
        $entry = [ordered]@{
            path     = $rel
            scope    = $scope
            category = $category
            bytes    = $bytes.Length
            lines    = $lineCount
            tokens   = Get-TokenEstimate $bytes.Length
        }
        $filesList.Add($entry)
        return @{ Entry = $entry; Text = $text; FullPath = $fullPath }
    }

    $instructionDocs = New-Object System.Collections.Generic.List[object]

    foreach ($relCandidate in @(
        "AGENTS.md",
        "CLAUDE.md",
        "CLAUDE.local.md",
        "GEMINI.md",
        ".cursorrules",
        ".github/copilot-instructions.md",
        ".windsurfrules",
        ".clinerules"
    )) {
        $full = Join-Path $targetRoot $relCandidate
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $added = Add-ScannedFile $full "workspace" "always_on" $targetRoot
            if ($added) { $instructionDocs.Add($added) }
        }
    }

    $cursorRulesDir = Join-Path $targetRoot ".cursor/rules"
    if (Test-Path -LiteralPath $cursorRulesDir -PathType Container) {
        Get-ChildItem -LiteralPath $cursorRulesDir -Filter "*.mdc" -File | ForEach-Object {
            $raw = [System.IO.File]::ReadAllText($_.FullName)
            $fm = Get-Frontmatter $raw
            $isAlways = ($fm -match "(?m)^\s*alwaysApply:\s*true\b")
            $cat = if ($isAlways) { "always_on" } else { "scoped_rule" }
            $added = Add-ScannedFile $_.FullName "workspace" $cat $targetRoot
            if ($added) {
                $instructionDocs.Add($added)
                if ($isAlways) { $alwaysOnCursorMdc.Add($added.Entry.path) }
            }
        }
    }

    $ghInstrDir = Join-Path $targetRoot ".github/instructions"
    if (Test-Path -LiteralPath $ghInstrDir -PathType Container) {
        Get-ChildItem -LiteralPath $ghInstrDir -Filter "*.instructions.md" -File | ForEach-Object {
            $added = Add-ScannedFile $_.FullName "workspace" "scoped_rule" $targetRoot
            if ($added) { $instructionDocs.Add($added) }
        }
    }

    foreach ($skillRootRel in @(".claude/skills", ".agents/skills", "skills")) {
        $sDir = Join-Path $targetRoot $skillRootRel
        if (Test-Path -LiteralPath $sDir -PathType Container) {
            Get-ChildItem -LiteralPath $sDir -Directory | ForEach-Object {
                $sm = Join-Path $_.FullName "SKILL.md"
                if (Test-Path -LiteralPath $sm -PathType Leaf) {
                    $added = Add-ScannedFile $sm "workspace" "skill" $targetRoot
                    if ($added) {
                        $fm = Get-Frontmatter $added.Text
                        $fmBytes = [System.Text.Encoding]::UTF8.GetByteCount($fm)
                        $skillIndexTokens += Get-TokenEstimate $fmBytes
                        if ($fm.Length -gt 600 -or $fm -match "(?i)\b(any coding task|every message|all prompts|always invoke|every turn)\b") {
                            $broadSkillTriggers.Add([ordered]@{
                                file   = $added.Entry.path
                                reason = "Overly broad trigger description risks hijacking unrelated prompts"
                            })
                        }
                    }
                }
            }
        }
    }

    foreach ($cfgRel in @(".mcp.json", ".cursor/mcp.json", ".claude/settings.json", ".claude/settings.local.json")) {
        $cfgFull = Join-Path $targetRoot $cfgRel
        if (Test-Path -LiteralPath $cfgFull -PathType Leaf) {
            $added = Add-ScannedFile $cfgFull "workspace" "config" $targetRoot
            if ($added) {
                try {
                    $null = $added.Text | ConvertFrom-Json
                } catch {
                    $jsonErrors.Add([ordered]@{
                        file  = $added.Entry.path
                        error = $_.Exception.Message
                    })
                }
            }
        }
    }

    if ($includeGlobal) {
        $homeDir = [Environment]::GetFolderPath("UserProfile")
        if ($homeDir) {
            foreach ($gRel in @(
                ".claude/CLAUDE.md",
                ".codex/AGENTS.md",
                ".gemini/GEMINI.md"
            )) {
                $gFull = Join-Path $homeDir $gRel
                if (Test-Path -LiteralPath $gFull -PathType Leaf) {
                    $null = Add-ScannedFile $gFull "global" "always_on" $homeDir
                }
            }
        }
    }

    # Per-harness effective bytes with 1-level/recursive @include resolution & cycle guard
    function Measure-HarnessTokens([string[]]$entryRelPaths, [bool]$expandIncludes) {
        $visited = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $totalBytes = 0

        function Visit-Doc([string]$fullPath, [string]$fromRel) {
            if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { return 0 }
            $resolved = (Resolve-Path -LiteralPath $fullPath).Path
            $thisRel = Get-RelPath $targetRoot $resolved
            if (-not $visited.Add($resolved)) {
                if ($fromRel) {
                    $cycleStr = "$fromRel -> $thisRel"
                    if (-not $includeCycles.Contains($cycleStr)) {
                        $includeCycles.Add($cycleStr)
                    }
                }
                return 0
            }
            $rawBytes = [System.IO.File]::ReadAllBytes($resolved)
            $sum = $rawBytes.Length
            if ($expandIncludes) {
                $txt = [System.Text.Encoding]::UTF8.GetString($rawBytes)
                $parentDir = Split-Path -Parent $resolved
                foreach ($line in ($txt -split "\r?\n")) {
                    if ($line -match "^\s*@([^\s`"'<>]+)\s*$") {
                        $incRef = $Matches[1]
                        $incFull = Join-Path $parentDir $incRef
                        if (Test-Path -LiteralPath $incFull -PathType Leaf) {
                            $sum += Visit-Doc $incFull $thisRel
                        }
                    }
                }
            }
            return $sum
        }

        foreach ($rel in $entryRelPaths) {
            $full = Join-Path $targetRoot $rel
            $totalBytes += Visit-Doc $full ""
        }
        return Get-TokenEstimate $totalBytes
    }

    $cursorEntries = @("AGENTS.md", ".cursorrules") + @($alwaysOnCursorMdc)
    $harnessTokens = [ordered]@{
        claudeCode  = Measure-HarnessTokens @("CLAUDE.md", "CLAUDE.local.md") $true
        cursor      = Measure-HarnessTokens $cursorEntries $false
        codex       = Measure-HarnessTokens @("AGENTS.md") $false
        copilot     = Measure-HarnessTokens @(".github/copilot-instructions.md", "AGENTS.md") $false
        geminiCli   = Measure-HarnessTokens @("GEMINI.md") $true
        antigravity = Measure-HarnessTokens @("AGENTS.md", "GEMINI.md") $true
    }

    if ((Test-Path -LiteralPath (Join-Path $targetRoot "AGENTS.md") -PathType Leaf) -and
        ($alwaysOnCursorMdc.Count -gt 0 -or (Test-Path -LiteralPath (Join-Path $targetRoot ".cursorrules") -PathType Leaf))) {
        $doubleInjections.Add([ordered]@{
            harness = "cursor"
            reason  = "Cursor loads root AGENTS.md automatically alongside alwaysApply .cursor/rules/*.mdc or .cursorrules"
        })
    }

    # Package.json scripts lookup for dead_npm_script checks
    $pkgScripts = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $hasPkgJson = $false
    $pkgPath = Join-Path $targetRoot "package.json"
    if (Test-Path -LiteralPath $pkgPath -PathType Leaf) {
        try {
            $pkgObj = Get-Content -LiteralPath $pkgPath -Raw | ConvertFrom-Json
            $hasPkgJson = $true
            if ($pkgObj.scripts) {
                foreach ($p in $pkgObj.scripts.PSObject.Properties) {
                    $null = $pkgScripts.Add($p.Name)
                }
            }
        } catch {}
    }

    $seenDead = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $knownDirPrefixes = "^(\./|\.\./|(src|scripts|docs|lib|app|packages|tests|bin|config|tools|\.claude|\.cursor|\.github|\.agents)/)"

    foreach ($doc in $instructionDocs) {
        $docRel = $doc.Entry.path
        $docDir = Split-Path -Parent $doc.FullPath
        $txt = $doc.Text

        # 1. @include dead paths
        foreach ($line in ($txt -split "\r?\n")) {
            if ($line -match "^\s*@([^\s`"'<>]+)\s*$") {
                $incRef = $Matches[1]
                if ($incRef -notmatch "[\*\?<>]" -and $incRef -notmatch "://") {
                    $cand = Join-Path $docDir $incRef
                    if (-not (Test-Path -LiteralPath $cand)) {
                        $key = "$docRel|dead_path|@$incRef"
                        if ($seenDead.Add($key)) {
                            $deadReferences.Add([ordered]@{ file = $docRel; kind = "dead_path"; ref = "@$incRef" })
                        }
                    }
                }
            }
        }

        # 2. Inline code spans (`...`)
        $codeMatches = [regex]::Matches($txt, '`([^`\r\n]+)`')
        foreach ($m in $codeMatches) {
            $span = $m.Groups[1].Value.Trim()
            if (-not $span) { continue }

            # Check npm run <script> / pnpm run <script>
            if ($hasPkgJson -and $span -match "^(?:npm\s+run|pnpm\s+run)\s+([a-zA-Z0-9_:.-]+)(\s|$)") {
                $scr = $Matches[1]
                if (-not $pkgScripts.Contains($scr)) {
                    $key = "$docRel|dead_npm_script|$scr"
                    if ($seenDead.Add($key)) {
                        $deadReferences.Add([ordered]@{ file = $docRel; kind = "dead_npm_script"; ref = $scr })
                    }
                }
                continue
            }

            # Check path-like inline references
            if ($span -match "://" -or $span -match "[\*\?<>\{\}\s]" -or $span.StartsWith("/") -or $span -match "(?i)(^|/)path/to/" -or $span -match "(?i)^example/") {
                continue
            }
            $cleanPath = $span -replace ":L?\d+(-\d+)?$", ""
            if ($cleanPath -match $knownDirPrefixes) {
                $resolvedCand = Join-Path $targetRoot $cleanPath
                $resolvedRelDoc = Join-Path $docDir $cleanPath
                if (-not (Test-Path -LiteralPath $resolvedCand) -and -not (Test-Path -LiteralPath $resolvedRelDoc)) {
                    $key = "$docRel|dead_path|$cleanPath"
                    if ($seenDead.Add($key)) {
                        $deadReferences.Add([ordered]@{ file = $docRel; kind = "dead_path"; ref = $cleanPath })
                    }
                }
            }
        }
    }

    $result = @{
        mode               = "workspace"
        target             = $targetRoot
        files              = @($filesList.ToArray())
        harnessTokens      = $harnessTokens
        skillIndexTokens   = $skillIndexTokens
        doubleInjections   = @($doubleInjections.ToArray())
        includeCycles      = @($includeCycles.ToArray())
        deadReferences     = @($deadReferences.ToArray())
        jsonErrors         = @($jsonErrors.ToArray())
        broadSkillTriggers = @($broadSkillTriggers.ToArray())
    }

    ConvertTo-Json -InputObject $result -Depth 6
    return
}

Write-Error "Unsupported mode: $mode"
exit 2
