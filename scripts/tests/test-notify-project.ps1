# test-notify-project.ps1 - sandbox acceptance for envelope `notify` and `project`.
#
# Throws away data root, REAL scripts, no daemon. Covers:
#   notify  - default auto is unchanged; invalid / unavailable methods are
#             returned at hand-in; pull leaves the copy in the inbox with no
#             wake; a specified channel rings that one only; a failing channel
#             or a busy recipient returns the letter straight to the sender
#             (master RETURNED, bounce, copy quarantined, no DELIVERED receipt);
#             service mail and the sender's own lingering chain copy never
#             count as the turn's hand-over
#   project - fixed when the topic is opened, validated, archived under
#             archive\<initiator>\<y>\<M>\<d>\<project>\<topic> (_none without),
#             carried by status.json / summary / both md indexes / index.jsonl
#             and queryable with archive-query -Project
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tests\test-notify-project.ps1
#   ... -KeepSandbox          # keep the sandbox root for post-mortem
# Exit code 0 = all green, 1 = at least one assertion failed.

param(
  [string]$Sandbox = '',
  [switch]$KeepSandbox
)
$ErrorActionPreference = 'Stop'

$ScriptsDir = Split-Path $PSScriptRoot -Parent
$RepoRoot   = Split-Path $ScriptsDir -Parent

if (-not $Sandbox) { $Sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ('ak-notify-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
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
function Invoke-Post {
    param([string]$Script, [string[]]$PostArgs = @())
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $Script @PostArgs -Root $Sandbox 2>&1 | Out-String
    return @{ out = $out; code = $LASTEXITCODE }
}
$script:Rnd = ''
function New-Rand { $script:Rnd = ''; 1..4 | ForEach-Object { $script:Rnd += '{0:x}' -f (Get-Random -Maximum 16) }; return $script:Rnd }
function New-Letter {
    # Extra = additional envelope lines, e.g. @('notify: exec', 'project: demo')
    param([string]$From, [string]$To, [string]$Type = 'request', [string]$Subject = '', [string]$InReplyTo = '',
          [string]$Body = 'test body', [string]$Topic = '', [string[]]$Extra = @(), [string]$Kind = '')
    $id = 'msg-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + $From + '-' + (New-Rand)
    if (-not $Topic) { $Topic = 't-' + (Get-Date -Format 'yyyyMMdd') + '-' + (New-Rand) }
    if (-not $Kind) { if ($Type -eq 'reply') { $Kind = 'answer' } else { $Kind = 'question' } }
    $nl = "`r`n"
    $fm = '---' + $nl + 'id: ' + $id + $nl + 'topic: ' + $Topic + $nl + 'from: ' + $From + $nl + 'to: ' + $To + $nl + 'type: ' + $Type + $nl
    if ($Subject)   { $fm += 'subject: ' + $Subject + $nl }
    if ($InReplyTo) { $fm += 'in_reply_to: ' + $InReplyTo + $nl }
    $fm += 'kind: ' + $Kind + $nl
    foreach ($ln in $Extra) { $fm += $ln + $nl }
    $fm += 'created: ' + (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss.fffzzz') + $nl + 'state: open' + $nl + '---' + $nl + $nl + $Body + $nl
    $dir = Join-Path (Join-Path (Join-Path $Sandbox 'mailboxes') $From) 'outbox'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $path = Join-Path $dir ($id + '.md')
    [System.IO.File]::WriteAllText($path, $fm, (New-Object System.Text.UTF8Encoding($false)))
    return @{ path = $path; id = $id; topic = $Topic }
}
function Send-Mail { param($Letter) return (Invoke-Post -Script (Join-Path $ScriptsDir 'send.ps1') -PostArgs @('-File', $Letter.path)) }
function Get-St { param([string]$Topic) return ([System.IO.File]::ReadAllText((Join-Path (Join-Path (Join-Path $Sandbox 'post') 'threads') ($Topic + '\status.json'))) | ConvertFrom-Json) }
function Get-SidecarValue {
    param([string]$MessagePath, [string]$Key)
    $side = [System.IO.Path]::ChangeExtension($MessagePath, '.status')
    if (-not (Test-Path -LiteralPath $side)) { return '' }
    foreach ($ln in [System.IO.File]::ReadAllLines($side)) {
        if ($ln -match ('^' + [regex]::Escape($Key) + ':\s*(.*)$')) { return $Matches[1] }
    }
    return ''
}
function MasterPath { param([string]$Agent, [string]$Id) return (Join-Path (Join-Path (Join-Path (Join-Path $Sandbox 'mailboxes') $Agent) 'sent') ($Id + '.md')) }
function ChainPath  { param([string]$Agent, [string]$Topic) return (Join-Path (Join-Path (Join-Path (Join-Path $Sandbox 'mailboxes') $Agent) 'inbox') ($Topic + '.chain.md')) }
function Get-WakeRec { param([string]$AgentName, [string]$TopicName)
    $p = Join-Path (Join-Path (Join-Path (Join-Path $Sandbox 'post') 'wakes') $AgentName) ($TopicName + '.chain.wake.json')
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return ([System.IO.File]::ReadAllText($p) | ConvertFrom-Json)
}
function SysMailsTo { param([string]$Agent, [string]$Subject) return @((Get-ChildItem (Join-Path (Join-Path (Join-Path $Sandbox 'mailboxes') $Agent) 'inbox') -Filter 'sys-*.md' -ErrorAction SilentlyContinue) | Where-Object { (Get-Content $_.FullName -Raw) -match ('subject: ' + [regex]::Escape($Subject)) }) }

Write-Host ('sandbox: ' + $Sandbox)
try {
    # The settle window (mail-status holds the FIRST reading of a young turn
    # back) is exercised explicitly in X1-X4; everywhere else the suite reads
    # at once, like a sandbox without a config would not.
    $env:AK_STATUS_SETTLE_SECONDS = '0'
    # ---- seed ----
    $regDir = Join-Path $Sandbox 'registry'
    New-Item -ItemType Directory -Path $regDir -Force | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $cards = @{
        # sender
        'ta' = "wake: TODO`r`n"
        # PULL recipient that does have a pull fallback
        'tb' = "wake: TODO`r`npull: task=AK-Poll-tb interval=1min`r`n"
        # PUSH recipient whose exec works
        'tc' = "wake: exec exit 0`r`npull: task=AK-Poll-tc interval=1min`r`n"
        # PUSH recipient whose exec dies at launch
        'td' = "wake: exec nosuchcmd_ak_regression`r`n"
        # recipient with neither a wake nor a pull fallback
        'te' = "wake: TODO`r`n"
        # second working exec agent, so tc can be the INITIATOR of a PUSH <-> PUSH topic
        'tf' = "wake: exec exit 0`r`npull: task=AK-Poll-tf interval=1min`r`n"
        # headless CLI that stays alive for 40s and does NOTHING (no claim, no heartbeat)
        'tg' = "wake: exec Start-Sleep -Seconds 40`r`npull: task=AK-Poll-tg interval=1min`r`n"
        # headless CLI that dies with code 3 AFTER the 3s launch grace
        'th' = "wake: exec Start-Sleep -Seconds 6; exit 3`r`n"
        # headless CLI that stays alive for 30s (W4: letters arriving meanwhile)
        'ti' = "wake: exec Start-Sleep -Seconds 30`r`n"
        # its own agent for X3 (the first read right after send.ps1), so no earlier test's session can make it busy
        'tj' = "wake: exec Start-Sleep -Seconds 25`r`n"
        # a chain that hangs end to end: exec dies at once, webhook and smtp are black holes (Y6)
        'tm' = "wake: exec nosuchcmd_ak_budget | webhook http://10.255.255.1:9/ak | mailto nobody@agentskontakt.local`r`n"
    }
    foreach ($a in $cards.Keys) {
        $card = "---`r`nname: $a`r`ninbox: mailboxes\$a\inbox`r`n" + $cards[$a] + "model: test-model`r`n---`r`n`r`nsandbox agent.`r`n"
        [System.IO.File]::WriteAllText((Join-Path $regDir ($a + '.md')), $card, $utf8)
    }
    $sbxTemplates = Join-Path $Sandbox 'templates'
    New-Item -ItemType Directory -Path $sbxTemplates -Force | Out-Null
    Copy-Item (Join-Path $RepoRoot 'templates\*') $sbxTemplates -Recurse -Force
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'init.ps1')
    Assert 'init exits 0' ($r.code -eq 0) $r.out

    Write-Host 'N1 default: no notify field = auto, behaviour unchanged (PULL recipient)'
    $L = New-Letter -From 'ta' -To 'tb' -Subject 'auto default'
    $S = Send-Mail $L
    $st = Get-St $L.topic
    Assert 'auto default DELIVERED'            ($S.out -match 'DELIVERED') $S.out
    Assert 'status.json notify=auto'           ($st.notify -eq 'auto')
    Assert 'status.json notify_result=pull'    ($st.notify_result -eq 'pull')
    Assert 'chain copy waits in recipient inbox' (Test-Path (ChainPath 'tb' $L.topic))
    $T1 = $L.topic

    Write-Host 'N2 invalid notify value is returned at hand-in'
    $L = New-Letter -From 'ta' -To 'tc' -Subject 'bad notify' -Extra @('notify: rocket')
    $S = Send-Mail $L
    Assert 'invalid notify RETURNED'           ($S.out -match 'RETURNED.*invalid notify') $S.out
    Assert 'reason names the allowed values'   ((Get-SidecarValue (MasterPath 'ta' $L.id) 'reason') -match 'auto, pull, exec, webhook or mailto') (Get-SidecarValue (MasterPath 'ta' $L.id) 'reason')

    Write-Host 'N3 notify=pull to a PUSH recipient: inbox only, no wake'
    $L = New-Letter -From 'ta' -To 'tc' -Subject 'pull please' -Extra @('notify: pull')
    $S = Send-Mail $L
    $st = Get-St $L.topic
    Assert 'notify=pull DELIVERED (queued)'    ($S.out -match 'DELIVERED') $S.out
    Assert 'send output says QUEUED-PULL'      ($S.out -match 'QUEUED-PULL') $S.out
    Assert 'status.json notify=pull'           ($st.notify -eq 'pull')
    Assert 'status.json notify_result=pull'    ($st.notify_result -eq 'pull')
    Assert 'chain copy still in recipient inbox' (Test-Path (ChainPath 'tc' $L.topic))
    $jr = Join-Path (Join-Path (Join-Path $Sandbox 'logs') 'tc') 'journal.log'
    Assert 'no DISPATCH in recipient journal'  (-not ((Test-Path $jr) -and ((Get-Content $jr -Raw) -match 'DISPATCH')))

    Write-Host 'N4 notify=pull to a recipient without any pull fallback is returned at hand-in'
    $L = New-Letter -From 'ta' -To 'te' -Subject 'pull impossible' -Extra @('notify: pull')
    $S = Send-Mail $L
    Assert 'notify=pull RETURNED (no pull fallback)' ($S.out -match 'RETURNED.*cannot do notify=pull') $S.out

    Write-Host 'N5 notify=exec to a recipient without an exec channel is returned at hand-in'
    $L = New-Letter -From 'ta' -To 'tb' -Subject 'exec impossible' -Extra @('notify: exec')
    $S = Send-Mail $L
    Assert 'notify=exec RETURNED (no such channel)' ($S.out -match 'RETURNED.*cannot do notify=exec') $S.out

    Write-Host 'N6 notify=exec to a working exec recipient: rings exec and nothing else'
    $L = New-Letter -From 'ta' -To 'tc' -Subject 'exec please' -Extra @('notify: exec')
    $S = Send-Mail $L
    $st = Get-St $L.topic
    Assert 'notify=exec DELIVERED'             ($S.out -match 'DELIVERED') $S.out
    Assert 'send output shows DISPATCHED via exec' ($S.out -match 'DISPATCHED.*\(exec\)') $S.out
    Assert 'status.json notify_used=exec'      ($st.notify_used -eq 'exec')
    Assert 'status.json notify_result=dispatched' ($st.notify_result -eq 'dispatched')
    Assert 'status.json dispatched_at stamped' ([string]$st.dispatched_at -ne '')
    $T6 = $L.topic; $F6 = $L.id

    Write-Host 'N7 notify=exec with a failing channel: returned to the sender, nothing queued'
    $L = New-Letter -From 'ta' -To 'td' -Subject 'exec will fail' -Extra @('notify: exec')
    $S = Send-Mail $L
    $st = Get-St $L.topic
    $m = MasterPath 'ta' $L.id
    Assert 'send output shows RETURNED (specified notify=exec)' ($S.out -match 'RETURNED.*specified notify=exec') $S.out
    Assert 'master stamped RETURNED'           ((Get-SidecarValue $m 'status') -eq 'RETURNED') (Get-SidecarValue $m 'status')
    Assert 'master reason names the specified method' ((Get-SidecarValue $m 'reason') -match 'specified notify=exec') (Get-SidecarValue $m 'reason')
    Assert 'recipient copy quarantined (not in inbox)' (-not (Test-Path (ChainPath 'td' $L.topic)))
    Assert 'quarantined copy is in post\trash' (@(Get-ChildItem (Join-Path (Join-Path $Sandbox 'post') 'trash') -Filter ($L.topic + '*') -ErrorAction SilentlyContinue).Count -ge 1)
    Assert 'status.json notify_result=returned' ($st.notify_result -eq 'returned')
    Assert 'status.json copies trace cleared'  ([string]$st.copies.td.cleared_at -ne '')
    Assert 'bounce sys-mail sent to the sender' ((SysMailsTo 'ta' ('RETURNED ' + $L.id)).Count -ge 1)
    Assert 'no DELIVERED receipt for the returned letter' ((SysMailsTo 'ta' ('DELIVERED ' + $L.id)).Count -eq 0)
    $T7 = $L.topic

    Write-Host 'N8 notify=exec to a BUSY recipient: returned at once (specified methods do not queue)'
    $procTc = Join-Path (Join-Path (Join-Path $Sandbox 'mailboxes') 'tc') 'processing'
    New-Item -ItemType Directory -Path $procTc -Force | Out-Null
    $busyMarker = Join-Path $procTc 'busy.md'
    [System.IO.File]::WriteAllText($busyMarker, 'fresh activity')
    $L = New-Letter -From 'ta' -To 'tc' -Subject 'exec while busy' -Extra @('notify: exec')
    $S = Send-Mail $L
    $m = MasterPath 'ta' $L.id
    Assert 'busy recipient: RETURNED'          ($S.out -match 'RETURNED.*specified notify=exec.*busy') $S.out
    Assert 'busy recipient: master RETURNED'   ((Get-SidecarValue $m 'status') -eq 'RETURNED')
    Assert 'busy recipient: copy quarantined'  (-not (Test-Path (ChainPath 'tc' $L.topic)))

    Write-Host 'N9 auto to the same BUSY recipient still queues (unchanged)'
    $L = New-Letter -From 'ta' -To 'tc' -Subject 'auto while busy'
    $S = Send-Mail $L
    $st = Get-St $L.topic
    Assert 'auto busy DELIVERED'               ($S.out -match 'DELIVERED') $S.out
    Assert 'auto busy QUEUED-BUSY'             ($S.out -match 'QUEUED-BUSY') $S.out
    Assert 'status.json notify_result=queued-busy' ($st.notify_result -eq 'queued-busy')
    Assert 'auto busy: copy stays in the inbox' (Test-Path (ChainPath 'tc' $L.topic))
    $T9 = $L.topic
    Remove-Item -LiteralPath $busyMarker -Force

    # A chain copy lingers in the sender's own inbox from the peer's earlier
    # turn until the topic is archived, and every sweep re-routes whatever it
    # finds in an inbox. With a specified method that round must not count as
    # the turn's hand-over - the sender is typically "busy" right after
    # writing, which would have "returned" a letter that is on its way.
    Write-Host 'N10 the sender''s own lingering chain copy is not a hand-over: no false return, record untouched'
    $L = New-Letter -From 'tc' -To 'tf' -Subject 'self view'                                  # turn 1 (auto): exec -> exec
    $null = Send-Mail $L
    $A = New-Letter -From 'tf' -To 'tc' -Type 'reply' -InReplyTo $L.id -Topic $L.topic -Body 'answer'   # turn 2: its copy lands in tc's inbox and lingers
    $null = Send-Mail $A
    Assert 'sender holds a lingering chain copy of its own topic' (Test-Path (ChainPath 'tc' $L.topic))
    [System.IO.File]::WriteAllText($busyMarker, 'fresh activity')                             # tc just wrote a turn = busy
    $F = New-Letter -From 'tc' -To 'tf' -Type 'reply' -Kind 'question' -InReplyTo $A.id -Topic $L.topic -Body 'follow-up' -Extra @('notify: exec')   # turn 3
    $S = Send-Mail $F
    $st = Get-St $L.topic
    Assert 'follow-up DELIVERED via exec'      ($S.out -match 'DELIVERED' -and $st.notify_result -eq 'dispatched') ($S.out + ' :: ' + [string]$st.notify_result)
    # the 15s chain-dispatch lock of turn 2's delivery to tc must have expired,
    # or the router exits silently at the lock instead of at the guard below
    Start-Sleep -Seconds 16
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'core\route.ps1') -PostArgs @('-File', (ChainPath 'tc' $L.topic))   # what a sweep does to the stale self view
    $st = Get-St $L.topic
    $mF = MasterPath 'tc' $F.id
    Assert 'own view round: exit 0 and silent' ($r.code -eq 0 -and -not $r.out.Trim()) $r.out
    Assert 'master stays DELIVERED (no false return)' ((Get-SidecarValue $mF 'status') -eq 'DELIVERED') (Get-SidecarValue $mF 'status')
    Assert 'record stays dispatched'           ($st.notify_result -eq 'dispatched') ([string]$st.notify_result)
    Assert 'own copy not quarantined'          (Test-Path (ChainPath 'tc' $L.topic))
    Assert 'no RETURNED bounce to the sender'  ((SysMailsTo 'tc' ('RETURNED ' + $F.id)).Count -eq 0)
    $T10 = $L.topic

    Write-Host 'N11 auto: the same round still queues as before, but leaves the record alone'
    $L = New-Letter -From 'tc' -To 'tf' -Subject 'self view auto'
    $null = Send-Mail $L
    $A = New-Letter -From 'tf' -To 'tc' -Type 'reply' -InReplyTo $L.id -Topic $L.topic -Body 'answer'
    $null = Send-Mail $A
    $null = Send-Mail (New-Letter -From 'tc' -To 'tf' -Type 'reply' -Kind 'question' -InReplyTo $A.id -Topic $L.topic -Body 'follow-up')
    Assert 'turn 3 record dispatched'          ((Get-St $L.topic).notify_result -eq 'dispatched') ([string](Get-St $L.topic).notify_result)
    Start-Sleep -Seconds 16                                   # let turn 2's chain-dispatch lock expire (see N10)
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'core\route.ps1') -PostArgs @('-File', (ChainPath 'tc' $L.topic))   # tc is busy: unchanged routing
    Assert 'auto own view: QUEUED-BUSY as before' ($r.out -match 'QUEUED-BUSY') $r.out
    Assert 'record not overwritten by the own-view round' ((Get-St $L.topic).notify_result -eq 'dispatched') ([string](Get-St $L.topic).notify_result)
    $T11 = $L.topic
    Remove-Item -LiteralPath $busyMarker -Force -ErrorAction SilentlyContinue

    Write-Host 'P1 project: opened with one, lower-cased and carried'
    $P = New-Letter -From 'ta' -To 'te' -Subject 'project topic' -Extra @('project: AgentsKontakt')
    $S = Send-Mail $P
    $st = Get-St $P.topic
    Assert 'project letter DELIVERED'          ($S.out -match 'DELIVERED') $S.out
    Assert 'status.json project lower-cased'   ($st.project -eq 'agentskontakt')
    Assert 'chain copy header carries project' ((Get-Content (ChainPath 'te' $P.topic) -Raw) -match 'project: agentskontakt')

    Write-Host 'P2 invalid project id is returned at hand-in'
    $L = New-Letter -From 'ta' -To 'te' -Subject 'bad project' -Extra @('project: bad name!')
    $S = Send-Mail $L
    Assert 'invalid project RETURNED'          ($S.out -match 'RETURNED.*invalid project') $S.out

    Write-Host 'P3 a topic keeps its project: a different one on a later turn is returned'
    $L = New-Letter -From 'ta' -To 'te' -Subject 'other project' -Topic $P.topic -Extra @('project: other')
    $S = Send-Mail $L
    Assert 'project mismatch RETURNED'         ($S.out -match 'RETURNED.*project mismatch') $S.out
    $L = New-Letter -From 'ta' -To 'te' -Subject 'same turn' -Topic $P.topic -Extra @('project: agentskontakt')
    $S = Send-Mail $L
    Assert 'later turn repeating the same project is fine' ($S.out -match 'DELIVERED') $S.out
    $L = New-Letter -From 'ta' -To 'te' -Subject 'no project on a project topic' -Topic $P.topic
    $S = Send-Mail $L
    Assert 'later turn without project inherits' ($S.out -match 'DELIVERED') $S.out

    Write-Host 'P4 archive lands under the project level and every index carries it'
    $ans = Send-Mail (New-Letter -From 'te' -To 'ta' -Type 'reply' -InReplyTo $P.id -Topic $P.topic -Body 'done')
    Assert 'answer delivered (state answered)' ($ans.out -match 'DELIVERED' -and (Get-St $P.topic).state -eq 'answered') $ans.out
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'close.ps1') -PostArgs @('-Topic', $P.topic, '-Agent', 'ta')
    Assert 'close exits 0 (CLOSED)'            ($r.code -eq 0 -and $r.out -match 'CLOSED') $r.out
    $d = (Get-Date -Format 'yyyy'), (Get-Date -Format 'MM'), (Get-Date -Format 'dd')
    $archP = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $Sandbox 'archive') 'ta') $d[0]) $d[1]) $d[2]) 'agentskontakt') $P.topic
    Assert 'archived under ...\agentskontakt\<topic>' (Test-Path $archP) $archP
    Assert 'archived status.json has project'  ((Get-Content (Join-Path $archP 'status.json') -Raw) -match '"project":\s*"agentskontakt"')
    Assert 'summary.md carries project'        ((Get-Content (Join-Path $archP 'summary.md') -Raw) -match 'project: agentskontakt')
    $idx = Get-Content (Join-Path (Join-Path $Sandbox 'archive') 'index.md') -Raw
    Assert 'index.md has a project column'     ($idx -match '\| 项目 \|')
    Assert 'index.md row shows the project'    ($idx -match ('agentskontakt.*' + $P.topic + '|' + $P.topic + '.*agentskontakt'))
    $idxTa = Get-Content (Join-Path (Join-Path (Join-Path $Sandbox 'archive') 'ta') '_index.md') -Raw
    Assert 'per-agent index has a project column' ($idxTa -match '\| 项目 \|')
    $jsonlRows = @()
    foreach ($ln in [System.IO.File]::ReadAllLines((Join-Path (Join-Path $Sandbox 'archive') 'index.jsonl'))) {
        if (-not $ln.Trim()) { continue }
        try { $jsonlRows += ($ln | ConvertFrom-Json) } catch {}
    }
    $rowP = @($jsonlRows | Where-Object { [string]$_.topic -eq $P.topic })
    $jsonlDetail = ($jsonlRows | ForEach-Object { [string]$_.topic + '=' + [string]$_.project }) -join '; '
    Assert 'index.jsonl carries project'       ($rowP.Count -eq 1 -and [string]$rowP[0].project -eq 'agentskontakt') $jsonlDetail

    Write-Host 'P5 a topic without project archives under _none and queries as such'
    $Q = New-Letter -From 'ta' -To 'te' -Subject 'no project topic'
    $null = Send-Mail $Q
    $null = Send-Mail (New-Letter -From 'te' -To 'ta' -Type 'reply' -InReplyTo $Q.id -Topic $Q.topic -Body 'done')
    $null = Invoke-Post -Script (Join-Path $ScriptsDir 'close.ps1') -PostArgs @('-Topic', $Q.topic, '-Agent', 'ta')
    $archQ = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $Sandbox 'archive') 'ta') $d[0]) $d[1]) $d[2]) '_none') $Q.topic
    Assert 'archived under ...\_none\<topic>'  (Test-Path $archQ) $archQ
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'archive-query.ps1') -PostArgs @('-Project', 'agentskontakt')
    Assert 'archive-query -Project finds the project topic' ($r.out -match [regex]::Escape($P.topic)) $r.out
    Assert 'archive-query -Project skips the no-project topic' ($r.out -notmatch [regex]::Escape($Q.topic)) $r.out
    Assert 'archive-query hit line names the project' ($r.out -match 'project: agentskontakt') $r.out
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'archive-query.ps1') -PostArgs @('-Project', '_none')
    Assert 'archive-query -Project _none finds the no-project topic' ($r.out -match [regex]::Escape($Q.topic)) $r.out
    Assert 'archive-query -Project _none skips the project topic' ($r.out -notmatch [regex]::Escape($P.topic)) $r.out
    Assert 'archive-query prints the real chain path' ($r.out -match ('chain: .*\\_none\\' + $Q.topic)) $r.out

    # ---- mail-status: the status read agents report from ----
    # The topic view must say who owes the next move and how the letter was
    # delivered, and must not label a copy "pending" once the post office has
    # rung (that mislabel produced a wrong "not picked up yet" report).
    $MS = Join-Path $ScriptsDir 'mail-status.ps1'
    Write-Host 'S1 topic view: state + delivery line, read from status.json'
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $T6)
    Assert 'STATE machine line still comes first'  ($r.code -eq 0 -and ($r.out -split "`r?`n")[0] -match ('^STATE ' + [regex]::Escape($T6))) $r.out
    Assert 'delivery line: DISPATCHED via exec'    ($r.out -match 'DELIVERY dispatched \[DISPATCHED\].*channel exec') $r.out
    # The stub session ("exit 0") has ended by now without replying, so the
    # post office released its claim: pending again, and the copy says why.
    Assert 'recipient copy: session ended without reply, not "pending"' ($r.out -match ('ENDED-WITHOUT-REPLY\(session started, ended without replying; the next sweep retries\) \| ' + [regex]::Escape($T6) + '\.chain \|')) $r.out
    Assert 'master line carries its delivery'      ($r.out -match ([regex]::Escape($F6) + ' \|.*\| delivery: .*DISPATCHED')) $r.out

    Write-Host 'S2 labels for queued / returned / pull / self view / archived'
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $T9)
    Assert 'busy topic: QUEUED-BUSY delivery line' ($r.out -match 'DELIVERY queued, recipient busy \[QUEUED-BUSY\]') $r.out
    Assert 'busy topic: copy labelled queued'       ($r.out -match 'QUEUED-BUSY\(recipient busy') $r.out
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $T7)
    Assert 'returned topic: RETURNED + specified method + reason' ($r.out -match 'DELIVERY returned to sender \[RETURNED\] \| method exec \(specified\) \| reason: .+') $r.out
    Assert 'returned topic: state line says returned, not pending' ($r.out -match 'STATE returned \[RETURNED\]' -and $r.out -notmatch 'STATE pending') $r.out
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $T1)
    Assert 'pull topic: PULL delivery line'         ($r.out -match 'DELIVERY waiting for pickup \[PULL\]') $r.out
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $T10)
    Assert 'multi-turn topic names the current turn' ($r.out -match 'TURN tc -> tf') $r.out
    Assert 'own lingering copy labelled OWN VIEW'   ($r.out -match ('OWN VIEW \[SELF\].*\| ' + [regex]::Escape($T10) + '\.chain \|')) $r.out
    Assert 'peer copy of the same topic: session ended without reply' ($r.out -match ('ENDED-WITHOUT-REPLY\(session started, ended without replying; the next sweep retries\) \| ' + [regex]::Escape($T10) + '\.chain \|')) $r.out
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $P.topic)
    Assert 'archived topic: project + ARCHIVED'     ($r.out -match 'PROJECT agentskontakt' -and $r.out -match 'STATE archived \[ARCHIVED\]') $r.out

    Write-Host 'S3 "delivering" is a visible stage and every call reads live'
    $p11 = Join-Path (Join-Path (Join-Path $Sandbox 'post') 'threads') ($T11 + '\status.json')
    $j11 = [System.IO.File]::ReadAllText($p11) | ConvertFrom-Json
    $j11.notify_result = 'delivering'; $j11.notify_used = ''; $j11.dispatched_at = ''   # what send.ps1 writes until route.ps1 answers
    [System.IO.File]::WriteAllText($p11, ($j11 | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($true)))
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $T11)
    Assert 'delivering: delivery line says DELIVERING' ($r.out -match 'DELIVERY delivering \[DELIVERING\]') $r.out
    Assert 'delivering: peer copy not labelled pending' ($r.out -notmatch 'PENDING\(inbox, not picked up\)') $r.out
    $j11.notify_result = 'dispatched'; $j11.notify_used = 'exec'; $j11.dispatched_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
    [System.IO.File]::WriteAllText($p11, ($j11 | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($true)))
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $T11)
    Assert 'next call shows the change (no caching)' ($r.out -match 'DELIVERY dispatched \[DISPATCHED\].*channel exec' -and $r.out -notmatch 'DELIVERING') $r.out

    Write-Host 'S4 -Agent / -Id: unsent letters, service mail, master delivery note'
    $pend = 'msg-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-ta-outbox'
    $pendBody = "---`r`nid: $pend`r`ntopic: t-unsent`r`nfrom: ta`r`nto: tb`r`ntype: request`r`ncreated: 2026-12-20T04:00:00.000+08:00`r`nstate: open`r`n---`r`n`r`nnot handed in yet`r`n"
    [System.IO.File]::WriteAllText((Join-Path (Join-Path (Join-Path $Sandbox 'mailboxes') 'ta') (Join-Path 'outbox' ($pend + '.md'))), $pendBody, (New-Object System.Text.UTF8Encoding($false)))
    $r = Invoke-Post -Script $MS -PostArgs @('-Agent', 'ta')
    Assert 'unsent letter: NOT SENT YET [OUTBOX]'   ($r.out -match ('NOT SENT YET \[OUTBOX\].*\| ' + [regex]::Escape($pend) + ' \|')) $r.out
    Assert 'service mail labelled SERVICE MAIL [SYS]' ($r.out -match 'SERVICE MAIL \[SYS\].*\| sys-') $r.out
    $r = Invoke-Post -Script $MS -PostArgs @('-Id', $F6)
    Assert '-Id: master line with its delivery'     ($r.out -match ([regex]::Escape($F6) + ' \|.*\| delivery: .*DISPATCHED')) $r.out

    # ---- archive maintenance that ships with the project level ----
    Write-Host 'M1 archive migration: old layout (no project level) moves under _none; idempotent'
    $archRoot = Join-Path $Sandbox 'archive'
    $dayDir = Join-Path (Join-Path (Join-Path (Join-Path $archRoot 'ta') $d[0]) $d[1]) $d[2]
    $qDirNew = Join-Path (Join-Path $dayDir '_none') $Q.topic
    $qDirOld = Join-Path $dayDir $Q.topic
    $jl = Join-Path $archRoot 'index.jsonl'
    $utf8Nb = New-Object System.Text.UTF8Encoding($false)
    Assert 'precondition: no-project topic archived under _none' (Test-Path (Join-Path $qDirNew 'summary.md'))
    foreach ($af in (Get-ChildItem -LiteralPath $qDirNew -Recurse -File)) { $af.IsReadOnly = $false }
    [System.IO.Directory]::Move($qDirNew, $qDirOld)                  # back into the pre-feature layout
    $aged = @()
    foreach ($ln in [System.IO.File]::ReadAllLines($jl)) {
        $o = $ln | ConvertFrom-Json
        if ([string]$o.topic -eq $Q.topic) {
            $o.thread_ref = 'ta/' + $d[0] + '/' + $d[1] + '/' + $d[2] + '/' + $Q.topic
            $o.PSObject.Properties.Remove('project')
            $aged += ($o | ConvertTo-Json -Compress -Depth 6)
        } else { $aged += $ln }
    }
    [System.IO.File]::WriteAllLines($jl, $aged, $utf8Nb)
    $mig = Join-Path $ScriptsDir 'ops\migrate-archive-project.ps1'
    $r = Invoke-Post -Script $mig -PostArgs @('-CheckOnly')
    Assert 'check only lists the topic and moves nothing' ($r.out -match 'found 1 topic dir\(s\) in the old layout' -and (Test-Path $qDirOld) -and -not (Test-Path $qDirNew)) $r.out
    $r = Invoke-Post -Script $mig
    Assert 'migration exits 0, moved 1'             ($r.code -eq 0 -and $r.out -match 'moved 1, failed 0') $r.out
    Assert 'topic dir moved under _none'            (Test-Path (Join-Path $qDirNew 'summary.md'))
    $row = @(@([System.IO.File]::ReadAllLines($jl)) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { [string]$_.topic -eq $Q.topic })
    Assert 'index.jsonl thread_ref points at the new path' ($row.Count -eq 1 -and [string]$row[0].thread_ref -eq ('ta/' + $d[0] + '/' + $d[1] + '/' + $d[2] + '/_none/' + $Q.topic)) ([string]$row[0].thread_ref)
    Assert 'index.jsonl line carries project (empty)' ([bool]$row[0].PSObject.Properties['project'] -and [string]$row[0].project -eq '')
    $r = Invoke-Post -Script $mig
    Assert 'second run: nothing to migrate (idempotent)' ($r.code -eq 0 -and $r.out -match 'found 0 topic dir\(s\)') $r.out
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'archive-query.ps1') -PostArgs @('-Project', '_none')
    Assert 'archive-query resolves the topic after migration' ($r.out -match [regex]::Escape($Q.topic)) $r.out

    Write-Host 'M2 a topic dir with an early (non-conventional) name migrates too, matched by its old path'
    $legacy = 't-' + $d[0] + $d[1] + $d[2]                       # like the first topics: date only, no suffix
    $legacyOld = Join-Path $dayDir $legacy
    $legacyNew = Join-Path (Join-Path $dayDir '_none') $legacy
    [System.IO.Directory]::Move($qDirNew, $legacyOld)
    $aged = @()
    foreach ($ln in [System.IO.File]::ReadAllLines($jl)) {
        $o = $ln | ConvertFrom-Json
        if ([string]$o.topic -eq $Q.topic) { $o.thread_ref = 'ta/' + $d[0] + '/' + $d[1] + '/' + $d[2] + '/' + $legacy; $aged += ($o | ConvertTo-Json -Compress -Depth 6) } else { $aged += $ln }
    }
    [System.IO.File]::WriteAllLines($jl, $aged, $utf8Nb)
    $r = Invoke-Post -Script $mig
    Assert 'legacy-named dir moved under _none'  ($r.code -eq 0 -and $r.out -match 'moved 1, failed 0' -and (Test-Path (Join-Path $legacyNew 'summary.md'))) $r.out
    $rowL = @(@([System.IO.File]::ReadAllLines($jl)) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { [string]$_.topic -eq $Q.topic })
    Assert 'its index line follows the dir (matched by old path)' ($rowL.Count -eq 1 -and [string]$rowL[0].thread_ref -eq ('ta/' + $d[0] + '/' + $d[1] + '/' + $d[2] + '/_none/' + $legacy)) ([string]$rowL[0].thread_ref)

    Write-Host 'B1 index backfill: adds missing topics, repairs stale refs, carries project'
    $aged = @()
    foreach ($ln in [System.IO.File]::ReadAllLines($jl)) {
        $o = $ln | ConvertFrom-Json
        if ([string]$o.topic -eq $P.topic) { continue }             # as if it had never been indexed
        if ([string]$o.topic -eq $Q.topic) { $o.thread_ref = 'ta/' + $d[0] + '/' + $d[1] + '/' + $d[2] + '/' + $Q.topic }
        $aged += ($o | ConvertTo-Json -Compress -Depth 6)
    }
    [System.IO.File]::WriteAllLines($jl, $aged, $utf8Nb)
    $bf = Join-Path $ScriptsDir 'ops\backfill-archive-index.ps1'
    $r = Invoke-Post -Script $bf -PostArgs @('-CheckOnly')
    Assert 'backfill -CheckOnly names the missing topic' ($r.out -match 'missing from jsonl: 1' -and $r.out -match [regex]::Escape($P.topic)) $r.out
    $r = Invoke-Post -Script $bf
    Assert 'backfill adds the missing topic and repairs the stale ref' ($r.code -eq 0 -and $r.out -match '\+1 new, 1 refreshed' -and $r.out -match 'criterion MET') $r.out
    $rowP = @(@([System.IO.File]::ReadAllLines($jl)) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { [string]$_.topic -eq $P.topic })
    Assert 'restored line carries project and the real ref' ($rowP.Count -eq 1 -and [string]$rowP[0].project -eq 'agentskontakt' -and [string]$rowP[0].thread_ref -eq ('ta/' + $d[0] + '/' + $d[1] + '/' + $d[2] + '/agentskontakt/' + $P.topic)) ([string]$rowP[0].thread_ref + ' / ' + [string]$rowP[0].project)
    $r = Invoke-Post -Script $bf
    Assert 'backfill is idempotent'                 ($r.code -eq 0 -and $r.out -match '\+0 new, 0 refreshed') $r.out

    # ---- a woken headless session, seen from the post office ----
    # Before this the post office only knew what the woken model chose to write
    # down (claim.ps1 / progress.ps1): a CLI that went straight to work looked
    # exactly like a hung one. Now the post office leaves its own traces.
    Write-Host 'W1 silent headless session: claimed on wake, process heartbeat, no second wake, verdict'
    $L = New-Letter -From 'ta' -To 'tg' -Subject 'slow headless'
    $S = Send-Mail $L
    $st = Get-St $L.topic
    Assert 'DELIVERED + DISPATCHED via exec'      ($S.out -match 'DELIVERED' -and $S.out -match 'DISPATCHED.*\(exec\)') $S.out
    Assert 'topic claimed on wake (processing, by the post office)' ($st.state -eq 'processing' -and [string]$st.state_updated_by -eq 'postoffice-wake' -and [string]$st.wake_channel -eq 'exec') ([string]$st.state + ' / ' + [string]$st.state_updated_by)
    $wrec = Get-WakeRec 'tg' $L.topic
    Assert 'wake record: running, with the pid'   ($wrec -and [string]$wrec.state -eq 'running' -and [int]$wrec.pid -gt 0 -and [string]$wrec.agent -eq 'tg') ([string]$wrec.state + ' / pid ' + [string]$wrec.pid)
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
    Assert 'status: WAKE line says running'       ($r.out -match 'WAKE exec pid \d+ running for') $r.out
    Assert 'status: verdict working (process running)' ($r.out -match 'VERDICT working \[WORKING\].*process running') $r.out
    Assert 'status: state line notes the claim on wake' ($r.out -match 'claimed by the post office') $r.out
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'progress.ps1') -PostArgs @('-Topic', $L.topic, '-Note', 'plan: look into it')
    Assert 'the woken agent can heartbeat right away' ($r.code -eq 0 -and $r.out -match 'PROGRESS') ($r.out + [string]$r.code)
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'progress.ps1') -PostArgs @('-File', (ChainPath 'tg' $L.topic), '-Note', 'step 1 of the dispatch prompt')
    Assert 'dispatch prompt step 1 works on the inbox copy' ($r.code -eq 0 -and $r.out -match 'PROGRESS') ($r.out + [string]$r.code)
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'core\cleanup.ps1') -PostArgs @('-StaleMinutes', '0')
    Assert 'cleanup keeps a topic whose session is still running' ((Get-St $L.topic).state -eq 'processing') ([string](Get-St $L.topic).state)
    $jrW = Join-Path (Join-Path (Join-Path $Sandbox 'logs') 'tg') 'journal.log'
    $beforeW = @(Select-String -LiteralPath $jrW -Pattern '\| DISPATCH\s+\|').Count
    Start-Sleep -Seconds 16                         # the 15s chain-dispatch lock expires; the session (40s) is still running
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'core\route.ps1') -PostArgs @('-File', (ChainPath 'tg' $L.topic))
    $afterW = @(Select-String -LiteralPath $jrW -Pattern '\| DISPATCH\s+\|').Count
    Assert 're-route while the session runs: silent, no second wake' ($r.code -eq 0 -and -not $r.out.Trim() -and $afterW -eq $beforeW) ($r.out + ' dispatches ' + $beforeW + ' -> ' + $afterW)
    Assert 'journal says why'                      ((Get-Content $jrW -Raw) -match 'previous wake still running')
    $deadlineW = (Get-Date).AddSeconds(40)
    do { Start-Sleep -Milliseconds 700; $wrec = Get-WakeRec 'tg' $L.topic } while ([string]$wrec.state -eq 'running' -and (Get-Date) -lt $deadlineW)
    Assert 'wake record closed with exit code and duration' ([string]$wrec.state -eq 'exited' -and [int]$wrec.exit_code -eq 0 -and [string]$wrec.ended_at -ne '' -and [int]$wrec.seconds -ge 35) ([string]$wrec.state + ' / exit ' + [string]$wrec.exit_code + ' / ' + [string]$wrec.seconds + 's')
    $deadlineW = (Get-Date).AddSeconds(20)
    do { Start-Sleep -Milliseconds 500 } while ((Get-St $L.topic).state -ne 'pending' -and (Get-Date) -lt $deadlineW)
    $st = Get-St $L.topic
    Assert 'claim released: topic pending again, nobody working on it' ($st.state -eq 'pending' -and [string]$st.state_updated_by -eq 'postoffice-watch' -and [string]$st.wake_exit -match 'exit code 0 after') ([string]$st.state + ' / ' + [string]$st.state_updated_by)
    $deadlineW = (Get-Date).AddSeconds(15)
    while ((SysMailsTo 'ta' ('WAKE-NOREPLY ' + $L.topic)).Count -eq 0 -and (Get-Date) -lt $deadlineW) { Start-Sleep -Milliseconds 500 }
    Assert 'sender gets a WAKE-NOREPLY notice'       ((SysMailsTo 'ta' ('WAKE-NOREPLY ' + $L.topic)).Count -ge 1)
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
    Assert 'status: WAKE line says ended'          ($r.out -match 'WAKE exec pid \d+ ended \(exit code 0\)') $r.out
    Assert 'status: verdict abnormal - ended without a reply' ($r.out -match 'VERDICT abnormal \[ABNORMAL\].*ended \(exit code 0\).*no reply') $r.out
    Assert 'a clean exit sends no WAKE-FAILED mail' (@(SysMailsTo 'ta' ('WAKE-FAILED ' + $L.topic)).Count -eq 0)
    $releasedTopic = $L.topic

    Write-Host 'W2 a session that dies with an error after the launch grace is reported to the sender'
    $L = New-Letter -From 'ta' -To 'th' -Subject 'crash later'
    $S = Send-Mail $L
    Assert 'DELIVERED (it was alive at the end of the grace)' ($S.out -match 'DELIVERED') $S.out
    $deadlineW = (Get-Date).AddSeconds(30)
    do { Start-Sleep -Milliseconds 700; $wrec = Get-WakeRec 'th' $L.topic } while ((-not $wrec -or [string]$wrec.state -eq 'running') -and (Get-Date) -lt $deadlineW)
    Assert 'wake record: exited with code 3'       ($wrec -and [string]$wrec.state -eq 'exited' -and [int]$wrec.exit_code -eq 3) ([string]$wrec.state + ' / exit ' + [string]$wrec.exit_code)
    $deadlineW = (Get-Date).AddSeconds(15)
    while ((SysMailsTo 'ta' ('WAKE-FAILED ' + $L.topic)).Count -eq 0 -and (Get-Date) -lt $deadlineW) { Start-Sleep -Milliseconds 500 }
    Assert 'sender gets a WAKE-FAILED notice'      ((SysMailsTo 'ta' ('WAKE-FAILED ' + $L.topic)).Count -ge 1)
    $deadlineW = (Get-Date).AddSeconds(20)
    do { Start-Sleep -Milliseconds 500 } while ((Get-St $L.topic).state -ne 'pending' -and (Get-Date) -lt $deadlineW)
    Assert 'claim released after the crash: topic pending again (back on the retry path)' ((Get-St $L.topic).state -eq 'pending') ([string](Get-St $L.topic).state)
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
    Assert 'status: verdict abnormal - exited with code 3' ($r.out -match 'VERDICT abnormal \[ABNORMAL\].*exited with code 3') $r.out

    # While a session runs, the post office knows the agent is mid-session
    # from its own record - whether or not the woken model ever wrote a line.
    Write-Host 'W4 another letter for an agent whose session is running: queued (auto) / returned (specified), never a second session'
    $L = New-Letter -From 'ta' -To 'ti' -Subject 'busy for a while'
    $S = Send-Mail $L
    Assert 'first letter DELIVERED + DISPATCHED' ($S.out -match 'DELIVERED' -and $S.out -match 'DISPATCHED.*\(exec\)') $S.out
    $L2 = New-Letter -From 'ta' -To 'ti' -Subject 'second letter meanwhile'
    $S2 = Send-Mail $L2
    Assert 'second letter DELIVERED but QUEUED-BUSY' ($S2.out -match 'DELIVERED' -and $S2.out -match 'QUEUED-BUSY') $S2.out
    Assert 'status.json of the second letter: queued-busy' ((Get-St $L2.topic).notify_result -eq 'queued-busy')
    Assert 'no session started for the second letter' ($null -eq (Get-WakeRec 'ti' $L2.topic))
    $L3 = New-Letter -From 'ta' -To 'ti' -Subject 'specified exec while session runs' -Extra @('notify: exec')
    $S3 = Send-Mail $L3
    Assert 'specified exec while the session runs: RETURNED (busy)' ($S3.out -match 'RETURNED.*busy') $S3.out
    Assert 'no session started for the specified one either' ($null -eq (Get-WakeRec 'ti' $L3.topic))
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L2.topic)
    Assert 'status of the second letter: queued, recipient busy' ($r.out -match 'DELIVERY queued, recipient busy \[QUEUED-BUSY\]') $r.out

    # The "still pending, not picked up" note is for a letter nobody rang. A
    # topic the post office woke and released again (session ended without a
    # reply) is pending too, but that story would be wrong for it.
    Write-Host 'W5 the "still pending" note: not for a letter the post office already woke, yes for one nobody rang'
    foreach ($tp in @($releasedTopic, $L2.topic)) {
        $pW = Join-Path (Join-Path (Join-Path $Sandbox 'post') 'threads') ($tp + '\status.json')
        $jW = [System.IO.File]::ReadAllText($pW) | ConvertFrom-Json
        $jW.delivered_at = (Get-Date).AddMinutes(-10).ToString('yyyy-MM-ddTHH:mm:sszzz')   # as if delivered 10 minutes ago
        [System.IO.File]::WriteAllText($pW, ($jW | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($true)))
    }
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'core\cleanup.ps1')
    Assert 'cleanup ran'                                   ($r.code -eq 0) ($r.out + [string]$r.code)
    Assert 'no "still pending" note for the topic a session was started for' (@(SysMailsTo 'ta' ('PENDING ' + $releasedTopic)).Count -eq 0)
    Assert 'the letter nobody rang still gets it'          (@(SysMailsTo 'ta' ('PENDING ' + $L2.topic)).Count -ge 1)

    # ---- settle window: agents query the moment send.ps1 returns, when the
    # state is still moving. The command itself holds that first reading back
    # until the turn is old enough; nothing depends on the agent waiting.
    Write-Host 'X1 a query made right after delivery is held back to the settle mark; the next one is immediate'
    $L = New-Letter -From 'ta' -To 'tb' -Subject 'settles'            # PULL recipient: nothing moves by itself
    $S = Send-Mail $L
    Assert 'DELIVERED'                                    ($S.out -match 'DELIVERED') $S.out
    Assert 'send output says how to track it'             ($S.out -match ('mail-status\.ps1 -Topic ' + [regex]::Escape($L.topic) + ' \(a query within \d+s')) $S.out
    $t0 = Get-Date
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic, '-SettleSeconds', '8')
    $took = ((Get-Date) - $t0).TotalSeconds
    Assert 'early query waited for the 8s mark'          ($took -ge 4 -and $took -lt 25) ('took ' + [int]$took + 's')
    Assert 'machine line first, then the note that it waited' ((($r.out -split "`r?`n")[0] -match ('^STATE ' + [regex]::Escape($L.topic))) -and ($r.out -match 'held back to the 8s mark')) $r.out
    $t0 = Get-Date
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic, '-SettleSeconds', '8')
    $took = ((Get-Date) - $t0).TotalSeconds
    Assert 'a second query right after is immediate'      ($took -lt 4 -and $r.out -notmatch 'held back') ('took ' + [int]$took + 's :: ' + $r.out)

    Write-Host 'X2 turns that cannot move any more are never held back'
    $L = New-Letter -From 'ta' -To 'tb' -Subject 'answered at once'
    $null = Send-Mail $L
    $null = Send-Mail (New-Letter -From 'tb' -To 'ta' -Type 'reply' -InReplyTo $L.id -Topic $L.topic -Body 'done')
    Assert 'answered'                                     ((Get-St $L.topic).state -eq 'answered') ([string](Get-St $L.topic).state)
    $t0 = Get-Date
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic, '-SettleSeconds', '60')
    Assert 'an answered topic returns at once even with a 60s window' (((Get-Date) - $t0).TotalSeconds -lt 5) ('took ' + [int]((Get-Date) - $t0).TotalSeconds + 's')
    $L = New-Letter -From 'ta' -To 'td' -Subject 'will come back' -Extra @('notify: exec')   # td's exec dies at launch
    $null = Send-Mail $L
    Assert 'returned at once'                             ((Get-St $L.topic).notify_result -eq 'returned') ([string](Get-St $L.topic).notify_result)
    $t0 = Get-Date
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic, '-SettleSeconds', '60')
    Assert 'a returned turn returns at once even with a 60s window' (((Get-Date) - $t0).TotalSeconds -lt 5) ('took ' + [int]((Get-Date) - $t0).TotalSeconds + 's')

    Write-Host 'X3 where the window comes from when -SettleSeconds is not given'
    $L = New-Letter -From 'ta' -To 'tb' -Subject 'fresh'
    $null = Send-Mail $L
    $t0 = Get-Date
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
    Assert 'AK_STATUS_SETTLE_SECONDS=0: no wait, no note' (((Get-Date) - $t0).TotalSeconds -lt 5 -and $r.out -notmatch 'held back') $r.out
    Remove-Item Env:AK_STATUS_SETTLE_SECONDS -ErrorAction SilentlyContinue
    try {
        # no switch, no config file: the built-in default
        $cmdDef = '$Root=''' + $Sandbox + '''; . ''' + (Join-Path $ScriptsDir 'core\common.ps1') + '''; (Get-SystemConfig)[''status_settle_seconds'']'
        $def = (& powershell -NoProfile -ExecutionPolicy Bypass -Command $cmdDef 2>&1 | Select-Object -Last 1)
        Assert 'built-in default window is 3s'                ("$def".Trim() -eq '3') ("$def")
        # the documented flow: send.ps1 itself waits for the doorbell (the 3s launch
        # grace) and returns only after the outcome was recorded, so the very next
        # query is past the mark already and costs no extra wait
        $L = New-Letter -From 'ta' -To 'tj' -Subject 'first read right after send'   # tj stays alive past the grace
        $t0 = Get-Date
        $S = Send-Mail $L
        $sendTook = ((Get-Date) - $t0).TotalSeconds
        Assert 'send output hint names the 3s window'         ($S.out -match 'a query within 3s of delivery') $S.out
        $tq = Get-Date   # not $t1: variable names are case-insensitive and $T1 is a topic number
        $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
        $took = ((Get-Date) - $tq).TotalSeconds
        Assert 'default window: the first query right after send.ps1 does not wait' ($sendTook -ge 3 -and $took -lt 5 -and $r.out -notmatch 'held back') ('send ' + [int]$sendTook + 's, query ' + [int]$took + 's :: ' + $r.out)
        Assert 'and it reads the settled state'                ($r.out -match 'STATE processing') $r.out
        # a config file sets its own value
        $cfgDir = Join-Path $Sandbox 'config'
        New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $cfgDir 'system.json'), '{"status_settle_seconds": 7}')
        $L = New-Letter -From 'ta' -To 'tb' -Subject 'from config'
        $S = Send-Mail $L
        Assert 'send hint carries the configured window'   ($S.out -match 'a query within 7s of delivery') $S.out
        $t0 = Get-Date
        $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
        $took = ((Get-Date) - $t0).TotalSeconds
        Assert 'otherwise config\system.json sets it'      ($took -ge 3 -and $took -lt 20 -and $r.out -match 'held back to the 7s mark') ('took ' + [int]$took + 's :: ' + $r.out)
    } finally { $env:AK_STATUS_SETTLE_SECONDS = '0' }

    Write-Host 'Y1 certified hand-over limit: every doorbell fails and nobody takes it - back with the sender at the limit'
    $cfgDir = Join-Path $Sandbox 'config'
    [System.IO.File]::WriteAllText((Join-Path $cfgDir 'system.json'), '{"status_settle_seconds": 0, "handover_deadline_seconds": 3}')
    $L = New-Letter -From 'ta' -To 'td' -Subject 'nobody home'            # td: exec that dies at launch
    $S = Send-Mail $L
    $st = Get-St $L.topic
    Assert 'every doorbell failed: the copy stays, retry queued' ($S.out -match 'DELIVERED .* -> td.*\[RETRY-QUEUED\]' -and [string]$st.notify_result -eq 'retry-queued' -and (Test-Path -LiteralPath (ChainPath 'td' $L.topic))) $S.out
    Assert 'send.ps1 prints the limit'            ($S.out -match 'Definite answer within \ds at the latest \(by \d\d:\d\d:\d\d\): td has taken') $S.out
    Assert 'the limit is on record'               ([string]$st.handover_deadline_at -ne '') ([string]$st.handover_deadline_at)
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
    Assert 'status: LIMIT line while the hand-over is undecided' ($r.out -match 'LIMIT (definite answer by|overdue)') $r.out
    Assert 'status: machine line carries the limit' ($r.out -match '\| limit=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d') $r.out
    Start-Sleep -Seconds 16                      # the chain-dispatch lock (15s) must expire before a second pass
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'core\route.ps1') -PostArgs @('-File', (ChainPath 'td' $L.topic))   # what the due sweep does
    Assert 'the due pass sends it back: RETURNED' ($r.code -eq 0 -and $r.out -match 'RETURNED .*hand-over limit reached') ($r.out + [string]$r.code)
    $st = Get-St $L.topic
    Assert 'record: returned, reason named, no limit left' ([string]$st.notify_result -eq 'returned' -and [string]$st.notify_reason -match 'hand-over limit reached' -and -not [string]$st.handover_deadline_at) ([string]$st.notify_result + ' / ' + [string]$st.notify_reason)
    Assert 'copy gone from the inbox'            (-not (Test-Path -LiteralPath (ChainPath 'td' $L.topic)))
    Assert 'master stamped RETURNED'             ((Get-SidecarValue (MasterPath 'ta' $L.id) 'status') -eq 'RETURNED') (Get-SidecarValue (MasterPath 'ta' $L.id) 'status')
    Assert 'master reason names the limit'       ((Get-SidecarValue (MasterPath 'ta' $L.id) 'reason') -match 'hand-over limit reached') (Get-SidecarValue (MasterPath 'ta' $L.id) 'reason')
    Assert 'sender gets a RETURNED notice'       ((SysMailsTo 'ta' ('RETURNED ' + $L.id)).Count -ge 1)
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L.topic)
    Assert 'status: returned, and no LIMIT line any more' ($r.out -match 'returned \[RETURNED\]' -and $r.out -notmatch 'LIMIT (definite answer|overdue)' -and $r.out -notmatch 'limit=') $r.out

    Write-Host 'Y2 limit reached while the recipient is alive: queued, not returned; its own pickup is PICKED-UP'
    $L2 = New-Letter -From 'ta' -To 'td' -Subject 'alive but busy elsewhere'
    $null = Send-Mail $L2
    $notesD = Join-Path (Join-Path $Sandbox 'mailboxes\td') 'notes'
    New-Item -ItemType Directory -Path $notesD -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $notesD 'y2.md'), 'thinking about something else')   # fresh activity = alive
    Start-Sleep -Seconds 16
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'core\route.ps1') -PostArgs @('-File', (ChainPath 'td' $L2.topic))
    Assert 'alive recipient at the limit: QUEUED-BUSY, no return' ($r.out -match 'QUEUED-BUSY' -and $r.out -notmatch 'RETURNED') ($r.out)
    $st = Get-St $L2.topic
    Assert 'record: queued-busy, copy kept'      ([string]$st.notify_result -eq 'queued-busy' -and [string]$st.state -eq 'pending' -and (Test-Path -LiteralPath (ChainPath 'td' $L2.topic))) ([string]$st.notify_result + ' / ' + [string]$st.state)
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L2.topic)
    Assert 'status: queued-busy is a definite answer (no LIMIT line)' ($r.out -match 'queued, recipient busy \[QUEUED-BUSY\]' -and $r.out -notmatch 'LIMIT (definite answer|overdue)' -and $r.out -notmatch 'limit=') $r.out
    $r = Invoke-Post -Script (Join-Path $ScriptsDir 'claim.ps1') -PostArgs @('-File', (ChainPath 'td' $L2.topic))
    $st = Get-St $L2.topic
    Assert 'the recipient fetches it itself: PICKED-UP on record' ([string]$st.notify_result -eq 'picked-up' -and [string]$st.notify_used -eq 'pull' -and [string]$st.state -eq 'processing' -and [string]$st.picked_at -ne '' -and -not [string]$st.handover_deadline_at) ([string]$st.notify_result + ' / ' + [string]$st.notify_used)
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L2.topic)
    Assert 'status: delivery line says who finally took it' ($r.out -match 'fetched by the recipient itself \[PICKED-UP\]') $r.out
    Remove-Item -LiteralPath (Join-Path $notesD 'y2.md') -Force -ErrorAction SilentlyContinue

    Write-Host 'Y3 a PULL-only card gets no limit; a doorbell that answers clears it'
    $L3 = New-Letter -From 'ta' -To 'te' -Subject 'pull only'             # te: wake TODO, no pull field
    $S = Send-Mail $L3
    $st = Get-St $L3.topic
    Assert 'PULL-only: no limit on record'       (-not [string]$st.handover_deadline_at -and [string]$st.notify_result -eq 'pull') ([string]$st.handover_deadline_at + ' / ' + [string]$st.notify_result)
    Assert 'send.ps1 says there is no limit'    ($S.out -match 'No limit: te is a PULL-only recipient') $S.out
    $r = Invoke-Post -Script $MS -PostArgs @('-Topic', $L3.topic)
    Assert 'status: no LIMIT line, no limit field' ($r.out -notmatch 'LIMIT (definite answer|overdue)' -and $r.out -notmatch 'limit=') $r.out
    $null = Invoke-Post -Script (Join-Path $ScriptsDir 'claim.ps1') -PostArgs @('-File', (ChainPath 'te' $L3.topic))
    Assert 'a PULL pickup is recorded as PICKED-UP too' ([string](Get-St $L3.topic).notify_result -eq 'picked-up') ([string](Get-St $L3.topic).notify_result)
    $L4 = New-Letter -From 'ta' -To 'tc' -Subject 'doorbell works'       # tc: exec that works
    $S = Send-Mail $L4
    $st = Get-St $L4.topic
    Assert 'doorbell answered: limit cleared'    ([string]$st.notify_result -eq 'dispatched' -and -not [string]$st.handover_deadline_at) ([string]$st.notify_result + ' / ' + [string]$st.handover_deadline_at)
    Assert 'a doorbell that answered needs no limit line (and is not called PULL-only)' ($S.out -notmatch 'Definite answer' -and $S.out -notmatch 'No limit') $S.out

    Write-Host 'Y4 the scan the watch loop runs every few seconds'
    # (no double quotes inside the child command: PowerShell strips them on the way to a native child)
    $cmdH = '$Root=''' + $Sandbox + '''; . ''' + (Join-Path $ScriptsDir 'core\common.ps1') + '''; ' +
            '$t = @(Get-PendingHandoverTurns); (Get-HandoverLimitSeconds); (Test-HandoverDue); $t.Count'
    $h = ''; try { $h = (& powershell -NoProfile -ExecutionPolicy Bypass -Command $cmdH 2>&1 | Out-String) } catch { $h = 'child error: ' + $_.Exception.Message }
    Assert 'nothing indefinite left, nothing due, limit from the sandbox config' ($h -match '3\s+False\s+0') ($h)
    $L5 = New-Letter -From 'ta' -To 'td' -Subject 'for the scan'
    $null = Send-Mail $L5                                                     # retry-queued, limit in 3s
    $p5 = Join-Path (Join-Path (Join-Path $Sandbox 'post') 'threads') ($L5.topic + '\status.json')
    $j5 = [System.IO.File]::ReadAllText($p5) | ConvertFrom-Json
    # the watch lead: a limit 20s away is already due (sweep now, verdict before
    # the limit), one 50s away is not; an overdue one is
    foreach ($cs in @(@(-60, 'True'), @(20, 'True'), @(50, 'False'))) {
        $j5.handover_deadline_at = (Get-Date).AddSeconds([int]$cs[0]).ToString('yyyy-MM-ddTHH:mm:sszzz')
        [System.IO.File]::WriteAllText($p5, ($j5 | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($true)))
        $cmdH = '$Root=''' + $Sandbox + '''; . ''' + (Join-Path $ScriptsDir 'core\common.ps1') + '''; (Test-HandoverDue); @(Get-PendingHandoverTurns).Count'
        $h = ''; try { $h = (& powershell -NoProfile -ExecutionPolicy Bypass -Command $cmdH 2>&1 | Out-String) } catch { $h = 'child error: ' + $_.Exception.Message }
        $hl = @(($h -split '\r?\n') | Where-Object { $_.Trim() })
        Assert ('watch lead: a limit ' + $cs[0] + 's from now -> due=' + $cs[1] + ', one turn') ($hl.Count -ge 2 -and $hl[0].Trim() -eq $cs[1] -and $hl[1].Trim() -eq '1') ($h)
    }
    $j5.handover_deadline_at = (Get-Date).AddSeconds(-60).ToString('yyyy-MM-ddTHH:mm:sszzz')   # overdue again
    [System.IO.File]::WriteAllText($p5, ($j5 | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($true)))
    $cmdH = '$Root=''' + $Sandbox + '''; . ''' + (Join-Path $ScriptsDir 'core\common.ps1') + '''; (Test-HandoverLimitDue -Path ''' + (ChainPath 'td' $L5.topic) + '''); (Test-HandoverLimitDue -Path ''' + (ChainPath 'tc' $L4.topic) + ''')'
    $h = ''; try { $h = (& powershell -NoProfile -ExecutionPolicy Bypass -Command $cmdH 2>&1 | Out-String) } catch { $h = 'child error: ' + $_.Exception.Message }
    $hl = @(($h -split '\r?\n') | Where-Object { $_.Trim() })
    Assert 'the copy itself: overdue one due, a dispatched one not' ($hl.Count -ge 2 -and $hl[0].Trim() -eq 'True' -and $hl[1].Trim() -eq 'False') ($h)

    Write-Host 'Y5 the daemon itself: the limit starts a sweep, the sweep passes the verdict'
    [System.IO.File]::WriteAllText((Join-Path $cfgDir 'system.json'), '{"status_settle_seconds": 0, "handover_deadline_seconds": 70, "audit_notify_minutes": 0}')
    $L6 = New-Letter -From 'ta' -To 'td' -Subject 'daemon please'
    $t0 = Get-Date
    $null = Send-Mail $L6                                                     # T+0: ring 1 fails, limit at T+70
    Start-Sleep -Seconds 16                                                   # arrival lock expires before the daemon starts
    $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
            (Join-Path $ScriptsDir 'core\watch.ps1'), '-Root', ('"' + $Sandbox + '"'), '-MaxSeconds', '110', '-IdleSeconds', '300', '-SweepSeconds', '300') `
            -WindowStyle Hidden -PassThru
    # verdict window: the loop triggers the sweep when 30s remain (T+40), route passes the verdict inside its 40s lead
    $deadlineY = (Get-Date).AddSeconds(75)
    $mstY = ''
    do { Start-Sleep -Seconds 2; $mstY = Get-SidecarValue (MasterPath 'ta' $L6.id) 'status' } while ($mstY -ne 'RETURNED' -and (Get-Date) -lt $deadlineY)
    $tookY = ((Get-Date) - $t0).TotalSeconds
    try { if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } } catch {}
    Assert 'the daemon returned it on its own, inside the promised limit' ($mstY -eq 'RETURNED' -and $tookY -ge 36 -and $tookY -le 72) ('status ' + $mstY + ' after ' + [int]$tookY + 's')
    Assert 'by the limit, not by the wake quota' ((Get-SidecarValue (MasterPath 'ta' $L6.id) 'reason') -match 'hand-over limit reached \(70s\)') ((Get-SidecarValue (MasterPath 'ta' $L6.id) 'reason'))
    Assert 'the daemon beat meanwhile'         (Test-Path -LiteralPath (Join-Path (Join-Path $Sandbox 'logs') 'watch.heartbeat'))
    # the journal names the chain copy (t-....chain), not the turn's message id
    $jrD = Join-Path (Join-Path (Join-Path $Sandbox 'logs') 'td') 'journal.log'
    $ringsL6 = 0
    if (Test-Path -LiteralPath $jrD) { $ringsL6 = @(Select-String -LiteralPath $jrD -Pattern ('exec notify failed for ' + [regex]::Escape($L6.topic) + '\.chain')).Count }
    Assert 'exactly two rings before the verdict' ($ringsL6 -eq 2) ('rings=' + $ringsL6)

    Write-Host 'Y6 one attempt shares a doorbell budget: a hanging chain cannot hold send.ps1 for minutes'
    [System.IO.File]::WriteAllText((Join-Path $cfgDir 'system.json'), '{"status_settle_seconds": 0, "handover_deadline_seconds": 60, "audit_notify_minutes": 0}')
    [System.IO.File]::WriteAllText((Join-Path $cfgDir 'smtp.json'), '{"host": "10.255.255.1", "port": 25, "from": "postmaster@agentskontakt.local"}')
    $L7 = New-Letter -From 'ta' -To 'tm' -Subject 'hanging chain'         # exec dies at once; webhook (6s) and smtp (~8s) time out
    $t7 = Get-Date
    $S = Send-Mail $L7
    $took7 = ((Get-Date) - $t7).TotalSeconds
    Assert 'the whole chain ends inside its 15s budget plus process overhead' ($S.out -match '\[RETRY-QUEUED\]' -and $took7 -ge 10 -and $took7 -le 22) ('took ' + [int]$took7 + 's :: ' + $S.out)
    Assert 'every channel is on record with its own failure' (([string](Get-St $L7.topic).notify_reason -match 'exec') -and ([string](Get-St $L7.topic).notify_reason -match 'webhook') -and ([string](Get-St $L7.topic).notify_reason -match 'mailto')) ([string](Get-St $L7.topic).notify_reason)
    # a smaller budget starves the last channel: it is not tried and says so, instead of overrunning
    [System.IO.File]::WriteAllText((Join-Path $cfgDir 'system.json'), '{"status_settle_seconds": 0, "handover_deadline_seconds": 60, "audit_notify_minutes": 0, "doorbell_budget_seconds": 5}')
    $L8 = New-Letter -From 'ta' -To 'tm' -Subject 'starved chain'
    $t8 = Get-Date
    $null = Send-Mail $L8
    $took8 = ((Get-Date) - $t8).TotalSeconds
    Assert 'a 5s budget stops the chain at about 5s' ($took8 -ge 4 -and $took8 -le 9) ('took ' + [int]$took8 + 's')
    Assert 'the channel that got nothing is recorded as budget exhausted' ([string](Get-St $L8.topic).notify_reason -match 'budget exhausted') ([string](Get-St $L8.topic).notify_reason)
    Remove-Item -LiteralPath (Join-Path $cfgDir 'smtp.json') -Force -ErrorAction SilentlyContinue

    Write-Host 'W3 nothing changed where no session is started'
    Assert 'PULL delivery leaves the topic pending' ((Get-St $T1).state -eq 'pending') ([string](Get-St $T1).state)
    Assert 'no wake record for a PULL recipient'   ($null -eq (Get-WakeRec 'tb' $T1))
} finally {
    if ($KeepSandbox) { Write-Host ('sandbox kept: ' + $Sandbox) }
    elseif (Test-Path -LiteralPath $Sandbox) { Remove-Item -LiteralPath $Sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ('notify/project test result: pass=' + $script:Pass + ' fail=' + $script:Fail)
if ($script:Fail -gt 0) { exit 1 }
exit 0
