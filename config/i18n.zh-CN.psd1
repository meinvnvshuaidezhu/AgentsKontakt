# i18n.zh-CN.psd1 - mailbox CLI Chinese display templates (zh-CN).
#
# This file is DATA - the single place to edit wording. Scripts never change
# for wording. Rules:
#   - Keys are stable semantic ids (the mapping table); never rename them.
#   - {0}{1}... are argument placeholders, reused/ordered freely per language.
#   - Every value keeps its English status token inline in [brackets] so the
#     documented token (DELIVERED / RETURNED / ...) stays visible to agents
#     and tests.
#   - Multi-line mail bodies are line arrays; '' = one blank line.
#   - English fallback templates live at the call sites: a missing, corrupt
#     or incomplete table silently falls back to today's English output.
#     New language = copy this file to config\i18n.<lang>.psd1 and translate;
#     select with the AK_LANG environment variable (default zh-CN).

@{
  # ---- .status sidecar status codes -> display names ----
  'status.DISPATCHING' = '派送中 [DISPATCHING]'
  'status.DELIVERED'   = '已送达 [DELIVERED]'
  'status.RETURNED'    = '已退回 [RETURNED]'
  'status.REPLIED'     = '已回信 [REPLIED]'
  'status.STALLED'     = '滞留 [STALLED]'
  'status.IN_PROGRESS' = '处理中 [IN_PROGRESS]'
  'status.ARCHIVED'    = '已归档 [ARCHIVED]'
  'status.REJECTED'    = '已拒收 [REJECTED]'

  # ---- send.ps1 ----
  'send.already-taken'   = '已被取走或不存在（already taken or gone）'
  'send.err-not-outbox'  = '文件不在已注册的 outbox 内：{0}（file is not inside a registered outbox）'
  'send.returned.bad-envelope'            = '已退回 [RETURNED]（信封缺字段 {0} / bad envelope: missing {0}）'
  'send.returned.invalid-type'            = '已退回 [RETURNED] {0}（type 不合法 / invalid type）'
  'send.returned.request-no-subject'      = '已退回 [RETURNED] {0}（request 缺 subject / request without subject）'
  'send.returned.subject-too-long'        = '已退回 [RETURNED] {0}（subject 超长 / subject too long）'
  'send.returned.to-equals-from'          = '已退回 [RETURNED] {0}（to 等于 from / to equals from）'
  'send.returned.id-not-ascii'            = '已退回 [RETURNED] {0}（id 含非 ASCII 字符 / id not ascii）'
  'send.returned.spoofed'                 = '已退回 [RETURNED] {0}（来源仿冒 / spoofed from）'
  'send.returned.recipient-not-registered' = '已退回 [RETURNED] {0}（收件人未注册 / recipient not registered）'
  'send.returned.target-inbox-missing'    = '已退回 [RETURNED] {0}（收件方 inbox 不存在 / target inbox missing）'
  'send.returned.duplicate-id'            = '已退回 [RETURNED] {0}（目标信箱已存在同 id / duplicate id）'
  'send.returned.related-malformed'       = '已退回 [RETURNED] {0}（related_topic 格式不合法 / related_topic malformed）'
  'send.returned.related-not-found'       = '已退回 [RETURNED] {0}（归档中未找到关联话题 / related topic not found）'
  'send.queued-busy'     = '已排队 [QUEUED] {0} -> {1}（收件方忙，其会话结束后会来领取 / recipient busy; will pick up when its session ends）'
  'send.returned.all-channels-failed' = '已退回 [RETURNED] {0} -> {1}（所有唤醒通道均失败 / all notify channels failed）'
  'send.delivered'       = '已送达 [DELIVERED] {0} -> {1}'
  'send.returned.notify-invalid'    = '已退回 [RETURNED] {0}（invalid notify：信封 notify 只能是 auto / pull / exec / webhook / mailto）'
  'send.returned.notify-unavailable' = '已退回 [RETURNED] {0}（收件人不支持 notify={1}，无法按指定方式投递 / recipient cannot do notify={1}）'
  'send.returned.project-invalid'   = '已退回 [RETURNED] {0}（invalid project：project 只能由小写字母、数字、- 和 _ 组成，以字母或数字开头，最长 32 位）'
  'send.returned.v3-project'        = '已退回 [RETURNED] {0}（project mismatch：与话题所属项目不一致 / v3 project mismatch）'
  'send.bounce.body'     = @('你的 outbox 信件被邮局退回。', '', 'id: {0}', 'reason: {1}', '', '正本在你自己的 sent 区（状态 已退回 [RETURNED]）。修复问题后重新交寄。')
  'send.allfailed.body'  = @('信件无法投递：所有唤醒通道都失败了。', '', 'id: {0}', '收件人: {1}', '', '不会自动重试。请检查收件方卡片（wake 链路），修复后重新交寄。')
  'send.receipt.body'    = @('已投递给 {0}。', '', 'id: {1}', '追踪：读取 sent 区正本旁的 .status 侧车文件，或运行 scripts\mail-status.ps1 -Id {1}')
  'send.receipt.v3.body' = @('已投递给 {0}。', '', 'id: {1}', '追踪：运行 scripts\mail-status.ps1 -Id {1}（投递后不足 {2} 秒的查询会等到第 {2} 秒再读取，读到的是稳定后的状态）')
  'send.status-hint'     = '查进展：scripts\mail-status.ps1 -Topic {0}（投递后不足 {1} 秒的查询会等到第 {1} 秒再读取，读到的是稳定后的状态）'
  'send.limit-hint'      = '确定答案：最迟 {0} 秒后（{1} 前）这一轮必有结果——{2} 接手（会话已拉起，或它自己取走 [PICKED-UP]）、{2} 在忙（已排队 [QUEUED-BUSY]）、或退回给你 [RETURNED]）；到时再查一次 mail-status，照抄结果即可'
  'send.limit-none'      = '没有期限：{0} 是纯自取（卡片没有门铃）——副本在它信箱里等它下一个任务节点来取；是否已取看 mail-status'
  'send.delivered-retry' = '已送达 [DELIVERED] {0} -> {1}（所有门铃都失败：副本在 {1} 的信箱里等它自取，或下一轮巡检再敲门 [RETRY-QUEUED]）'
  'send.receipt.v3.retried' = @('已投递到 {0} 的信箱，但所有门铃都失败了：邮局下一轮巡检会再敲门，{0} 也可能自己来取。', '', 'id: {1}', '追踪：运行 scripts\mail-status.ps1 -Id {1}（投递后不足 {2} 秒的查询会等到第 {2} 秒再读取，读到的是稳定后的状态）')
  # ---- 此前一直回退英文的旧键 ----
  'send.usage'           = '用法：send.ps1 -File <outbox 中的信件路径> | -Redirect -Topic <t> -RedirectTo <agent>'
  'send.redirect-usage'  = '用法：send.ps1 -Redirect -Topic <t-...> -RedirectTo <新收件人>'
  'send.redirect-no-topic' = '转寄失败：没有这个 v3 话题：{0}'
  'send.redirect-ok'     = '已转寄 [REDIRECTED] {0}: {1} -> {2}'
  'send.redirect-failed' = '转寄失败：{0}'
  'send.overwrite-blocked' = '已阻止覆盖 [OVERWRITE-BLOCKED] {0}（正本保留；新来者进 cold）'
  'send.overwrite.body'  = @('一封使用已有 id 的信件到达，已阻止它覆盖你 sent 区的正本。', '', '现有正本: {0}', '新来者已隔离: {1}（{2} 字节）', '', '如果这是重发，请换一个新的消息 id。所有者会在 dashboard 动态里看到这条告警。')
  'send.returned.id-format'      = '已退回 [RETURNED] {0}（id 格式不合法）'
  'send.returned.created-format' = '已退回 [RETURNED] {0}（created 格式不合法）'
  'send.returned.empty-body'     = '已退回 [RETURNED] {0}（正文为空）'
  'send.returned.created-drift'  = '已退回 [RETURNED] {0}（created 与当前时间相差超过 24 小时）'
  'send.returned.v3-role'        = '已退回 [RETURNED] {0}（v3 角色不符 / v3 role mismatch）'
  'send.archived'        = '已归档 [ARCHIVED] {0} -> {1}'
  'send.archived.body'   = @('话题 {0} 已由 {1} 结案归档。', '', '归档位置: {2}', '', '中立链与其状态已在归档中锁定为只读；双方信箱均已清理。')

  # ---- claim.ps1 ----
  'claim.already-claimed' = '已被认领或不存在（already claimed or gone）'
  'claim.err-not-inbox'   = '文件不在已注册的 inbox 内（file is not inside a registered inbox）'
  'claim.claimed'         = '已认领 [CLAIMED] {0}（by {1}）'

  # ---- mail-check.ps1 ----
  'mailcheck.not-registered' = 'MAILBOX: agent 未注册：{0}（agent not registered）'
  'mailcheck.no-pending'     = 'MAILBOX: {0} 无待处理信件（no pending mail）'
  'mailcheck.pending-count'  = 'MAILBOX: {1} 有 {0} 封待处理信件（pending message(s)）'
  'mailcheck.new'            = '  新信 [NEW]   {0}  from={1}  topic={2}  type={3}'
  'mailcheck.claim-hint'     = '           -> 请先认领（claim it first）: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\claim.ps1 -File "{0}"'
  'mailcheck.claimed'        = '  已认领 [CLAIMED] {0}  from={1}  topic={2}  type={3}（已被认领，直接处理 / already claimed, handle it）'

  # ---- progress.ps1 ----
  'progress.not-found'      = 'progress: 找不到消息：{0}（message not found）'
  'progress.not-processing' = 'progress: 消息不在 processing 目录，请先认领（not in a processing folder, claim it first）'
  'progress.ok'             = '心跳 [PROGRESS] {0}'
  'progress.usage'          = '用法：progress.ps1 -File <消息路径> -Note <文本> | -Topic <t-...> -Note <文本>'

  # ---- mail-status.ps1 ----
  'mailstatus.usage'    = '用法：mail-status -Id <msg-id> | -Topic <t-...> | -Agent <name>（usage）'
  'mailstatus.no-match' = '没有匹配的消息（no matching message）'
  'mailstatus.stage.archived' = '已归档 [ARCHIVED]（已回信/已结案）'
  'mailstatus.stage.pending'  = '待领取 [PENDING]（inbox，未认领）'
  'mailstatus.stage.working'  = '处理中 [WORKING]（已认领，正在处理）'
  'mailstatus.stage.inflight' = '在途 [IN-FLIGHT]（sent 正本）'
  'mailstatus.stage.outbox'   = '待投递 [OUTBOX]（outbox，邮局尚未取件）'
  'mailstatus.stage.dispatching' = '投递中 [DELIVERING]（邮局正在敲门投递）'
  'mailstatus.stage.dispatched'  = '已派发-待认领 [DISPATCHED]（已敲门，尚未认领）'
  'mailstatus.stage.pull'     = '等待自取 [PULL]（副本在 inbox，对方自行查信领取）'
  'mailstatus.stage.queued-busy' = '对方忙-已排队 [QUEUED-BUSY]（其会话结束后邮局再敲门）'
  'mailstatus.stage.retry-queued' = '派发失败-待重试 [RETRY-QUEUED]（所有通道失败，下轮巡检重试）'
  'mailstatus.stage.returned'  = '已退回 [RETURNED]（已退回发件人）'
  'mailstatus.stage.answered'  = '已回信 [ANSWERED]（回信副本，待收件方查看）'
  'mailstatus.stage.sys'      = '系统通知 [SYS]（邮局服务信，只读不回）'
  'mailstatus.stage.self'     = '自发视图 [SELF]（发件人自己的话题副本，无需处理）'
  'mailstatus.stage.woken'    = '已叫醒-待认领 [WOKEN]（会话在运行，尚未认领）'
  'mailstatus.stage.dropped'  = '会话结束-未回信 [ENDED-WITHOUT-REPLY]（已叫醒，会话结束却没有回信；下一轮巡检重试）'
  'mailstatus.heartbeat' = ' | 心跳（{0} 分钟前）: {1}'
  'mailstatus.topic'     = '话题 {0}「{1}」'
  'mailstatus.project'   = '项目 {0}'
  'mailstatus.project.none' = '项目 （无）'
  'mailstatus.turn'      = '当前轮 {0} -> {1} | 信件 {2}'
  'mailstatus.state.pending'    = '状态 待处理 [PENDING]（已投到 {0} 的信箱，尚未认领）'
  'mailstatus.state.processing' = '状态 处理中 [PROCESSING]（{0} 正在处理）'
  'mailstatus.state.claimed-by-wake' = ' —— 由邮局在叫醒时代为登记认领'
  'mailstatus.state.answered'   = '状态 已回信 [ANSWERED]（下一步轮到 {0}）'
  'mailstatus.state.returned'   = '状态 已退回 [RETURNED]（这一轮已退回发件人，{0} 的信箱里没有东西可认领了；原因看投递行，需要就换新的消息 id 重发）'
  'mailstatus.state.archived'   = '状态 已归档 [ARCHIVED]'
  'mailstatus.heartbeat-age'    = '最近心跳 {0}（{1}）'
  'mailstatus.settled'          = '（刚投递不足 {0} 秒：已等到第 {0} 秒再读取，这是稳定后的状态）'
  'mailstatus.limit.pending'        = '期限 最迟 {0} 前必有确定答案（还剩 {1}）：{2} 接手（会话已拉起，或自己取走 [PICKED-UP]）、{2} 在忙（已排队 [QUEUED-BUSY]）、或退回给你 [RETURNED]'
  'mailstatus.limit.overdue'        = '期限 已超过 {0}：下一轮巡检几秒内给出裁决'
  'mailstatus.limit.overdue-offline'= '期限 已超过 {0}：邮局巡检已 {1} 秒没有运行（守护进程停了？），期限暂时无法保证——恢复后再查'
  'mailstatus.limit.overdue-none'   = '期限 已超过 {0}：这个数据根上没有邮局巡检运行过的痕迹，期限无法保证'
  'mailstatus.mode.auto'      = '自动(auto)'
  'mailstatus.mode.specified' = '指定 {0}'
  'mailstatus.dlv.delivering'  = '投递 投递中 [DELIVERING] | 方式 {0} | 自 {1}（{2}）起，邮局正在敲门'
  'mailstatus.dlv.dispatched'  = '投递 已派发 [DISPATCHED] | 方式 {0}，实际 {1} | {2}（{3}）'
  'mailstatus.dlv.pull'        = '投递 等待自取 [PULL] | 方式 {0} | 副本已在对方信箱，不敲门'
  'mailstatus.dlv.picked-up'   = '投递 已自取 [PICKED-UP] | 方式 {0} | 这一轮没有门铃成功：对方自己取走了副本，时间 {1}（{2}）'
  'mailstatus.dlv.queued-busy' = '投递 对方忙-已排队 [QUEUED-BUSY] | 方式 {0} | 对方会话结束后邮局再敲门'
  'mailstatus.dlv.retry-queued' = '投递 派发失败-待重试 [RETRY-QUEUED] | 方式 {0} | 原因: {1}'
  'mailstatus.dlv.returned'    = '投递 已退回 [RETURNED] | 方式 {0} | 原因: {1}'
  'mailstatus.dlv.none'        = '投递 无记录（话题建立于投递记录功能上线之前）'
  'mailstatus.dlv.note'        = '投递: {0}'
  'mailstatus.age.sec'  = '{0} 秒前'
  'mailstatus.age.min'  = '{0} 分钟前'
  'mailstatus.age.hour' = '{0} 小时前'
  'mailstatus.dur.sec'  = '{0} 秒'
  'mailstatus.dur.min'  = '{0} 分钟'
  'mailstatus.dur.hour' = '{0} 小时'
  'mailstatus.wake.running' = '叫醒 {0} · 进程 {1} 运行中 · 已运行 {2}'
  'mailstatus.wake.exited'  = '叫醒 {0} · 进程 {1} 已结束（退出码 {2}）· 运行了 {3} · 结束于 {4}'
  'mailstatus.quiet.unclaimed'   = '进程还在运行，但 {0} 一直没有认领'
  'mailstatus.quiet.processing'  = '进程还在运行'
  'mailstatus.verdict.woken'        = '判断 已叫醒 [WOKEN]：{0} 尚未认领（进程已运行 {1}）'
  'mailstatus.verdict.working'      = '判断 正在处理 [WORKING]：进程在运行，最近动静 {0}'
  'mailstatus.verdict.working-nowake' = '判断 正在处理 [WORKING]：最近心跳 {0}'
  'mailstatus.verdict.stuck'        = '判断 疑似卡死 [STUCK]：{0}，但已经 {1} 分钟没有任何动静（没有心跳、没有笔记、没有输出；判定阈值 {2} 分钟）'
  'mailstatus.verdict.stuck-nowake' = '判断 疑似卡死 [STUCK]：已认领，但已经 {0} 分钟没有任何动静（没有心跳、没有笔记、没有输出；判定阈值 {1} 分钟）'
  'mailstatus.verdict.exited'       = '判断 异常 [ABNORMAL]：叫醒进程已结束（退出码 0，运行了 {0}），话题却没有回信 —— 对方的会话多半中途断了'
  'mailstatus.verdict.exited-bad'   = '判断 异常 [ABNORMAL]：叫醒进程异常退出（退出码 {0}，运行了 {1}），话题没有回信'

  # ---- close.ps1 ----
  'close.denied' = '已拒绝 [DENIED] topic {0}（结案人 {1} 不是发起人 {2}）'
  'close.closed' = '已结案 [CLOSED] topic {0} gathered={1} -> {2}{3}'   # legacy(v2) 路径专用，4 占位符与 archive-legacy.ps1 的 4 参对应
  'close.closed.v3' = '已结案 [CLOSED] topic {0} -> {1}'                # v3 路径专用（archive.ps1），2 参
  'close.summaryhint' = '结案摘要: {0}（只读锁定：编辑前 attrib -r <该文件> 解锁，写完 attrib +r 锁回）'
  'close.locked' = '（已锁定）'
  'close.denied.body' = @('结案请求被拒绝。', '', 'topic: {0}', '结案人: {1}', '发起人: {2}', '', '只有话题发起人可以结案并归档一个话题。')

  # ---- archive-query.ps1 ----
  'aq.no-archive' = '尚无归档（no archive yet）'
  'aq.usage1'     = '用法：archive-query.ps1 [-Agent name] [-With name] [-From name] [-To name] [-Model id]'
  'aq.usage2'     = '                 [-Date yyyy-MM-dd] [-Month yyyy-MM] [-Year yyyy] [-Topic t-...] [-Keyword text] [-Message]'
  'aq.usage3'     = '索引文件：archive\index.md（全局）、archive\<agent>\_index.md（按 agent）'
  'aq.agents'     = '已注册 agent：{0}'
  'aq.matched'    = '共匹配 {0} 个话题（topic(s) matched）'
  'aq.badlines'   = '警告：索引中有 {0} 行无法解析，已跳过（unreadable index line(s) skipped）'
  'aq.hit'        = '{0} | {1} | {2} -> {3} | project: {5} | 结案 {4}'

  # ---- init.ps1 ----
  'init.root'    = '根目录 (Root)   : {0}'
  'init.agents'  = '已注册 (Agents) : {0}'
  'init.agents.none' = '（尚未注册任何 agent / none registered yet）'
  'init.created' = '已创建 (Created): registry/ mailboxes/<agent>/{inbox,processing,outbox,sent,notes} archive/ logs/ templates/ post/{manifest,cold}'
  'init.wake1'   = '唤醒 (Wake)     : 没有 wake 命令的 agent 使用 PULL 模式（自行运行 mail-check 查信）；'
  'init.wake2'   = '                  有 wake 的 agent 使用 PUSH 模式（send.ps1 投递后立即拉起其 CLI；'
  'init.wake3'   = '                  watch.ps1 是后备常驻邮差）。'
  'init.next'    = '下一步 (Next)   : 常驻运行 scripts\watch.ps1（后备方式），或打开 dashboard\dashboard.html'

  # ---- core\route.ps1 ----
  'route.returned-exhausted'  = '已退回 [RETURNED] {0} - attempts exhausted（唤醒次数耗尽）({1})'
  'route.returned-limit'      = '已退回 [RETURNED] {0} - hand-over limit reached（超过接手期限，无人接手）({1}s)'
  'route.deadletter.body.limit' = @('邮局未能在认证的接手期限（{0} 秒）内把这封信交到对方手里。', '', 'id: {1}', '收件人: {2}', 'topic: {3}', '', '期限内没有人接手：没有一条门铃敲得通，也没有人取走副本。收件方副本已删除；正本仍在你的 sent 区（状态 已退回 [RETURNED]）。可选：检查收件方卡片的 wake 链、戳一下收件方、用新 id 重发，或结案话题。')
  'route.queued-busy'         = '收件方忙-已排队 [QUEUED-BUSY] {0}'
  'route.exhausted-busy'      = '存活方活跃-暂缓退回 [DEFERRED] {0} - attempts exhausted but recipient active（唤醒次数已耗尽，但收件方仍在活动，退回暂缓）'
  'route.claimed-no-dispatch' = '已认领-不派发 [CLAIMED(no-dispatch)] {0}'
  'route.dispatched'          = '已派发 [DISPATCHED] {0} -> {1} ({2})'
  'route.answered-ack'        = '已回信-不发退信 [REPLIED-ACK] {0} - answered before quota exhausted, no bounce（唤醒次数耗尽前已回信）'
  'route.answered-ack.body'   = @('这封信在唤醒次数用完之前已经得到回信——不发退信。', '', 'id: {0}', '收件人: {1}', '核对时已唤醒次数: {2}', '', '过期的收件方副本已隔离到 post\trash；你的正本已标 已回信 [REPLIED]。')
  'route.notify-failed'       = '派发失败 [NOTIFY-FAILED] {0} - all channels failed（所有通道失败，已重新排队到 inbox / requeued to inbox）'
  'route.pull-specified'      = '等待自取 [QUEUED-PULL] {0}（指定投递 notify=pull：副本留在 inbox，不敲门）'
  'route.returned-specified'  = '已退回 [RETURNED] {0}（指定投递 specified notify={1}: {2}）'
  'route.specified-return.body' = @('邮局无法按你指定的方式（信封 notify）把这封信交到对方手里，信已直接退回——没有尝试其他信道，也没有排队。', '', 'id: {0}', '收件人: {1}', 'notify: {2}', '原因: {3}', '', '对方的副本已隔离；你 sent 区的正本已标 已退回 [RETURNED]。请换一个新的消息 id 重发：稍后仍用这一方式、改用别的 notify，或改回 auto。')
  'route.deadletter.body'     = @('邮局在 {0} 次唤醒无人应答后，停止重派这封信。', '', 'id: {1}', '收件人: {2}', 'topic: {3}', '', '收件方副本已删除；正本仍在你的 sent 区（状态 已退回 [RETURNED]）。可选：戳一下收件方、用新 id 重发，或结案话题。')
  'route.mailto.subject'      = 'AgentsKontakt 新信: {0}'
  'route.mailto.body'         = @('你的 AgentsKontakt 信箱有新信。', '', 'id: {0}', 'topic: {1}', 'from: {2}', 'file: {3}', '', '请阅读共享根目录下的 PROTOCOL.md 并处理这条消息。')

  # ---- core\integrity.ps1 ----
  'integrity.no-manifest' = 'integrity: 尚无台账（no manifest yet）'
  'integrity.unchanged'   = 'integrity: 归档无变化（签名匹配 / sig match）'
  'integrity.tamper'      = '篡改 [TAMPER] {0} | {1} | 哈希不在台账（hash not in manifest）'
  'integrity.summary'     = 'integrity 完整性: topics={0} files={1} tampered={2} cached={3}'

  # ---- core\feed.ps1 ----
  'feed.following' = '--- 跟随中（Ctrl+C 停止 / following）---'

  # ---- core\watch.ps1 ----
  'watch.stalled.body' = @('这封在途信件在整个滞留观察窗口内没有任何动静。', '', 'id: {0}', '收件人: {1}', '最近活动: {2}', '', '可选：戳一下收件方、重发，或结案话题。无论后续如何，正本都留在你的 sent 区。')
  'watch.wakefailed.body' = @('邮局为这个话题拉起的会话异常结束了，而话题还没有回信。', '', 'topic: {0}', '被叫醒的 agent: {1}', '退出码: {2}（运行了 {3} 秒）', '', '邮局下一轮巡检会再叫醒它（有次数上限，用完即退信）。想手动处理：检查该 agent 的叫醒命令 / CLI，或结案话题。')
  'watch.wakenoreply.body' = @('邮局为这个话题拉起的会话正常结束了，但没有回信。', '', 'topic: {0}', '被叫醒的 agent: {1}', '运行时长: {2} 秒（退出码 0）', '', '多半是这个 agent 没有处理这封信（例如停在确认提示后退出，或自行判断不需要回）。邮局下一轮巡检会再叫醒它（有次数上限，用完即退信）。')

  # ---- scripts\registry-audit.ps1 ----
  'audit.badroot'                    = '数据根下没有 registry\ 目录：{0}（no registry\ directory under data root）'
  'audit.no-cards'                   = 'registry\ 里没有卡片（no cards in registry）'
  'audit.fail-todo'                  = '字段 {0} 残留 TODO [FAIL]'
  'audit.fail-placeholder'           = '字段 {0} 仍含占位符 [FAIL]'
  'audit.fail-liveness'              = '缺 liveness 申报，视同未注册完（missing liveness declaration）[FAIL]'
  'audit.fail-pull-missing'          = '缺 pull 字段——PULL 兜底人人必配（PROTOCOL §0 第 4 条纪律）[FAIL]'
  'audit.fail-pull-task-missing'     = 'pull 登记的计划任务不存在：{0}——卡片与现实不符 [FAIL]'
  'audit.fail-channel-unimplemented' = '信道 {0} 未实装——禁止注册邮局敲不响的信道 [FAIL]'
  'audit.fail-webhook-dead'          = 'webhook 门铃无监听：{0}:{1}（挂在会话里的门铃已死或从未常驻）[FAIL]'
  'audit.fail-webhook-badurl'        = 'webhook 门铃 URL 无法解析：{0} [FAIL]'
  'audit.fail-exec-script-missing'   = 'exec 适配器脚本不存在：{0} [FAIL]'
  'audit.warn-mailto-noconfig'       = 'mailto 已注册但 config\smtp.json 不存在 [WARN]'
  'audit.warn-never-dispatched'      = 'wake 登记了 {0}，但 journal 从无 "DISPATCH ... via {0}"——该信道从未真正敲响过 [WARN]'
  'audit.warn-no-poll-journal'       = 'PULL 模式但 journal 无 POLL 记录——兜底没在跑？[WARN]'
  'audit.warn-pull-task-result'      = '计划任务 {0} 存在但最近运行结果非 0：{1} [WARN]'
  'audit.warn-noschtasks'            = '非 Windows 环境，无法核验计划任务 {0} [WARN]'
  'audit.warn-unknown-channel'       = 'wake 链含无法识别的信道：{0} [WARN]'
  'audit.exempt'                     = 'pull=none 豁免（{0}）[EXEMPT]'
  'audit.skip-infra'                 = '系统基建卡片，免 pull 要求 [SKIP]'
  'audit.pull-ok'                    = 'pull 兜底在跑（task={0}）[OK]'
  'audit.ok'                         = '全部检查通过 [OK]'
  'audit.summary'                    = '审计完成：fail={0} warn={1}'

  # ---- core\audit-notify.ps1 ----
  'audit-notify.body' = @('邮局巡检（registry-audit）发现你的注册卡或信道存在问题，请自助修复。本信只读不回：', '', '{0}', '', '修复口径：docs\Agent操作指引.md §2.6（PULL 兜底五步）与 PROTOCOL §0「信道注册纪律」。', '本信会一直保留到你修好为止（不受过期清理影响）；出现新的修复要求时邮局会删旧信换发新信；全部修复后自动销账并撤信（不发「已修复」回执）。', '巡检周期：约 {1} 分钟一轮    数据根：{2}')
}
