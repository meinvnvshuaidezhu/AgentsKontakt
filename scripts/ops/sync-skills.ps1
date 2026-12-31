# sync-skills.ps1 - push the data root's mailbox SKILL to every deployed copy.
#
# The SKILL exists in up to three copies on a machine (docs, the agent
# operation guide, section 6): the dev-tree master, the data-root copy (refreshed by every
# install) and the copy in each agent's skill folder - the one agents actually
# load. The last link used to be pull-only: an agent's skill-sync.ps1 heals its
# own copy the next time it invokes the skill. This script is the push. It runs
# at the end of install.ps1 (and by hand after a manual file copy), finds every
# deployed copy on this machine and makes each identical to the data-root copy.
# Old registry cards need nothing: a copy does not have to be registered.
#
# Discovery - a bounded scan, no full-disk search:
#   roots   %USERPROFILE% / %APPDATA% / %LOCALAPPDATA% (override: -ScanRoots)
#   depth   two levels down, folders shaped <X>\skills\mailbox. .NET Framework
#           cannot search across path separators and the profile holds junctions
#           that loop, so the walk goes level by level and skips reparse points.
#   accept  all three must hold: the leaf is "mailbox" right under a "skills"
#           folder, a SKILL.md sits inside, and its front matter says
#           "name: mailbox". A same-named folder of some other project is
#           therefore never touched.
#
# What it may write - and nothing else:
#   SKILL.md, skill-sync.ps1   overwritten where they differ from the anchor
#   .mailbox-root              only to adopt a pointer-less copy
# Never touched: a data root's own skills\mailbox (this one is the anchor,
# another installation's is its own business), a copy whose pointer names
# another data root, any other file. No folder is ever created.
#
# Without -Apply it only reports what it would do.
# Exit 0 = every copy is current (or the preview ran); 1 = with -Apply at least
# one copy could not be made current; 2 = data root or anchor not found.
# Console text is English on purpose, like the rest of scripts\ops.

param(
  [switch]$Apply,
  [string]$Root = '',
  [string[]]$ScanRoots = @()
)
$ErrorActionPreference = 'Stop'

if (-not $Root) {
    $d = $PSScriptRoot
    while ($d -and -not (Test-Path -LiteralPath (Join-Path $d 'registry'))) { $d = Split-Path $d -Parent }
    if (-not $d) { Write-Host 'ERROR: data root not found - pass -Root <data root>'; exit 2 }
    $Root = $d
}
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'core\common.ps1')

$script:Files = @('SKILL.md', 'skill-sync.ps1')

function Get-Norm {
    # comparable form of a path: unquoted, no trailing separator, lower case
    param([string]$p)
    return $p.Trim().Trim('"').TrimEnd('\').ToLower()
}
function Test-IsReparse {
    param([string]$p)
    try { return (([System.IO.File]::GetAttributes($p) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) } catch { return $true }
}
function Get-SubDirs {
    param([string]$p)
    try { return ,([System.IO.Directory]::GetDirectories($p)) } catch { return ,@() }
}
function Test-MailboxSkillDir {
    # All three must hold: the leaf is "mailbox" right under a "skills" folder,
    # a SKILL.md sits inside, and its front matter says "name: mailbox". A
    # SKILL.md nobody can read right now (an agent holding it) cannot be
    # verified - it still counts when its own pointer names this data root, so
    # the copy gets reported as in use instead of vanishing from the report.
    param([string]$d)
    if ((Split-Path $d -Leaf) -ne 'mailbox') { return $false }
    if ((Split-Path (Split-Path $d -Parent) -Leaf) -ne 'skills') { return $false }
    $md = Join-Path $d 'SKILL.md'
    if (-not (Test-Path -LiteralPath $md -PathType Leaf)) { return $false }
    try { return ([System.IO.File]::ReadAllText($md) -match '(?m)^name:\s*mailbox\s*$') }
    catch {
        $p = Join-Path $d '.mailbox-root'
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
        try { return ((Get-Norm ([System.IO.File]::ReadAllText($p))) -eq $script:RootN) } catch { return $false }
    }
}
function Get-SkillVersion {
    # the "<!-- version: x.y -->" line of a SKILL.md; '' when there is none
    param([string]$p)
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
    try { $t = [System.IO.File]::ReadAllText($p) } catch { return '' }
    if ($t -match '<!--\s*version:\s*([0-9A-Za-z.\-]+)\s*-->') { return $Matches[1] }
    return ''
}
function Get-Sha {
    # SHA256 of a file, '' when it is missing or cannot be read (locked)
    param([string]$p)
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
    try { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash } catch { return '' }
}

# ---- the anchor: the data root's own copy ------------------------------------
$anchorDir = Join-Path (Join-Path $Root 'skills') 'mailbox'
if (-not (Test-Path -LiteralPath (Join-Path $anchorDir 'SKILL.md') -PathType Leaf)) {
    Write-Host ('ERROR: no skills\mailbox\SKILL.md in the data root ' + $Root + ' - reinstall first')
    exit 2
}
$anchorSha = @{}
foreach ($f in $script:Files) { $anchorSha[$f] = Get-Sha (Join-Path $anchorDir $f) }
$anchorVer = Get-SkillVersion (Join-Path $anchorDir 'SKILL.md')
$rootN = Get-Norm $Root
$script:RootN = $rootN
Write-Host ('SKILL anchor: ' + $anchorDir + $(if ($anchorVer) { '  (version ' + $anchorVer + ')' } else { '' }))

# ---- discovery ----------------------------------------------------------------
if (-not $ScanRoots -or $ScanRoots.Count -eq 0) {
    $ScanRoots = @($env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
}
$scanN = @()
foreach ($sr in $ScanRoots) { if (Test-Path -LiteralPath $sr) { $scanN += (Get-Item -LiteralPath $sr).FullName.TrimEnd('\') } }
$cands = New-Object System.Collections.Generic.List[string]
foreach ($r in ($scanN | Select-Object -Unique)) {
    foreach ($l1 in (Get-SubDirs $r)) {
        if (Test-IsReparse $l1) { continue }
        $c = Join-Path $l1 'skills\mailbox'
        if (Test-MailboxSkillDir $c) { $cands.Add($c) }
        foreach ($l2 in (Get-SubDirs $l1)) {
            if (Test-IsReparse $l2) { continue }
            $c2 = Join-Path $l2 'skills\mailbox'
            if (Test-MailboxSkillDir $c2) { $cands.Add($c2) }
        }
    }
}

# ---- classify, then (with -Apply) make current --------------------------------
$nPush = 0; $nFresh = 0; $nSkip = 0; $nFail = 0
foreach ($c in @($cands | Sort-Object -Unique)) {
    $cN = Get-Norm $c
    $x = Split-Path (Split-Path $c -Parent) -Parent            # <X>\skills\mailbox -> <X>
    if (Test-Path -LiteralPath (Join-Path $x 'registry')) {
        # a data root's own copy: ours is the anchor, another installation's is its own
        $why = if ((Get-Norm $x) -eq $rootN) { 'this data root''s own copy (the anchor)' } else { 'another data root''s own copy (' + $x + ')' }
        Write-Host ('[SKIP]    ' + $c + '   ' + $why)
        $nSkip++; continue
    }
    if ($cN.StartsWith($rootN + '\')) { Write-Host ('[SKIP]    ' + $c + '   inside the data root'); $nSkip++; continue }

    $ptr = Join-Path $c '.mailbox-root'
    $ptrTxt = ''
    if (Test-Path -LiteralPath $ptr -PathType Leaf) { try { $ptrTxt = ([System.IO.File]::ReadAllText($ptr)).Trim() } catch { $ptrTxt = '' } }
    if ($ptrTxt -and (Get-Norm $ptrTxt) -ne $rootN) {
        Write-Host ('[SKIP]    ' + $c + '   belongs to another data root: ' + $ptrTxt)
        $nSkip++; continue
    }
    $adopt = (-not $ptrTxt)

    # what differs from the anchor; an unreadable file counts as locked
    $diff = @(); $missing = @(); $locked = @()
    foreach ($f in $script:Files) {
        $tp = Join-Path $c $f
        if (-not (Test-Path -LiteralPath $tp -PathType Leaf)) { $missing += $f; continue }
        $hs = ''
        try { $hs = (Get-FileHash -LiteralPath $tp -Algorithm SHA256).Hash } catch { $locked += ($f + ': ' + $_.Exception.Message); continue }
        if ($hs -ne $anchorSha[$f]) { $diff += $f }
    }
    $verOld = Get-SkillVersion (Join-Path $c 'SKILL.md')
    $verTxt = ''
    if ($diff -contains 'SKILL.md') { $verTxt = $(if ($verOld) { 'SKILL.md ' + $verOld + ' -> ' + $(if ($anchorVer) { $anchorVer } else { '(no version line)' }) } else { 'SKILL.md (no version line) -> ' + $anchorVer }) }
    $what = @($diff + $missing | Where-Object { $_ -ne 'SKILL.md' })
    $desc = (($verTxt + $(if ($verTxt -and $what.Count) { ', ' } else { '' }) + ($what -join ', ')).Trim(', '))
    if ($adopt) { $desc = $(if ($desc) { $desc + ' + pointer adopted' } else { 'pointer adopted' }) }

    if ($locked.Count) {
        Write-Host ('[FAILED]  ' + $c + '   ' + ($locked -join '; ') + ' - in use by an agent? run again later')
        $nFail++; continue
    }
    if ($diff.Count -eq 0 -and $missing.Count -eq 0 -and -not $adopt) {
        Write-Host ('[FRESH]   ' + $c + $(if ($verOld) { '   version ' + $verOld } else { '' }))
        $nFresh++; continue
    }
    if (-not $Apply) {
        Write-Host ('[WOULD PUSH] ' + $c + '   ' + $desc)
        $nPush++; continue
    }

    $done = @(); $failed = @()
    if ($adopt) {
        try { [System.IO.File]::WriteAllText($ptr, $Root); $done += '.mailbox-root' } catch { $failed += ('.mailbox-root: ' + $_.Exception.Message) }
    }
    foreach ($f in (@($diff) + @($missing))) {
        $src = Join-Path $anchorDir $f; $tp = Join-Path $c $f
        try {
            Copy-Item -LiteralPath $src -Destination $tp -Force
            if ((Get-Sha $tp) -ne $anchorSha[$f]) { throw ('verification failed (hash differs from the anchor)') }
            $done += $f
        } catch { $failed += ($f + ': ' + $_.Exception.Message) }
    }
    if ($failed.Count) {
        Write-Host ('[FAILED]  ' + $c + '   pushed: ' + $(if ($done.Count) { $done -join ', ' } else { 'nothing' }) + ' ; failed: ' + ($failed -join '; '))
        $nFail++
    } else {
        Write-Host ('[PUSHED]  ' + $c + '   ' + $desc)
        $nPush++
    }
}

$mode = if ($Apply) { 'applied' } else { 'preview' }
$counts = [string]$nPush + $(if ($Apply) { ' pushed' } else { ' to push' }) + ', ' + $nFresh + ' already current, ' + $nSkip + ' skipped, ' + $nFail + ' failed (' + $mode + ')'
Write-Host ('skill copies: ' + $counts)
try { Write-SystemLog ('skill push: ' + $counts) } catch {}
if ($Apply -and $nFail -gt 0) { exit 1 }
exit 0
