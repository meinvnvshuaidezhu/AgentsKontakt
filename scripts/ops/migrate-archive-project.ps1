param(
  [switch]$CheckOnly,
  [string]$Root = ''
)
$ErrorActionPreference = 'Stop'
if (-not $Root) {
    if ($env:MAILBOX_ROOT) { $Root = $env:MAILBOX_ROOT }
    else {
        # the script may sit in a subdir - walk up to the data root (a dir holding registry\)
        $d = $PSScriptRoot
        while ($d -and -not (Test-Path -LiteralPath (Join-Path $d 'registry'))) { $d = Split-Path $d -Parent }
        if ($d) { $Root = $d } elseif ($PSScriptRoot) { $Root = Split-Path $PSScriptRoot -Parent }
        else { $Root = (Get-Location).Path }
    }
}
. (Join-Path $PSScriptRoot '..\core\common.ps1')

# One-off migration for the PROJECT level added to the archive layout
# (2026-12-20):
#     archive\<agent>\<yyyy>\<MM>\<dd>\<topic>\           (before)
#  -> archive\<agent>\<yyyy>\<MM>\<dd>\<project>\<topic>\  (after; _none = no project)
# Topics archived before the feature had no project, so they move under _none.
# Files are only MOVED, never rewritten: the integrity ledger is content-based
# (hash membership), so every recorded hash stays valid. What does change is
# rebuilt here - the thread_ref / project of each moved topic in
# archive\index.jsonl and both markdown indexes.
# Idempotent: a topic that already sits under a project level is skipped.
# Stop watch.ps1 (and the tray app) before running without -CheckOnly.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\ops\migrate-archive-project.ps1 -CheckOnly
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\ops\migrate-archive-project.ps1
# Exit code 0 = done (or nothing to do), 1 = at least one topic could not move.

if (-not (Test-Path -LiteralPath $script:DirArchive)) { Write-Host 'no archive dir; nothing to migrate'; exit 0 }

$plan = @()      # old-layout topic dirs: topic, src, dst, project, rel
$skipped = 0     # already under a project level
foreach ($d in (Get-ChildItem -LiteralPath $script:DirArchive -Recurse -Directory -ErrorAction SilentlyContinue)) {
    $rel = $d.FullName.Substring($script:DirArchive.Length + 1)
    $parts = $rel.Split('\')
    if ($parts.Count -eq 6 -and $d.Name -like 't-*') { $skipped++; continue }
    # only archive\<agent>\<yyyy>\<MM>\<dd>\<something> is ours; anything else
    # (archive\<agent>\sys-receipts\..., legacy month dirs) is left alone
    if ($parts.Count -ne 5 -or $parts[1] -notmatch '^\d{4}$' -or $parts[2] -notmatch '^\d{2}$' -or $parts[3] -notmatch '^\d{2}$') { continue }
    # a topic dir = a folder directly under a day folder holding topic files.
    # The name is NOT used as a test: early topics predate the id convention
    # (t-20261106, t-20261105-c3-fix-verify, ...) and must move just the same.
    $hasSummary = Test-Path -LiteralPath (Join-Path $d.FullName 'summary.md')
    $hasStatus  = Test-Path -LiteralPath (Join-Path $d.FullName 'status.json')
    if (-not ($hasSummary -or $hasStatus)) { continue }
    # a project is only honoured when the topic itself recorded one; it doubles
    # as a folder name, so anything that is not a valid id counts as "none"
    $project = ''
    if ($hasStatus) {
        try { $project = ([string]([System.IO.File]::ReadAllText((Join-Path $d.FullName 'status.json')) | ConvertFrom-Json).project).Trim().ToLower() } catch {}
    }
    if (-not $project -and $hasSummary) {
        $project = ([string](Read-FrontMatter -Path (Join-Path $d.FullName 'summary.md'))['project']).Trim().ToLower()
    }
    if ($project -and -not (Test-ProjectId -Project $project)) { $project = '' }
    $dst = Join-Path (Join-Path $d.Parent.FullName (Get-ProjectDirName -Project $project)) $d.Name
    $plan += @{ topic = $d.Name; src = $d.FullName; dst = $dst; project = $project; rel = $rel }
}

Write-Host ('found {0} topic dir(s) in the old layout; {1} already under a project level' -f $plan.Count, $skipped)
foreach ($p in ($plan | Sort-Object { $_.rel })) { Write-Host ('  {0}  ->  {1}\{2}' -f $p.rel, (Get-ProjectDirName -Project $p.project), $p.topic) }
if ($CheckOnly) { Write-Host 'check only - nothing moved'; exit 0 }
if (-not $plan.Count) { exit 0 }

$lock = Get-ArchiveIndexLock
if (-not $lock) { Write-Error 'archive index lock busy - stop watch.ps1 and retry'; exit 1 }
$moved = 0; $failed = 0
try {
    $jsonlPath = Get-ArchiveJsonlPath
    $lines = @()
    if (Test-Path -LiteralPath $jsonlPath) { $lines = [System.IO.File]::ReadAllLines($jsonlPath) }
    $lineOf = @{}      # topic          -> index into $lines
    $lineByRef = @{}   # thread_ref (lower-case, backslashes) -> index into $lines
    for ($i = 0; $i -lt $lines.Length; $i++) {
        if (-not $lines[$i].Trim()) { continue }
        try {
            $o = $lines[$i] | ConvertFrom-Json
            $lineOf[[string]$o.topic] = $i
            $rk = ([string]$o.thread_ref).Replace('/', '\').Trim('\').ToLower()
            if ($rk) { $lineByRef[$rk] = $i }
        } catch {}
    }
    foreach ($p in ($plan | Sort-Object { $_.rel })) {
        $destParent = Split-Path $p.dst -Parent
        if (-not (Test-Path -LiteralPath $destParent)) { New-Item -ItemType Directory -Path $destParent -Force | Out-Null }
        if (Test-Path -LiteralPath $p.dst) { Write-Host ('  CONFLICT, left in place: ' + $p.rel + ' (destination already exists)'); $failed++; continue }
        try { [System.IO.Directory]::Move($p.src, $p.dst) }
        catch { Write-Host ('  FAILED ' + $p.rel + ' :: ' + $_.Exception.Message); $failed++; continue }
        $moved++
        Write-Host ('  MOVED ' + $p.rel + '  ->  ' + $p.dst.Substring($script:DirArchive.Length + 1))
        # the line of this topic: by the path it used to have first (early
        # topic dirs are not always named like their topic id), by topic second
        $ix = -1
        if ($lineByRef.ContainsKey($p.rel.ToLower())) { $ix = $lineByRef[$p.rel.ToLower()] }
        elseif ($lineOf.ContainsKey($p.topic)) { $ix = $lineOf[$p.topic] }
        if ($ix -ge 0) {
            try {
                $o = $lines[$ix] | ConvertFrom-Json
                $o.thread_ref = $p.dst.Substring($script:DirArchive.Length + 1).Replace('\', '/')
                if ($o.PSObject.Properties['project']) { $o.project = $p.project } else { $o | Add-Member -NotePropertyName project -NotePropertyValue $p.project }
                $lines[$ix] = ($o | ConvertTo-Json -Compress -Depth 6)
            } catch { Write-Host ('  WARN: index.jsonl line for ' + $p.topic + ' is unreadable - run backfill-archive-index.ps1') }
        }
    }
    if ($moved -gt 0 -and $lines.Length) { [System.IO.File]::WriteAllLines($jsonlPath, $lines, (New-Object System.Text.UTF8Encoding($false))) }
} finally { Release-TopicLock -Lock $lock }

if ($moved -gt 0) { Update-ArchiveIndexes; Update-Dashboard }
Write-Host ('DONE: moved {0}, failed {1}, already migrated {2}; indexes rebuilt.' -f $moved, $failed, $skipped)
if ($failed -gt 0) { exit 1 }
exit 0
