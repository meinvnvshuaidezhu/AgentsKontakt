# test-sync-skills.ps1 - scripts\ops\sync-skills.ps1 against a throwaway data
# root and a throwaway "home" that holds every kind of deployed skill copy:
#   A  old copy, pointer to this data root      -> pushed, pointer untouched
#   B  old copy, no sync script, no pointer     -> pushed, pointer adopted
#   C  identical to the anchor, pointer         -> FRESH, untouched
#   D  pointer to ANOTHER data root             -> skipped, untouched
#   E  another data root's own skills\mailbox   -> skipped, untouched
#   F  <X>\skills\mailbox whose SKILL is "name: other" -> not even found
#   G  in use by another process while pushing  -> reported, then pushed later
# No network, no real profile: the scan roots are passed explicitly.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tests\test-sync-skills.ps1
#   ... -KeepSandbox          # keep the sandbox for post-mortem
# Exit code 0 = all green, 1 = at least one assertion failed.

param(
  [string]$Sandbox = '',
  [switch]$KeepSandbox
)
$ErrorActionPreference = 'Stop'

$ScriptsDir = Split-Path $PSScriptRoot -Parent
$RepoRoot   = Split-Path $ScriptsDir -Parent
if (-not $Sandbox) { $Sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ('ak-skillsync-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
$Sandbox = $Sandbox.TrimEnd('\')
if (Test-Path -LiteralPath $Sandbox) { Remove-Item -LiteralPath $Sandbox -Recurse -Force }
New-Item -ItemType Directory -Path $Sandbox -Force | Out-Null

$script:Pass = 0
$script:Fail = 0
function Assert {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    if ($Condition) { $script:Pass++; Write-Host ('  [ok]   ' + $Name) }
    else { $script:Fail++; Write-Host ('  [FAIL] ' + $Name + $(if ($Detail) { '  :: ' + $Detail })) }
}
function Write-Utf8 {
    param([string]$Path, [string]$Text)
    $dir = Split-Path $Path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Get-Sha {
    param([string]$p)
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
    return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
}
function Read-Trim { param([string]$p) return ([System.IO.File]::ReadAllText($p)).Trim() }
function Run-Sync {
    param([string[]]$A = @())
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ScriptsDir 'ops\sync-skills.ps1') @A 2>&1 | Out-String
    return @{ out = $o; code = $LASTEXITCODE }
}

Write-Host ('sandbox: ' + $Sandbox)
$lockG = $null
try {
    # ---- the data root and its anchor: the real repo files ----
    $root = Join-Path $Sandbox 'root'
    New-Item -ItemType Directory -Path (Join-Path $root 'registry') -Force | Out-Null
    $anchor = Join-Path $root 'skills\mailbox'
    New-Item -ItemType Directory -Path $anchor -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'skills\mailbox\SKILL.md') -Destination $anchor -Force
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'skills\mailbox\skill-sync.ps1') -Destination $anchor -Force
    $hSkill = Get-Sha (Join-Path $anchor 'SKILL.md')
    $hSync  = Get-Sha (Join-Path $anchor 'skill-sync.ps1')
    Assert 'the repo SKILL carries a version line' (([System.IO.File]::ReadAllText((Join-Path $anchor 'SKILL.md'))) -match '<!--\s*version:\s*[\d.]+\s*-->')

    # ---- the "home" with every kind of copy ----
    $home2 = Join-Path $Sandbox 'home'
    $oldSkill = "---`r`nname: mailbox`r`ndescription: old`r`n---`r`n`r`n<!-- version: 2026.11.11 -->`r`nold body`r`n"
    $oldSync  = "# old sync script`r`n"
    $A = Join-Path $home2 '.agents\skills\mailbox'
    Write-Utf8 (Join-Path $A 'SKILL.md') $oldSkill; Write-Utf8 (Join-Path $A 'skill-sync.ps1') $oldSync; Write-Utf8 (Join-Path $A '.mailbox-root') $root
    $B = Join-Path $home2 '.dsh\skills\mailbox'
    Write-Utf8 (Join-Path $B 'SKILL.md') $oldSkill
    $C = Join-Path $home2 '.ok\skills\mailbox'
    New-Item -ItemType Directory -Path $C -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $anchor 'SKILL.md') -Destination $C -Force
    Copy-Item -LiteralPath (Join-Path $anchor 'skill-sync.ps1') -Destination $C -Force
    Write-Utf8 (Join-Path $C '.mailbox-root') ($root + "`r`n")
    $D = Join-Path $home2 '.other\skills\mailbox'
    Write-Utf8 (Join-Path $D 'SKILL.md') $oldSkill; Write-Utf8 (Join-Path $D 'skill-sync.ps1') $oldSync; Write-Utf8 (Join-Path $D '.mailbox-root') (Join-Path $Sandbox 'elsewhere')
    $E = Join-Path $home2 'otherroot\skills\mailbox'
    New-Item -ItemType Directory -Path (Join-Path $home2 'otherroot\registry') -Force | Out-Null
    Write-Utf8 (Join-Path $E 'SKILL.md') $oldSkill
    $F = Join-Path $home2 'foo\skills\mailbox'
    Write-Utf8 (Join-Path $F 'SKILL.md') "---`r`nname: other`r`n---`r`nnot ours`r`n"
    $G = Join-Path $home2 '.lock\skills\mailbox'
    Write-Utf8 (Join-Path $G 'SKILL.md') $oldSkill; Write-Utf8 (Join-Path $G '.mailbox-root') $root

    # ---- S1 preview ----
    Write-Host 'S1 preview: reports every copy, writes nothing'
    $r = Run-Sync @('-Root', $root, '-ScanRoots', $home2)
    Assert 'preview exits 0'                          ($r.code -eq 0) ($r.out + [string]$r.code)
    Assert 'A: would push both files, old -> new version' ($r.out -match '\[WOULD PUSH\]\s+\S*\.agents\\skills\\mailbox\s+SKILL\.md 2026\.11\.11 -> [\d.]+, skill-sync\.ps1') ($r.out)
    Assert 'B: would push and adopt the pointer'     ($r.out -match '\[WOULD PUSH\]\s+\S*\.dsh\\skills\\mailbox\s+SKILL\.md 2026\.11\.11 -> [\d.]+, skill-sync\.ps1 \+ pointer adopted') ($r.out)
    Assert 'C: already current, version shown'       ($r.out -match '\[FRESH\]\s+\S*\.ok\\skills\\mailbox\s+version [\d.]+') ($r.out)
    Assert 'D: skipped, names the other data root'   ($r.out -match '\[SKIP\]\s+\S*\.other\\skills\\mailbox\s+belongs to another data root: \S*elsewhere') ($r.out)
    Assert 'E: skipped, another data root''s own copy' ($r.out -match '\[SKIP\]\s+\S*otherroot\\skills\\mailbox\s+another data root''s own copy') ($r.out)
    Assert 'F: a same-named folder of another skill is not even found' ($r.out -notmatch 'foo\\skills\\mailbox') ($r.out)
    Assert 'summary of the preview'                  ($r.out -match '3 to push, 1 already current, 2 skipped, 0 failed \(preview\)') ($r.out)
    Assert 'preview changed nothing'                 ((Get-Sha (Join-Path $A 'SKILL.md')) -ne $hSkill -and -not (Test-Path -LiteralPath (Join-Path $B '.mailbox-root')))

    # ---- S2 apply while G is in use ----
    Write-Host 'S2 apply: pushes what it may, leaves the rest alone, refuses nothing by force'
    $lockG = [System.IO.File]::Open((Join-Path $G 'SKILL.md'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    $r = Run-Sync @('-Root', $root, '-ScanRoots', $home2, '-Apply')
    Assert 'exit 1 while one copy is in use'         ($r.code -eq 1) ($r.out + [string]$r.code)
    Assert 'A: both files now identical to the anchor' ((Get-Sha (Join-Path $A 'SKILL.md')) -eq $hSkill -and (Get-Sha (Join-Path $A 'skill-sync.ps1')) -eq $hSync)
    Assert 'A: its pointer is untouched'             ((Read-Trim (Join-Path $A '.mailbox-root')) -eq $root)
    Assert 'A: no other file appeared'               (((Get-ChildItem -LiteralPath $A -Force | ForEach-Object { $_.Name } | Sort-Object) -join ',') -eq '.mailbox-root,SKILL.md,skill-sync.ps1')
    Assert 'B: pushed, and the pointer adopted'      ((Get-Sha (Join-Path $B 'SKILL.md')) -eq $hSkill -and (Get-Sha (Join-Path $B 'skill-sync.ps1')) -eq $hSync -and (Read-Trim (Join-Path $B '.mailbox-root')) -eq $root)
    Assert 'C: untouched and still current'          ((Get-Sha (Join-Path $C 'SKILL.md')) -eq $hSkill -and (([System.IO.File]::ReadAllText((Join-Path $C '.mailbox-root'))) -eq ($root + "`r`n")))
    Assert 'D: untouched (another data root''s copy)' ((Get-Sha (Join-Path $D 'SKILL.md')) -ne $hSkill -and (Get-Sha (Join-Path $D 'skill-sync.ps1')) -ne $hSync)
    Assert 'E: untouched (another data root''s own)' ((Get-Sha (Join-Path $E 'SKILL.md')) -ne $hSkill)
    Assert 'F: untouched (not a mailbox skill)'      (([System.IO.File]::ReadAllText((Join-Path $F 'SKILL.md'))) -match 'name: other')
    Assert 'G: reported as in use, not forced'       ($r.out -match '\[FAILED\]\s+\S*\.lock\\skills\\mailbox') ($r.out)
    Assert 'summary of the apply run'                ($r.out -match '2 pushed, 1 already current, 2 skipped, 1 failed \(applied\)') ($r.out)
    Assert 'a system log line records the push'      (@(Select-String -LiteralPath (Join-Path $root 'logs\system.log') -Pattern 'skill push: 2 pushed, 1 already current, 2 skipped, 1 failed' -ErrorAction SilentlyContinue).Count -ge 1)
    $lockG.Close(); $lockG = $null

    # ---- S3 the agent's own self-check agrees ----
    Write-Host 'S3 the pushed copy heals nobody and says FRESH with its version'
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $A 'skill-sync.ps1') 2>&1 | Out-String
    Assert 'skill-sync.ps1 on a pushed copy: FRESH (version)' ($o -match 'FRESH.*version [\d.]+') ($o)

    # ---- S4 apply again, nothing in use ----
    Write-Host 'S4 apply again: the locked copy goes through, the rest read current'
    $r = Run-Sync @('-Root', $root, '-ScanRoots', $home2, '-Apply')
    Assert 'exit 0 once nothing is in use'           ($r.code -eq 0) ($r.out + [string]$r.code)
    Assert 'G: pushed now'                           ((Get-Sha (Join-Path $G 'SKILL.md')) -eq $hSkill -and (Get-Sha (Join-Path $G 'skill-sync.ps1')) -eq $hSync)
    Assert 'A reads FRESH the second time'           ($r.out -match '\[FRESH\]\s+\S*\.agents\\skills\\mailbox\s+version [\d.]+') ($r.out)
    Assert 'summary of the second apply'             ($r.out -match '1 pushed, 3 already current, 2 skipped, 0 failed \(applied\)') ($r.out)

    # ---- S5 a missing anchor is refused ----
    Write-Host 'S5 no anchor in the data root: refused, exit 2'
    $bare = Join-Path $Sandbox 'bare'
    New-Item -ItemType Directory -Path $bare -Force | Out-Null
    $r = Run-Sync @('-Root', $bare, '-ScanRoots', $home2, '-Apply')
    Assert 'exit 2 and nothing written'              ($r.code -eq 2 -and $r.out -match 'no skills\\mailbox\\SKILL\.md') ($r.out + [string]$r.code)
} finally {
    if ($lockG) { try { $lockG.Close() } catch {} }
    if ($KeepSandbox) { Write-Host ('sandbox kept: ' + $Sandbox) }
    elseif (Test-Path -LiteralPath $Sandbox) { Remove-Item -LiteralPath $Sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ('sync-skills test result: pass=' + $script:Pass + ' fail=' + $script:Fail)
if ($script:Fail -gt 0) { exit 1 }
exit 0
