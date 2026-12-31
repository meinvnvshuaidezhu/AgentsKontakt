<#
exec-dispatch-watch.ps1 - terminal-state watcher for route.ps1's exec channel.

route.ps1 no longer spawns the wake command directly. It spawns THIS script
(detached, hidden), which owns the child process and therefore its exit code,
and records the terminal state in the message's <id>.progress sidecar exactly
as PROTOCOL.md 0.5 item 4 ("terminal last words") requires:

    STATUS ok
    STATUS failed code=<n> reason=<...>

route.ps1 polls that sidecar for a bounded grace period (route -ExecProbeMs)
right after starting this script. A non-zero STATUS inside that window means
the wake command died on launch (missing CLI, bad path, crash); the post office
then degrades to the next channel or requeues the mail instead of recording a
DISPATCH that never happened. A wake command still alive after the grace period
is left alone - this script writes its STATUS whenever the real session ends,
minutes or hours later, so route never waits for a long session.

Only route.ps1 calls this script. -Payload is a base64-encoded UTF-8 JSON blob
(cmdLine/progress/agent/messageId/root/log). Base64 survives the argv boundary
untouched, so command lines (which embed prompts with spaces and quotes) and
paths need no re-quoting.

Since 2026-12-20 it is also the post office's own memory of the session
(PROTOCOL.md 0.5, "exec wakes are watched by the post office"):
  - post\wakes\<agent>\<copy>.wake.json - written when the session starts,
    beaten every 10s while it runs, closed with the exit code. route.ps1,
    cleanup.ps1 and mail-status.ps1 read it to tell "working", "hung" and
    "gone" apart without waiting for the woken model to leave a trace.
  - a session that ends without the reply it owed (payload expectsReply)
    while the topic is still open: the claim route.ps1 made on wake is
    released (topic pending again, back on the retry path) and the sender
    gets WAKE-NOREPLY (exit 0) / WAKE-FAILED (non-zero after the grace).

Manual use: build the payload with route.ps1's helper or:
    $j = '{"cmdLine":"exit 0","progress":"C:\\tmp\\x.progress","messageId":"x","root":"C:\\tmp","log":"C:\\tmp\\d.log"}'
    $b = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($j))
    powershell -NoProfile -File scripts\exec-dispatch-watch.ps1 -Payload $b
#>
param(
    [Parameter(Mandatory = $true)][string]$Payload
)
$ErrorActionPreference = 'Continue'
$script:Utf8 = New-Object System.Text.UTF8Encoding($true)

function Write-Line {
    param([string]$Path, [string]$Text)
    if (-not $Path) { return }
    try {
        $dir = Split-Path $Path -Parent
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { return }
        [System.IO.File]::AppendAllText($Path, $Text + "`r`n", $script:Utf8)
    } catch { }
}

function Resolve-ProgressPath {
    # The sidecar normally sits next to the processing message. Once the
    # handling session replied, send.ps1 archives message+sidecar together, so
    # the terminal line travels to the archive copy instead; look there before
    # falling back to the dispatch log only.
    param([string]$Preferred, [string]$MessageId, [string]$Root)
    if ($Preferred -and (Test-Path -LiteralPath $Preferred -PathType Leaf)) { return $Preferred }
    if (-not $MessageId) { return '' }
    $name = $MessageId + '.progress'
    foreach ($base in @((Join-Path $Root 'mailboxes'), (Join-Path $Root 'archive'))) {
        if (-not (Test-Path -LiteralPath $base)) { continue }
        $hit = Get-ChildItem -LiteralPath $base -Recurse -File -Filter $name -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return ''
}

$cfg = $null
try {
    $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Payload))
    $cfg = $json | ConvertFrom-Json
} catch { }

if (-not $cfg -or [string]::IsNullOrWhiteSpace([string]$cfg.cmdLine)) {
    Write-Line -Path ([string]$cfg.log) -Text ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] watcher: unusable payload (no command line)')
    exit 0
}

$mid = [string]$cfg.messageId
$wakeFile = [string]$cfg.wakeFile        # optional (route.ps1 2026-12-20+): liveness record, see Write-WakeRecord
$wakeTopic = [string]$cfg.topic
$wakeAgent = [string]$cfg.agent
$started = Get-Date
$code = -1
$childPid = 0
$err = ''

function Write-WakeRecord {
    # The post office's own view of the session: written when the session
    # starts, beaten every 10s while it runs and closed with the exit code.
    # mail-status / cleanup / route read it to tell "alive", "hung" and "gone"
    # apart WITHOUT waiting for the woken model to leave a trace of its own -
    # it often starts reading files instead of claiming + heartbeating first.
    param([string]$State, [int]$ExitCode = -1)
    if (-not $wakeFile) { return }
    if (-not (Test-Path -LiteralPath ([string]$cfg.root))) { return $false }   # the data root itself is gone (uninstalled / test sandbox removed): nothing to record
    $now = Get-Date
    $rec = [ordered]@{
        message    = $mid; topic = $wakeTopic; agent = $wakeAgent; channel = 'exec'
        pid        = $childPid
        started_at = $started.ToString('yyyy-MM-ddTHH:mm:sszzz')
        updated_at = $now.ToString('yyyy-MM-ddTHH:mm:sszzz')
        state      = $State
        exit_code  = $ExitCode
        seconds    = [int](($now - $started).TotalSeconds)
    }
    if ($State -eq 'exited') { $rec['ended_at'] = $now.ToString('yyyy-MM-ddTHH:mm:sszzz') }
    try {
        $dir = Split-Path $wakeFile -Parent
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $tmp = $wakeFile + '.tmp'
        [System.IO.File]::WriteAllText($tmp, ($rec | ConvertTo-Json -Compress), $script:Utf8)
        if (Test-Path -LiteralPath $wakeFile) {
            # atomic replace; readers open the record delete-sharing, so a
            # reader never blocks this for more than its own few milliseconds.
            # ($null is NOT a valid backup name through PowerShell - it arrives
            # as an empty string and the call throws.)
            $bak = $wakeFile + '.bak'
            [System.IO.File]::Replace($tmp, $wakeFile, $bak)
            try { [System.IO.File]::Delete($bak) } catch { }
        } else { [System.IO.File]::Move($tmp, $wakeFile) }
        return $true
    } catch { return $false }   # a skipped beat costs nothing; the next one is 10s away
}

try {
    # Same launch shape route.ps1 used before: hidden, root as working dir, so
    # wake commands may keep using root-relative paths.
    $child = Start-Process -FilePath 'powershell' -WindowStyle Hidden -WorkingDirectory ([string]$cfg.root) -PassThru `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', [string]$cfg.cmdLine)
    if ($child) {
        $childPid = $child.Id
        $null = Write-WakeRecord -State 'running'
        $tick = 0
        while (-not $child.HasExited) {
            Start-Sleep -Seconds 1
            $tick++
            if (($tick % 10) -eq 0) { $null = Write-WakeRecord -State 'running' }   # liveness beat
        }
        $code = $child.ExitCode
    } else {
        $err = 'Start-Process returned no process handle'
    }
} catch {
    $err = $_.Exception.Message
}
$seconds = [int]((Get-Date) - $started).TotalSeconds
# the closing record is the one everybody waits for: a beat may be skipped, this may not
for ($tryW = 0; $tryW -lt 10 -and -not (Write-WakeRecord -State 'exited' -ExitCode $code); $tryW++) { Start-Sleep -Milliseconds 200 }

if ($err) {
    $status = 'STATUS failed code=-1 reason=' + ($err -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim()
} elseif ($code -eq 0) {
    $status = 'STATUS ok'
} else {
    $status = 'STATUS failed code=' + $code + ' reason=exec wake exited non-zero after ' + $seconds + 's'
}

$target = Resolve-ProgressPath -Preferred ([string]$cfg.progress) -MessageId $mid -Root ([string]$cfg.root)
if ($target) { Write-Line -Path $target -Text $status }
$cmdEcho = [string]$cfg.cmdLine
if ($cmdEcho.Length -gt 200) { $cmdEcho = $cmdEcho.Substring(0, 200) + '...' }
Write-Line -Path ([string]$cfg.log) -Text ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $mid + ' pid=' + $childPid + ' exit=' + $code + ' seconds=' + $seconds + ' cmdlen=' + ([string]$cfg.cmdLine).Length + ' cmd="' + $cmdEcho + '" | ' + $status)

# A session that ends without a reply used to be invisible: route.ps1 only
# reads STATUS inside the grace, and the line above lands in a log nobody
# watches. Tell the sender while the topic is still open - for a crash, and
# for the quieter failure of a CLI that exits cleanly without doing its turn.
# Only a session that owed a reply counts (route.ps1: expectsReply): neither
# the sender's own lingering copy nor a session started to read an answer is
# supposed to produce one.
$wakeKind = ''
if ($wakeFile -and $wakeTopic -and $childPid -gt 0 -and [bool]$cfg.expectsReply) {
    if ($code -ne 0) {
        if (($seconds * 1000) -ge [int]$cfg.graceMs) { $wakeKind = 'FAILED' }   # inside the grace route.ps1 has handled it
    } else { $wakeKind = 'NOREPLY' }
}
if ($wakeTopic -and $wakeFile) {
    try {
        # route.ps1 claims the topic the moment STATUS appears; a session that
        # exits at once would otherwise be judged a split second too early.
        if ($seconds -lt 10) { Start-Sleep -Milliseconds 1500 }
        $Root = [string]$cfg.root
        . (Join-Path $PSScriptRoot 'common.ps1')
        $st = Get-TopicStatus -Topic $wakeTopic
        $open = [bool]($st -and ([string]$st.state -in @('pending', 'processing')))
        if ($wakeKind -and $open -and [string]$st.notify_from) {
            $toWho = [string]$st.notify_from
            if ($wakeKind -eq 'FAILED') {
                $body = (Get-AkLines 'watch.wakefailed.body' 'The session the post office started for this topic ended with an error, and the topic has no reply yet.' '' 'topic: {0}' 'woken agent: {1}' 'exit code: {2} after {3}s' '' 'The next sweep wakes it again (bounded; the letter is returned once the bound is used up). To handle it yourself: check that agent (its wake command / CLI), or close the topic.' |
                    ForEach-Object { $_ -f $wakeTopic, $wakeAgent, $code, $seconds }) -join "`r`n"
            } else {
                $body = (Get-AkLines 'watch.wakenoreply.body' 'The session the post office started for this topic ended without replying.' '' 'topic: {0}' 'woken agent: {1}' 'ran for: {2}s (exit code 0)' '' 'Most likely that agent did not work on the letter (stopped at a confirmation prompt, or decided no reply was needed). The next sweep wakes it again (bounded; the letter is returned once the bound is used up).' |
                    ForEach-Object { $_ -f $wakeTopic, $wakeAgent, $seconds }) -join "`r`n"
            }
            $null = Write-SystemMail -To $toWho -Topic $wakeTopic -Subject ('WAKE-' + $wakeKind + ' ' + $wakeTopic) -Body $body
            Write-Journal -Agent 'postmaster' -Action 'WARN' -Detail ($wakeTopic + ' | wake of ' + $wakeAgent + ' ended ' + $wakeKind + ' (exit code=' + $code + ' after ' + $seconds + 's), topic not answered - sender notified')
            Write-SystemLog ('exec-dispatch-watch: wake of ' + $wakeAgent + ' for ' + $wakeTopic + ' ended ' + $wakeKind + ' (exit code=' + $code + ' after ' + $seconds + 's) - WAKE-' + $wakeKind + ' sent to ' + $toWho)
        }
        if ($open -and ([string]$st.state -eq 'processing') -and ([string]$st.state_updated_by -eq 'postoffice-wake')) {
            # Release the post office's own claim: the session that held it is
            # gone and no reply came, so nobody is working on the topic. Left
            # as "processing" it would sit out of the retry path for the whole
            # stale-processing window; pending again, the next sweep handles it
            # like any other unanswered letter (retry up to the dispatch bound,
            # then RETURNED).
            $stampR = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
            $null = Set-TopicStatus -Topic $wakeTopic -Fields @{
                state = 'pending'; state_updated_by = 'postoffice-watch'; state_updated_at = $stampR
                wake_exit = ('exit code ' + $code + ' after ' + $seconds + 's at ' + $stampR)
            }
            Write-Journal -Agent $wakeAgent -Action 'WARN' -Detail ($mid + ' | session ended without a reply (exit code ' + $code + ' after ' + $seconds + 's) - claim released, topic pending again')
        }
    } catch { }
}
exit 0
