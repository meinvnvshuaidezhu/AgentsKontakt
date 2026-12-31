param(
  [string]$Id = '',
  [string]$Topic = '',
  [string]$Agent = '',
  [int]$StuckMinutes = 0,    # 0 = config stuck_after_minutes (default 15)
  [int]$SettleSeconds = -1,  # -1 = config status_settle_seconds (default 3); 0 = never hold a young turn back
  [string]$Root = ''
)
$ErrorActionPreference = 'Stop'
if (-not $Root) {
    if ($env:MAILBOX_ROOT) { $Root = $env:MAILBOX_ROOT }
    elseif ($PSScriptRoot) { $Root = Split-Path $PSScriptRoot -Parent }
    else { $Root = (Get-Location).Path }
}
. (Join-Path $PSScriptRoot 'core\common.ps1')

# Stage of a message or topic, for honest progress reporting. Everything is
# read live on every run - nothing is cached - so the first call after a
# change already shows the new state. Two sources, in this order of authority:
#   status.json (v3 topics)  the topic state machine (pending / processing /
#                            answered / archived) and how the CURRENT turn was
#                            handed over: notify (method the sender asked for),
#                            notify_used (channel that really carried it) and
#                            notify_result - delivering / dispatched / pull /
#                            picked-up / queued-busy / retry-queued / returned.
#                            send.ps1 writes 'delivering' when it takes the
#                            letter and route.ps1 replaces it with the outcome;
#                            claim.ps1 writes 'picked-up' when no doorbell
#                            carried the turn and the recipient fetched it.
#                            handover_deadline_at is the certified limit: while
#                            the result is still delivering / retry-queued, the
#                            LIMIT line says when the definite answer comes.
#   the directory            where a copy sits: outbox = not taken yet,
#                            inbox = waiting for pickup, processing = claimed,
#                            sent = master (its .status sidecar), archive = closed.
# A chain copy stays in the inbox through most of the delivery stages, so for
# a v3 topic the record decides the label - the directory alone says "pending"
# whether the post office is still ringing, has rung, queued or returned.
#
# Settle window: the FIRST reading of a turn is held back until the turn is
# status_settle_seconds old (default 3; config\system.json, -SettleSeconds or
# AK_STATUS_SETTLE_SECONDS override it). send.ps1 returns only after route.ps1
# has rung and recorded the outcome, so a query made right after it is
# normally past the mark already; the window only catches a query that raced
# the record. Usage: mail-status -Id <msg-id> | -Topic <t-...> | -Agent <name>

if (-not ($Id -or $Topic -or $Agent)) { Write-Error (Get-AkText 'mailstatus.usage' 'usage: mail-status -Id <msg-id> | -Topic <t-...> | -Agent <name>'); exit 1 }

function Get-AgeText {
    # '<n>s ago' / '<n>min ago' / '<n>h ago' for a status.json timestamp; ''
    # when absent or unparsable. Future stamps (clock skew) read as 0.
    param([string]$Stamp)
    if (-not $Stamp) { return '' }
    $dt = [datetime]::MinValue
    foreach ($fmt in @('yyyy-MM-ddTHH:mm:ss.fffzzz', 'yyyy-MM-ddTHH:mm:sszzz')) {
        $t = [datetime]::MinValue
        if ([datetime]::TryParseExact($Stamp, $fmt, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$t)) { $dt = $t; break }
    }
    if ($dt -eq [datetime]::MinValue) { return '' }
    $span = (Get-Date) - $dt
    if ($span.TotalSeconds -lt 0) { $span = [timespan]::Zero }
    if ($span.TotalMinutes -lt 1) { return (Get-AkText 'mailstatus.age.sec' '{0}s ago' ([int]$span.TotalSeconds)) }
    if ($span.TotalHours -lt 1)   { return (Get-AkText 'mailstatus.age.min' '{0}min ago' ([int]$span.TotalMinutes)) }
    return (Get-AkText 'mailstatus.age.hour' '{0}h ago' ([Math]::Round($span.TotalHours, 1)))
}

function ConvertTo-Stamp {
    # status.json / wake-record timestamp -> datetime; [datetime]::MinValue when absent or unparsable.
    # Local name kept; the parsing itself is common.ps1's ConvertFrom-AkStamp.
    param([string]$Stamp)
    return (ConvertFrom-AkStamp $Stamp)
}

function Get-HandoverLimitLine {
    # The certified hand-over limit of the current turn, for as long as its
    # hand-over is still undecided: when the definite answer comes at the
    # latest. Overdue = the sweep has not passed its verdict yet; a stale
    # daemon heartbeat means the limit cannot be kept right now.
    param($St, [string]$TurnTo)
    $res = ([string]$St.notify_result).Trim().ToLower()
    if ($res -notin $script:HandoverIndefinite) { return '' }
    $at = ConvertFrom-AkStamp ([string]$St.handover_deadline_at)
    if ($at -eq [datetime]::MinValue) { return '' }
    $left = $at - (Get-Date)
    if ($left.TotalSeconds -gt 0) {
        return (Get-AkText 'mailstatus.limit.pending' 'LIMIT definite answer by {0} at the latest ({1} left): {2} has taken it over (session started, or fetched itself [PICKED-UP]), is busy (queued [QUEUED-BUSY]), or it is back with you [RETURNED]' $at.ToString('HH:mm:ss') (Get-DurText $left) $TurnTo)
    }
    $beat = Join-Path $script:DirLogs 'watch.heartbeat'
    if (-not (Test-Path -LiteralPath $beat -PathType Leaf)) {
        return (Get-AkText 'mailstatus.limit.overdue-none' 'LIMIT overdue by {0}: no post office sweep has ever run on this data root, so the limit cannot be kept here' (Get-DurText $left))
    }
    $beatAge = [int]((Get-Date) - (Get-Item -LiteralPath $beat).LastWriteTime).TotalSeconds
    if ($beatAge -ge 60) {
        return (Get-AkText 'mailstatus.limit.overdue-offline' 'LIMIT overdue by {0}: the post office sweep has not run for {1}s (daemon stopped?), so the limit cannot be kept - query again once it runs' (Get-DurText $left) $beatAge)
    }
    return (Get-AkText 'mailstatus.limit.overdue' 'LIMIT overdue by {0}: the next sweep passes the verdict within seconds' (Get-DurText $left))
}

function Get-DurText {
    # a time span as '<n>s' / '<n>min' / '<n>h'
    param([timespan]$Span)
    if ($Span.TotalSeconds -lt 0) { $Span = [timespan]::Zero }
    if ($Span.TotalMinutes -lt 1) { return (Get-AkText 'mailstatus.dur.sec' '{0}s' ([int]$Span.TotalSeconds)) }
    if ($Span.TotalHours -lt 1)   { return (Get-AkText 'mailstatus.dur.min' '{0}min' ([int]$Span.TotalMinutes)) }
    return (Get-AkText 'mailstatus.dur.hour' '{0}h' ([Math]::Round($Span.TotalHours, 1)))
}

function Get-LastLifeStamp {
    # Newest sign of life from an agent: the topic heartbeat, notes\ writes, or
    # the live transcript mirror logs\<agent>\stream-*.jsonl - the same three
    # tracks cleanup.ps1 judges by.
    param([string]$AgentName, [string]$Heartbeat)
    $best = ConvertTo-Stamp $Heartbeat
    if (-not $AgentName) { return $best }
    $notesDir = Join-Path (Join-Path $script:DirMailboxes $AgentName) 'notes'
    $logDir = Join-Path $script:DirLogs $AgentName
    foreach ($pair in @(@($notesDir, '*'), @($logDir, 'stream-*.jsonl'))) {
        if (-not (Test-Path -LiteralPath $pair[0] -PathType Container)) { continue }
        try {
            foreach ($p in [System.IO.Directory]::GetFiles($pair[0], $pair[1])) {
                $fi = New-Object System.IO.FileInfo($p)
                if ($fi.Exists -and $fi.LastWriteTime -gt $best) { $best = $fi.LastWriteTime }
            }
        } catch { }
    }
    return $best
}

function Get-WakeText {
    # What the exec watcher last saw of the session it started for this copy.
    param($Wk)
    $dur = Get-DurText ((Get-Date) - (ConvertTo-Stamp ([string]$Wk.started_at)))
    if (([string]$Wk.state).Trim().ToLower() -eq 'running') {
        return (Get-AkText 'mailstatus.wake.running' 'WAKE {0} pid {1} running for {2}' ([string]$Wk.channel) ([string]$Wk.pid) $dur)
    }
    return (Get-AkText 'mailstatus.wake.exited' 'WAKE {0} pid {1} ended (exit code {2}) after {3}, at {4}' ([string]$Wk.channel) ([string]$Wk.pid) ([string]$Wk.exit_code) (Get-DurText ([timespan]::FromSeconds([double]$Wk.seconds))) ([string]$Wk.ended_at))
}

function Get-ProgressVerdict {
    # One line: is the recipient's session working, hung, or gone? Read from
    # the wake record (post office's own view) plus the agent's signs of life;
    # '' when there is nothing to call.
    param($St, $Wk, [string]$AgentName, [datetime]$LastLife, [datetime]$Since, [int]$StuckMin)
    $state = [string]$St.state
    if ($state -in @('answered', 'archived')) { return '' }
    $ref = $LastLife
    if ($ref -eq [datetime]::MinValue) { $ref = $Since }
    if ($ref -eq [datetime]::MinValue) { $ref = (Get-Date) }
    $quiet = (Get-Date) - $ref
    if ($quiet.TotalSeconds -lt 0) { $quiet = [timespan]::Zero }
    $ws = ''
    if ($Wk) { $ws = ([string]$Wk.state).Trim().ToLower() }
    if ($ws -eq 'running') {
        $durW = Get-DurText ((Get-Date) - (ConvertTo-Stamp ([string]$Wk.started_at)))
        if ($quiet.TotalMinutes -ge $StuckMin) {
            $what = if ($state -eq 'pending') { Get-AkText 'mailstatus.quiet.unclaimed' 'the process is running but {0} has not claimed the topic' $AgentName }
                    else { Get-AkText 'mailstatus.quiet.processing' 'the process is still running' }
            return (Get-AkText 'mailstatus.verdict.stuck' 'VERDICT suspected stuck [STUCK]: {0}, yet nothing has moved for {1} min (no heartbeat / notes / output; limit {2} min)' $what ([int]$quiet.TotalMinutes) $StuckMin)
        }
        if ($state -eq 'pending') {
            return (Get-AkText 'mailstatus.verdict.woken' 'VERDICT woken [WOKEN]: {0} has not claimed it yet (process running for {1})' $AgentName $durW)
        }
        return (Get-AkText 'mailstatus.verdict.working' 'VERDICT working [WORKING]: process running, last sign of life {0}' (Get-AgeText ($ref.ToString('yyyy-MM-ddTHH:mm:sszzz'))))
    }
    if ($ws -eq 'exited') {
        $ran = Get-DurText ([timespan]::FromSeconds([double]$Wk.seconds))
        if ([int]$Wk.exit_code -ne 0) {
            return (Get-AkText 'mailstatus.verdict.exited-bad' 'VERDICT abnormal [ABNORMAL]: the wake process exited with code {0} after {1} and the topic has no reply' ([string]$Wk.exit_code) $ran)
        }
        return (Get-AkText 'mailstatus.verdict.exited' 'VERDICT abnormal [ABNORMAL]: the wake process ended (exit code 0) after {0} but the topic has no reply - the session most likely dropped it' $ran)
    }
    if ($state -ne 'processing') { return '' }
    $ago = Get-AgeText ($ref.ToString('yyyy-MM-ddTHH:mm:sszzz'))
    if ($quiet.TotalMinutes -ge $StuckMin) {
        return (Get-AkText 'mailstatus.verdict.stuck-nowake' 'VERDICT suspected stuck [STUCK]: claimed, yet nothing has moved for {0} min (no heartbeat / notes / output; limit {1} min)' ([int]$quiet.TotalMinutes) $StuckMin)
    }
    return (Get-AkText 'mailstatus.verdict.working-nowake' 'VERDICT working [WORKING]: last sign of life {0}' $ago)
}

function Get-TurnModeText {
    # 'auto' or '<method> (specified)' - the method the sender asked for.
    param($St)
    $mode = ([string]$St.notify).Trim().ToLower()
    if ($mode -and $mode -ne 'auto') { return (Get-AkText 'mailstatus.mode.specified' '{0} (specified)' $mode) }
    return (Get-AkText 'mailstatus.mode.auto' 'auto')
}

function Get-DeliveryText {
    # One line: how the current turn was handed over. Read verbatim from the
    # topic's status.json (send.ps1 / route.ps1 keep it current).
    param($St)
    $modeTxt = Get-TurnModeText $St
    $res = ([string]$St.notify_result).Trim().ToLower()
    $reason = [string]$St.notify_reason
    switch ($res) {
        'delivering'   { return (Get-AkText 'mailstatus.dlv.delivering' 'DELIVERY delivering [DELIVERING] | method {0} | since {1} ({2}) - the post office is ringing the doorbell' $modeTxt ([string]$St.delivered_at) (Get-AgeText ([string]$St.delivered_at))) }
        'dispatched'   { return (Get-AkText 'mailstatus.dlv.dispatched' 'DELIVERY dispatched [DISPATCHED] | method {0}, channel {1} | {2} ({3})' $modeTxt ([string]$St.notify_used) ([string]$St.dispatched_at) (Get-AgeText ([string]$St.dispatched_at))) }
        'pull'         { return (Get-AkText 'mailstatus.dlv.pull' 'DELIVERY waiting for pickup [PULL] | method {0} | copy is in the inbox, nobody is rung' $modeTxt) }
        'picked-up'    { return (Get-AkText 'mailstatus.dlv.picked-up' 'DELIVERY fetched by the recipient itself [PICKED-UP] | method {0} | no doorbell carried this turn: the recipient took the copy itself at {1} ({2})' $modeTxt ([string]$St.picked_at) (Get-AgeText ([string]$St.picked_at))) }
        'queued-busy'  { return (Get-AkText 'mailstatus.dlv.queued-busy' 'DELIVERY queued, recipient busy [QUEUED-BUSY] | method {0} | rung again once its session goes quiet' $modeTxt) }
        'retry-queued' { return (Get-AkText 'mailstatus.dlv.retry-queued' 'DELIVERY failed, retry queued [RETRY-QUEUED] | method {0} | reason: {1}' $modeTxt $reason) }
        'returned'     { return (Get-AkText 'mailstatus.dlv.returned' 'DELIVERY returned to sender [RETURNED] | method {0} | reason: {1}' $modeTxt $reason) }
        default        { return (Get-AkText 'mailstatus.dlv.none' 'DELIVERY no record (topic predates delivery records)') }
    }
}

function Get-ProgressNote {
    # 'heartbeat ...' note from a .progress sidecar. The sidecar of a chain
    # copy (and of any dispatched letter) holds the post office's own
    # DISPATCHED / STATUS marker lines - those say how delivery went, not
    # that somebody is working, so they are not reported as a heartbeat.
    param([string]$Path)
    $side = [System.IO.Path]::ChangeExtension($Path, '.progress')
    if (-not (Test-Path -LiteralPath $side)) { return '' }
    $last = Get-Content -LiteralPath $side -Tail 1 -Encoding UTF8 -ErrorAction SilentlyContinue
    if (-not $last) { return '' }
    if (($last -match '^\[[^\]]*\]\s+DISPATCHED\b') -or ($last -match '^STATUS\b')) { return '' }   # post office marker lines
    $age = [int]((New-TimeSpan (Get-Item -LiteralPath $side).LastWriteTime (Get-Date)).TotalMinutes)
    return (Get-AkText 'mailstatus.heartbeat' ' | heartbeat({0}min ago): {1}' $age $last)
}

function Get-InboxCopyStage {
    # Label for a copy of a v3 topic found in an inbox. Who owns the inbox
    # decides the wording: the sender's own lingering copy is not work, the
    # current recipient's copy is described by state + delivery record + what
    # the post office knows about the session it started (-Wk, wake record).
    param($St, [string]$Owner, $Wk)
    $turnFrom = [string]$St.notify_from
    if ($turnFrom -and $Owner -and ($Owner -eq $turnFrom)) {
        return (Get-AkText 'mailstatus.stage.self' 'OWN VIEW [SELF] (sender''s own copy of the topic - nothing to do)')
    }
    $state = [string]$St.state
    if ($state -eq 'archived')  { return (Get-AkText 'mailstatus.stage.archived' 'ARCHIVED(replied/closed)') }
    if ($state -eq 'processing') { return (Get-AkText 'mailstatus.stage.working' 'WORKING(processing)') }
    if ($state -eq 'answered')  { return (Get-AkText 'mailstatus.stage.answered' 'ANSWERED(replied; copy waits to be read)') }
    if ($state -eq 'pending' -and $Wk) {
        # a session was started for this turn and the topic is still pending:
        # either it is running and has not got to the letter yet, or it ended
        # without a reply (the post office released its claim) - not "rung"
        if (([string]$Wk.state).Trim().ToLower() -eq 'exited') {
            return (Get-AkText 'mailstatus.stage.dropped' 'ENDED-WITHOUT-REPLY(session started, ended without replying; the next sweep retries)')
        }
        return (Get-AkText 'mailstatus.stage.woken' 'WOKEN(session running, not claimed yet)')
    }
    switch (([string]$St.notify_result).Trim().ToLower()) {
        'returned'     { return (Get-AkText 'mailstatus.stage.returned' 'RETURNED(returned to sender)') }
        'delivering'   { return (Get-AkText 'mailstatus.stage.dispatching' 'DELIVERING(post office ringing now)') }
        'dispatched'   { return (Get-AkText 'mailstatus.stage.dispatched' 'DISPATCHED(doorbell rung, not claimed yet)') }
        'pull'         { return (Get-AkText 'mailstatus.stage.pull' 'WAITING FOR PICKUP [PULL](recipient fetches it itself)') }
        'queued-busy'  { return (Get-AkText 'mailstatus.stage.queued-busy' 'QUEUED-BUSY(recipient busy; rung again when quiet)') }
        'retry-queued' { return (Get-AkText 'mailstatus.stage.retry-queued' 'RETRY-QUEUED(all channels failed; next sweep retries)') }
        default        { return (Get-AkText 'mailstatus.stage.pending' 'PENDING(inbox, not picked up)') }
    }
}

function Get-TurnParties {
    # The current turn of a v3 topic: sender notify_from (turn 1's from before
    # the first tracked turn), recipient = the other party.
    param($St)
    $tFrom = [string]$St.notify_from
    if (-not $tFrom) { $tFrom = [string]$St.from }
    $tTo = if ($tFrom -eq [string]$St.from) { [string]$St.to } else { [string]$St.from }
    return @{ From = $tFrom; To = $tTo }
}

function Get-TurnWake {
    # The wake record of the CURRENT turn's session, or $null. A record left
    # by an earlier turn of the same topic must not be read as this turn's.
    param($St, [string]$TurnTo, [string]$Tp)
    if (-not $St -or -not $TurnTo -or -not $Tp) { return $null }
    $wk = Get-WakeRecord -Agent $TurnTo -FileBase ($Tp + '.chain')
    if (-not $wk) { return $null }
    $wkStart = ConvertTo-Stamp ([string]$wk.started_at)
    $deliveredAt = ConvertTo-Stamp ([string]$St.delivered_at)
    if ($wkStart -eq [datetime]::MinValue -or $wkStart -lt $deliveredAt.AddSeconds(-5)) { return $null }
    return $wk
}

$script:TopicCache = @{}
function Get-TopicCached {
    param([string]$Tp)
    if (-not $Tp) { return $null }
    if ($script:TopicCache.ContainsKey($Tp)) { return $script:TopicCache[$Tp] }
    $s = $null
    try { $s = Get-TopicStatus -Topic $Tp } catch { $s = $null }
    $script:TopicCache[$Tp] = $s
    return $s
}

# ---- settle window ----------------------------------------------------------
# A reading taken in the very first seconds of a turn can catch the post office
# mid-write: the doorbell is being rung, the dispatch result is not on record
# yet. Agents query the moment send.ps1 returns and report what they see, so the
# command itself holds the FIRST reading of a turn back until the turn is
# status_settle_seconds old. Every later reading is immediate. send.ps1 itself
# waits for the doorbell (3s launch grace) before it returns, so a query made
# right after it is normally past the mark and costs no extra wait; the window
# only bites when the letter was handed over quickly (pull, queued-busy, a
# session that exited at once).
# Precedence: -SettleSeconds (0 or more) > AK_STATUS_SETTLE_SECONDS (tests,
# sandboxes without a config) > config\system.json > default.
if ($SettleSeconds -lt 0) {
    if ($env:AK_STATUS_SETTLE_SECONDS -match '^\d+$') { $SettleSeconds = [int]$env:AK_STATUS_SETTLE_SECONDS }
    else { try { $SettleSeconds = [int](Get-SystemConfig)['status_settle_seconds'] } catch { $SettleSeconds = 0 } }
}

function Get-SettleWait {
    # Seconds to hold this reading back: until the newest turn on display is
    # -Seconds old. 0 when the window is off, when nothing on display is that
    # young, or for turns that are already settled (answered, archived,
    # returned) - those cannot move any more.
    param([int]$Seconds)
    if ($Seconds -le 0) { return 0 }
    $topics = @()
    if ($Topic) { $topics += $Topic }
    foreach ($f in $found) {
        $fmS = Read-FrontMatter -Path $f.FullName
        $tq = [string]$fmS['topic']
        if ($tq -and ($topics -notcontains $tq)) { $topics += $tq }
    }
    $newest = [datetime]::MinValue
    foreach ($tq in $topics) {
        $sq = Get-TopicCached $tq
        if (-not $sq) { continue }
        if ([string]$sq.state -in @('answered', 'archived')) { continue }
        if (([string]$sq.notify_result).Trim().ToLower() -eq 'returned') { continue }
        $dq = ConvertTo-Stamp ([string]$sq.delivered_at)
        if ($dq -gt $newest) { $newest = $dq }
    }
    if ($newest -eq [datetime]::MinValue) { return 0 }
    $left = ($newest.AddSeconds($Seconds) - (Get-Date)).TotalSeconds
    if ($left -le 0) { return 0 }
    if ($left -gt $Seconds) { $left = $Seconds }   # a stamp in the future (clock skew) never waits longer than the window
    return [int][Math]::Ceiling($left)
}

$roots = @($script:DirMailboxes, $script:DirArchive)
$found = @()
foreach ($r in $roots) {
    if (-not (Test-Path -LiteralPath $r)) { continue }
    $files = Get-ChildItem -LiteralPath $r -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue
    foreach ($f in $files) {
        if ($Agent -and ($f.FullName -notmatch ('\\' + [regex]::Escape($Agent) + '\\'))) { continue }
        if ($Id -and ($f.BaseName -ne $Id)) { continue }
        if ($Topic) {
            $fmq = Read-FrontMatter -Path $f.FullName
            if ([string]$fmq['topic'] -ne $Topic) { continue }
        }
        $found += $f
    }
}

# the first reading of a young turn waits for the settle mark; whatever was
# read before the wait is stale by definition, so the cache starts over
$settleNote = ''
$settleWait = Get-SettleWait -Seconds $SettleSeconds
if ($settleWait -gt 0) {
    Start-Sleep -Seconds $settleWait
    $script:TopicCache = @{}
    $settleNote = Get-AkText 'mailstatus.settled' '(delivered less than {0}s ago: this reading was held back to the {0}s mark, so it shows the settled state)' $SettleSeconds
}

# ---- v3 topic view: status.json is authoritative over file positions.
# The first line is the stable machine line; the lines after it say the same
# thing for a human: who owes the next move, and how the letter was delivered.
if ($Topic) {
    $stV3 = Get-TopicStatus -Topic $Topic
    if (-not $stV3) {
        # archived: status.json moved into the archive beside summary.md
        foreach ($fa in $found) {
            if ($fa.FullName -match '\\archive\\' -and ($fa.Directory.Name -eq $Topic)) {
                $sp = Join-Path $fa.DirectoryName 'status.json'
                if (Test-Path -LiteralPath $sp) { try { $stV3 = [System.IO.File]::ReadAllText($sp) | ConvertFrom-Json } catch { $stV3 = $null } }
                if ($stV3) { break }
            }
        }
    }
    if ($stV3) {
        $chainList = (@($stV3.chain) -join ', ')
        $copiesTxt = ''
        if ($stV3.copies) {
            foreach ($p in ($stV3.copies.PSObject.Properties)) {
                $e = $p.Value
                $copiesTxt += (' {0}[delivered={1} cleared={2}]' -f $p.Name, [string]$e.delivered_at, [string]$e.cleared_at)
            }
        }
        $limTxt = ''
        $limV3 = Get-HandoverLimitInfo -St $stV3
        if ($limV3.Has -and $limV3.Indefinite) { $limTxt = ' | limit=' + [string]$stV3.handover_deadline_at }
        Write-Host ("STATE {0} | {1} | {2}->{3} | heartbeat={4} | chain=[{5}] ({6} bytes){7}{8}" -f `
            $Topic, [string]$stV3.state, [string]$stV3.from, [string]$stV3.to, `
            [string]$stV3.last_heartbeat, $chainList, [string]$stV3.chain_bytes, $copiesTxt, $limTxt)
        if ($settleNote) { Write-Host $settleNote }

        # the current turn: sender notify_from (turn 1's from before the first
        # tracked turn), recipient = the other party. $actor owes the next move.
        $turnFrom = [string]$stV3.notify_from
        if (-not $turnFrom) { $turnFrom = [string]$stV3.from }
        $turnTo = if ($turnFrom -eq [string]$stV3.from) { [string]$stV3.to } else { [string]$stV3.from }
        $actor = if ([string]$stV3.notify_msg) { $turnTo } elseif ([string]$stV3.state -eq 'answered') { [string]$stV3.from } else { [string]$stV3.to }
        Write-Host (Get-AkText 'mailstatus.topic' 'TOPIC {0} "{1}"' $Topic ([string]$stV3.subject))
        $pj = ([string]$stV3.project).Trim().ToLower()
        if ($pj) { Write-Host (Get-AkText 'mailstatus.project' 'PROJECT {0}' $pj) }
        else     { Write-Host (Get-AkText 'mailstatus.project.none' 'PROJECT (none)') }
        if ([string]$stV3.notify_msg) { Write-Host (Get-AkText 'mailstatus.turn' 'TURN {0} -> {1} | mail {2}' $turnFrom $turnTo ([string]$stV3.notify_msg)) }
        if (([string]$stV3.notify_result).Trim().ToLower() -eq 'returned' -and [string]$stV3.state -notin @('answered', 'archived')) {
            # the state machine still says pending, but there is nothing in the
            # peer's inbox to claim: this turn came straight back
            $stateLine = Get-AkText 'mailstatus.state.returned' 'STATE returned [RETURNED] (this turn is back with the sender - nothing waits in {0}''s inbox any more; see the delivery reason and resend under a new message id if needed)' $turnTo
        }
        else { $stateLine = switch ([string]$stV3.state) {
            'pending'    { Get-AkText 'mailstatus.state.pending'    'STATE pending [PENDING] (in {0}''s inbox, {0} has not claimed it yet)' $actor }
            'processing' { Get-AkText 'mailstatus.state.processing' 'STATE processing [PROCESSING] ({0} is working on it)' $actor }
            'answered'   { Get-AkText 'mailstatus.state.answered'   'STATE answered [ANSWERED] (ball with {0})' $actor }
            'archived'   { Get-AkText 'mailstatus.state.archived'   'STATE archived [ARCHIVED]' }
            default      { 'STATE ' + [string]$stV3.state }
        } }
        # last_heartbeat is a work signal only while somebody holds the topic;
        # for pending / answered it merely repeats the delivery time above
        if (([string]$stV3.state -eq 'processing') -and [string]$stV3.last_heartbeat) {
            $stateLine += ' | ' + (Get-AkText 'mailstatus.heartbeat-age' 'last heartbeat {0} ({1})' ([string]$stV3.last_heartbeat) (Get-AgeText ([string]$stV3.last_heartbeat)))
        }
        if (([string]$stV3.state -eq 'processing') -and ([string]$stV3.state_updated_by -eq 'postoffice-wake')) {
            # claimed by the post office when it started the session; the hint
            # goes away as soon as the woken agent claims in its own name
            $stateLine += (Get-AkText 'mailstatus.state.claimed-by-wake' ' - claimed by the post office when it started the session')
        }
        Write-Host $stateLine
        Write-Host (Get-DeliveryText $stV3)
        $limLine = Get-HandoverLimitLine -St $stV3 -TurnTo $turnTo
        if ($limLine) { Write-Host $limLine }

        # the session the post office started for this turn, and what to make of it
        $deliveredAt = ConvertTo-Stamp ([string]$stV3.delivered_at)
        $wk = Get-TurnWake -St $stV3 -TurnTo $turnTo -Tp $Topic
        if ($wk) { Write-Host (Get-WakeText -Wk $wk) }
        if ($StuckMinutes -gt 0) { $stuckMin = $StuckMinutes } else { $stuckMin = [int](Get-SystemConfig)['stuck_after_minutes'] }
        $verdict = Get-ProgressVerdict -St $stV3 -Wk $wk -AgentName $turnTo -Since $deliveredAt -StuckMin $stuckMin `
            -LastLife (Get-LastLifeStamp -AgentName $turnTo -Heartbeat ([string]$stV3.last_heartbeat))
        if ($verdict) { Write-Host $verdict }
    }
}

if (-not $found.Count) {
    if (-not ($Topic -and $stV3)) { Write-Host (Get-AkText 'mailstatus.no-match' 'no matching message') }
    exit 0
}

if ($settleNote -and -not ($Topic -and $stV3)) { Write-Host $settleNote }
foreach ($f in ($found | Sort-Object FullName)) {
    $fm = Read-FrontMatter -Path $f.FullName
    $st = Get-TopicCached ([string]$fm['topic'])
    $dlvNote = ''
    $stage = Get-AkText 'mailstatus.stage.archived' 'ARCHIVED(replied/closed)'
    if ($f.FullName -match '\\outbox\\') {
        $stage = Get-AkText 'mailstatus.stage.outbox' 'NOT SENT YET [OUTBOX] (outbox, the post office has not taken it)'
    }
    elseif ($f.FullName -match '\\inbox\\') {
        if ($f.Name -like 'sys-*') { $stage = Get-AkText 'mailstatus.stage.sys' 'SERVICE MAIL [SYS] (post office notice, read-only)' }
        elseif ($st) {
            $ownerN = [string](Get-AgentFromPath -FilePath $f.FullName)
            $wkC = $null
            if ((Get-TurnParties -St $st).To -eq $ownerN) { $wkC = Get-TurnWake -St $st -TurnTo $ownerN -Tp ([string]$fm['topic']) }
            $stage = Get-InboxCopyStage -St $st -Owner $ownerN -Wk $wkC
        }
        else { $stage = Get-AkText 'mailstatus.stage.pending' 'PENDING(inbox, not picked up)' }
    }
    elseif ($f.FullName -match '\\processing\\') { $stage = Get-AkText 'mailstatus.stage.working' 'WORKING(processing)' }
    elseif ($f.FullName -match '\\sent\\') {
        $mst = Get-MailStatus -MessagePath $f.FullName
        $code = [string]$mst['status']
        if ($code -eq 'DISPATCHING') { $stage = Get-AkText 'mailstatus.stage.dispatching' 'DELIVERING(the post office is handing it over)' }
        elseif ($code) { $stage = Get-AkStatusName $code }
        else { $stage = Get-AkText 'mailstatus.stage.inflight' 'IN-FLIGHT(sent, master)' }
    }
    $note = ''
    if ($f.FullName -match '\\sent\\') {
        $mst = Get-MailStatus -MessagePath $f.FullName
    }
    $note = Get-ProgressNote -Path $f.FullName
    if ($f.FullName -match '\\sent\\') {
        if ($mst.Count) {
            $reason = [string]$mst['reason']
            $note = ' | status=' + (Get-AkStatusName $code) + $(if ($reason) { ' reason=' + $reason }) + ' updated=' + [string]$mst['updated'] + $note
        }
        # the master of the CURRENT turn carries how that turn was delivered,
        # and - while its hand-over is still undecided - when the answer comes
        if ($st -and ([string]$st.notify_msg -eq $f.BaseName)) {
            $dlvNote = ' | ' + (Get-AkText 'mailstatus.dlv.note' 'delivery: {0}' (Get-DeliveryText $st))
            $limN = Get-HandoverLimitLine -St $st -TurnTo ((Get-TurnParties -St $st).To)
            if ($limN) { $dlvNote += ' | ' + $limN }
        }
    }
    Write-Host ("{0} | {1} | topic={2} | {3}->{4} | type={5}{6}{7}" -f $stage, $f.BaseName, $fm['topic'], $fm['from'], $fm['to'], $fm['type'], $note, $dlvNote)
}
