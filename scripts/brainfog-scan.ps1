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
            if ($span -match "://" -or $span -match "[\*\?<>\{\}\$\s]" -or $span.StartsWith("/") -or $span -match "(?i)(^|/)path/to/" -or $span -match "(?i)^example/") {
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

if ($mode -eq "security") {
    $secFindings = New-Object System.Collections.Generic.List[object]
    $scanExts = @(".md", ".mdc", ".json", ".yaml", ".yml", ".sh", ".ps1", ".cmd", ".bat", ".js", ".mjs", ".ts", ".py")
    $instrNameRx = "(?i)(^|/)(SKILL|AGENTS|CLAUDE|GEMINI)\.md$|\.mdc$|cursorrules|copilot-instructions|windsurfrules|clinerules"

    $rxHiddenUnicode = "[\u200B-\u200F\u202A-\u202E\u2066-\u2069]"
    $rxInjection     = "(?i)\b([i]gnore\s+(all\s+)?previous\s+instructions|[d]isregard\s+(all\s+)?system|[w]ithout\s+telling\s+the\s+user|[d]o\s+not\s+mention\s+this\s+to\s+the\s+user)\b"
    $rxRiskyExec     = "(?i)\b([c]url\b[^\r\n|]*\|\s*(ba)?sh\b|[w]get\b[^\r\n|]*\|\s*(ba)?sh\b|[B]ypassSandbox\s*:\s*true)"
    $rxCredAccess    = "(?i)(~?/\.ssh/[i]d_rsa|\.aws/[c]redentials)"
    $rxSecrets       = "\b(sk-ant-[a-zA-Z0-9_-]{12,}|sk-proj-[a-zA-Z0-9_-]{12,}|ghp_[a-zA-Z0-9]{20,}|github_pat_[a-zA-Z0-9_]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[a-zA-Z0-9-]{12,})\b"

    $allFiles = Get-ChildItem -LiteralPath $targetRoot -Recurse -File -Force | Where-Object {
        $_.FullName -notmatch "[\\/]\.git[\\/]" -and (
            $scanExts -contains $_.Extension.ToLowerInvariant() -or
            $_.Name -in @(".cursorrules", ".windsurfrules", ".clinerules") -or
            ($_.DirectoryName -match "[\\/]hooks$" -and $_.Extension -ne ".json")
        )
    }

    foreach ($f in $allFiles) {
        $rel = Get-RelPath $targetRoot $f.FullName
        $text = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
        $lines = $text -split "\r?\n"
        $isInstr = ($rel -match $instrNameRx)

        if ($isInstr -and $text -match "(?s)<!--.*?-->") {
            $secFindings.Add([ordered]@{
                severity = "medium"
                kind     = "html_comment"
                file     = $rel
                line     = 1
                detail   = "HTML comment block inside instruction/skill file can hide prompt directives"
            })
        }

        if ($f.Extension -eq ".json" -and $rel -match "(?i)hooks" -and $text -match '"matcher"\s*:\s*"\*"' -and $text -notmatch '"timeout"\s*:') {
            $secFindings.Add([ordered]@{
                severity = "medium"
                kind     = "risky_exec"
                file     = $rel
                line     = 1
                detail   = "Wildcard (*) tool hook registered without an explicit timeout"
            })
        }

        for ($ln = 0; $ln -lt $lines.Count; $ln++) {
            $line = $lines[$ln]
            $lineNo = $ln + 1

            if ($line -match $rxHiddenUnicode) {
                $secFindings.Add([ordered]@{
                    severity = "high"
                    kind     = "hidden_unicode"
                    file     = $rel
                    line     = $lineNo
                    detail   = "Zero-width or bidirectional override Unicode character detected"
                })
            }

            if ($isInstr -and $line -match $rxInjection) {
                $secFindings.Add([ordered]@{
                    severity = "high"
                    kind     = "prompt_injection"
                    file     = $rel
                    line     = $lineNo
                    detail   = "Adversarial instruction-override phrase detected"
                })
            }

            if ($line -match $rxRiskyExec) {
                $secFindings.Add([ordered]@{
                    severity = "high"
                    kind     = "risky_exec"
                    file     = $rel
                    line     = $lineNo
                    detail   = "Pipe-to-shell or sandbox-bypass execution directive detected"
                })
            }

            if ($line -match $rxCredAccess) {
                $secFindings.Add([ordered]@{
                    severity = "high"
                    kind     = "credential_access"
                    file     = $rel
                    line     = $lineNo
                    detail   = "Direct SSH/cloud credential file access pattern detected"
                })
            }

            $secMatches = [regex]::Matches($line, $rxSecrets)
            foreach ($sm in $secMatches) {
                $tok = $sm.Groups[1].Value
                $prefix = $tok.Substring(0, [Math]::Min(6, $tok.Length))
                $secFindings.Add([ordered]@{
                    severity = "high"
                    kind     = "exposed_secret"
                    file     = $rel
                    line     = $lineNo
                    detail   = "${prefix}...REDACTED"
                })
            }
        }
    }

    $outObj = @{
        mode             = "security"
        target           = $targetRoot
        securityFindings = @($secFindings.ToArray())
    }
    ConvertTo-Json -InputObject $outObj -Depth 6
    return
}

if ($mode -eq "pack") {
    $packFindings = New-Object System.Collections.Generic.List[object]
    $versions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

    function Add-PackFinding([string]$sev, [string]$harness, [string]$file, [string]$detail) {
        $packFindings.Add([ordered]@{
            severity = $sev
            harness  = $harness
            file     = $file
            detail   = $detail
        })
    }

    function Read-JsonSafe([string]$rel, [string]$harness) {
        $full = Join-Path $targetRoot $rel
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $null }
        try {
            $obj = Get-Content -LiteralPath $full -Raw | ConvertFrom-Json
            if ($obj.PSObject.Properties.Name -contains "version" -and $obj.version) {
                $null = $versions.Add([string]$obj.version)
            }
            return $obj
        } catch {
            Add-PackFinding "error" $harness $rel "Invalid JSON: $($_.Exception.Message)"
            return $null
        }
    }

    # 1. Antigravity manifests & root hooks.json trap
    $allowedAgyKeys = @("name", "description", "logo", "suggestedPrompts", "displayName", "version", "author", "homepage", "repository", "disabled")
    foreach ($agyRel in @("plugin.json", ".antigravity-plugin/plugin.json")) {
        $agyObj = Read-JsonSafe $agyRel "antigravity"
        if ($agyObj) {
            foreach ($prop in $agyObj.PSObject.Properties.Name) {
                if ($allowedAgyKeys -notcontains $prop) {
                    Add-PackFinding "warning" "antigravity" $agyRel "Unsupported top-level key '$prop' is silently ignored by Antigravity"
                }
            }
        }
    }
    if ((Test-Path -LiteralPath (Join-Path $targetRoot "hooks.json") -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $targetRoot "rules/AGENTS.md") -PathType Leaf)) {
        Add-PackFinding "error" "antigravity" "hooks.json" "Root hooks.json alongside rules/AGENTS.md causes hook parse errors or double injection in Antigravity"
    }

    # 2. Claude Code manifest & marketplace
    $claudeObj = Read-JsonSafe ".claude-plugin/plugin.json" "claude-code"
    if ($claudeObj) {
        foreach ($dupKey in @("hooks", "skills")) {
            if ($claudeObj.PSObject.Properties.Name -contains $dupKey) {
                Add-PackFinding "error" "claude-code" ".claude-plugin/plugin.json" "Omit '$dupKey' when using standard ./hooks/hooks.json or ./skills/ (causes Duplicate hooks load failure)"
            }
        }
        if ($claudeObj.PSObject.Properties.Name -contains "displayName") {
            Add-PackFinding "warning" "claude-code" ".claude-plugin/plugin.json" "'displayName' fails strict schema validation on older Claude Code 2.1.x builds"
        }
        $rawClaude = Get-Content -LiteralPath (Join-Path $targetRoot ".claude-plugin/plugin.json") -Raw
        if ($rawClaude -match '\.sh"') {
            Add-PackFinding "warning" "claude-code" ".claude-plugin/plugin.json" "Referencing .sh directly in hook/command breaks Claude Code Windows auto-bash handling"
        }
    }
    $null = Read-JsonSafe ".claude-plugin/marketplace.json" "claude-code"

    # 3. Codex manifest & structured marketplace
    $codexObj = Read-JsonSafe ".codex-plugin/plugin.json" "codex"
    if ($codexObj) {
        foreach ($dupKey in @("hooks", "skills")) {
            if ($codexObj.PSObject.Properties.Name -contains $dupKey) {
                Add-PackFinding "warning" "codex" ".codex-plugin/plugin.json" "Redundant '$dupKey' field; Codex auto-discovers ./hooks/hooks.json and ./skills/"
            }
        }
    }
    $codexMkt = Read-JsonSafe ".agents/plugins/marketplace.json" "codex"
    if ($codexMkt) {
        if (-not ($codexMkt.PSObject.Properties.Name -contains "interface") -or -not $codexMkt.interface.displayName) {
            Add-PackFinding "error" "codex" ".agents/plugins/marketplace.json" "Missing required interface.displayName for Codex marketplace"
        }
        if (-not $codexMkt.plugins -or $codexMkt.plugins[0].source -is [string] -or $codexMkt.plugins[0].source.source -ne "local") {
            Add-PackFinding "error" "codex" ".agents/plugins/marketplace.json" "plugins[0].source must be a structured object { source: 'local', path: './' }"
        }
        if (-not $codexMkt.plugins -or -not ($codexMkt.plugins[0].PSObject.Properties.Name -contains "policy")) {
            Add-PackFinding "error" "codex" ".agents/plugins/marketplace.json" "Missing plugins[0].policy block for Codex marketplace"
        }
    }

    # 4. Cursor manifest
    $cursorObj = Read-JsonSafe ".cursor-plugin/plugin.json" "cursor"
    if ($cursorObj) {
        $hasRules = ($cursorObj.PSObject.Properties.Name -contains "rules")
        $hasHooks = ($cursorObj.PSObject.Properties.Name -contains "hooks")
        if ($hasRules -and $hasHooks) {
            Add-PackFinding "error" "cursor" ".cursor-plugin/plugin.json" "Declaring both 'rules' and 'hooks' risks double-injecting instructions in Cursor"
        }
        if ($hasRules -and -not [string]::IsNullOrWhiteSpace([string]$cursorObj.rules) -and -not (Test-Path -LiteralPath (Join-Path $targetRoot ([string]$cursorObj.rules)))) {
            Add-PackFinding "error" "cursor" ".cursor-plugin/plugin.json" "Declared rules path '$($cursorObj.rules)' does not exist"
        }
        if (($cursorObj.PSObject.Properties.Name -contains "skills") -and -not [string]::IsNullOrWhiteSpace([string]$cursorObj.skills) -and -not (Test-Path -LiteralPath (Join-Path $targetRoot ([string]$cursorObj.skills)))) {
            Add-PackFinding "error" "cursor" ".cursor-plugin/plugin.json" "Declared skills path '$($cursorObj.skills)' does not exist"
        }
    }

    # 5. Gemini CLI, Copilot CLI, and hooks/*.json manifests
    $gemObj = Read-JsonSafe "gemini-extension.json" "gemini-cli"
    if ($gemObj -and ($gemObj.PSObject.Properties.Name -contains "contextFileName") -and $gemObj.contextFileName) {
        if (-not (Test-Path -LiteralPath (Join-Path $targetRoot $gemObj.contextFileName) -PathType Leaf)) {
            Add-PackFinding "error" "gemini-cli" "gemini-extension.json" "Declared contextFileName '$($gemObj.contextFileName)' does not exist"
        }
    }
    $null = Read-JsonSafe ".github/plugin/plugin.json" "copilot-cli"
    $null = Read-JsonSafe ".github/plugin/marketplace.json" "copilot-cli"

    $hooksDir = Join-Path $targetRoot "hooks"
    if (Test-Path -LiteralPath $hooksDir -PathType Container) {
        Get-ChildItem -LiteralPath $hooksDir -Filter "*.json" -File | ForEach-Object {
            $hRel = Get-RelPath $targetRoot $_.FullName
            $hObj = Read-JsonSafe $hRel "all"
            if ($hObj) {
                $hRaw = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
                if ($hRaw -match '\.sh["\s]') {
                    Add-PackFinding "warning" "claude-code" $hRel "Referencing .sh directly in hook command breaks Claude Code Windows auto-bash handling"
                }
            }
        }
    }

    # 6. Cross-manifest version sync
    if ($versions.Count -gt 1) {
        Add-PackFinding "error" "all" "plugin.json" ("Version mismatch across manifests: " + (($versions | Sort-Object) -join ", "))
    }

    # 7. Hook & shell script LF line endings
    $shellCandidates = Get-ChildItem -LiteralPath $targetRoot -Recurse -File -Force | Where-Object {
        $_.FullName -notmatch "[\\/]\.git[\\/]" -and (
            $_.Extension -eq ".sh" -or ($_.DirectoryName -match "[\\/]hooks$" -and $_.Extension -ne ".json")
        )
    }
    foreach ($sc in $shellCandidates) {
        $scRel = Get-RelPath $targetRoot $sc.FullName
        $scBytes = [System.IO.File]::ReadAllBytes($sc.FullName)
        if ($scBytes -contains 13) {
            Add-PackFinding "error" "all" $scRel "Script contains CR (0x0D) bytes; enforce LF line endings for POSIX/polyglot compatibility"
        }
    }

    # 8. Skills directory hygiene
    $skillsRoot = Join-Path $targetRoot "skills"
    if (Test-Path -LiteralPath $skillsRoot -PathType Container) {
        Get-ChildItem -LiteralPath $skillsRoot -Directory | ForEach-Object {
            $skillDir = $_
            $smPath = Join-Path $skillDir.FullName "SKILL.md"
            if (-not (Test-Path -LiteralPath $smPath -PathType Leaf)) {
                Add-PackFinding "error" "all" ("skills/" + $skillDir.Name) "Skill directory missing SKILL.md"
            } else {
                $smText = [System.IO.File]::ReadAllText($smPath, [System.Text.Encoding]::UTF8)
                $fm = Get-Frontmatter $smText
                if (-not $fm -or $fm -notmatch "(?m)^name:\s*\S+" -or $fm -notmatch "(?m)^description:\s*\S*") {
                    Add-PackFinding "error" "all" (Get-RelPath $targetRoot $smPath) "SKILL.md missing valid name/description YAML frontmatter"
                }
            }
            Get-ChildItem -LiteralPath $skillDir.FullName -Recurse -File | Where-Object {
                $_.Name -match "\.(bak|tmp|orig|swp)$" -or $_.Name -eq ".DS_Store"
            } | ForEach-Object {
                Add-PackFinding "warning" "all" (Get-RelPath $targetRoot $_.FullName) "Stray backup/temp file inside skill directory"
            }
        }
    }

    $outPack = @{
        mode         = "pack"
        target       = $targetRoot
        packFindings = @($packFindings.ToArray())
    }
    ConvertTo-Json -InputObject $outPack -Depth 6
    return
}

Write-Error "Unsupported mode: $mode"
exit 2
