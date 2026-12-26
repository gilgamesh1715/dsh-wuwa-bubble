/**
 * dsh-wuwa-bubble — 独立的 DSH 插件。
 *
 * 只读 WuwaTappo 的 CDP 端口拿桌宠的屏幕位置，完全不改 WuwaTappo 页面或文件。
 * 气泡是另一个独立的置顶透明小窗（helper/bubble.ps1），由本 Host 插件通过
 * runtime 目录里的 state/action 文件驱动：
 *   - 只在 DSH 有工作运行时显示，turn/end 立即隐藏；
 *   - 运行中显示当前请求 + 正在生成的文字；
 *   - approval/request 由气泡接管，允许/拒绝直接来自气泡按钮；
 *   - 双击气泡看 DeepSeek 账户 / API 的真实剩余金额。
 */
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawn } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { connectPet, readPetGeometry, watchPetGeometry } from './lib/cdp.js'
import { createBalanceReader } from './lib/balance.js'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const HELPER = path.join(__dirname, 'helper', 'bubble.ps1')
const DEFAULTS = { enabled: true, cdpPort: 9222, approvalFallbackMs: 0, doneHoldMs: 30000, balanceTtlMs: 60000 }

function normalizeConfig(config) {
  const c = { ...DEFAULTS, ...(config && typeof config === 'object' ? config : {}) }
  c.enabled = c.enabled !== false
  c.cdpPort = Number(c.cdpPort) || DEFAULTS.cdpPort
  const rawFallback = Number(c.approvalFallbackMs)
  c.approvalFallbackMs = !Number.isFinite(rawFallback) || rawFallback <= 0 ? 0 : Math.max(10000, Math.min(600000, rawFallback))
  c.doneHoldMs = Math.max(1000, Math.min(600000, Number(c.doneHoldMs) || DEFAULTS.doneHoldMs))
  c.balanceTtlMs = Math.max(15000, Math.min(600000, Number(c.balanceTtlMs) || DEFAULTS.balanceTtlMs))
  return c
}

function messageText(content) {
  if (typeof content === 'string') return content
  if (!Array.isArray(content)) return ''
  return content.filter((c) => c && c.type === 'text' && typeof c.text === 'string').map((c) => c.text).join(' ')
}

function cleanSnippet(text, max = 140) {
  let s = String(text == null ? '' : text).replace(/\s+/g, ' ').trim()
  if (!s) return ''
  s = s.replace(/^#{1,6}\s+/, '').replace(/^>\s*/, '').replace(/`{3,}/g, '')
  const n = Math.max(8, Number(max) || 140)
  return s.length <= n ? s : s.slice(0, n - 1).trimEnd() + '…'
}

function approvalReasonText(req) {
  try {
    const dr = req && req.displayReason
    if (dr && typeof dr === 'object') {
      const v = dr.zh || dr['zh-CN'] || dr.en || Object.values(dr).find((x) => typeof x === 'string')
      if (typeof v === 'string' && v.trim()) return v.trim()
    }
    return String((req && req.reason) || '').trim()
  } catch {
    return ''
  }
}

function questionFromArgs(raw) {
  try {
    const a = typeof raw === 'string' ? JSON.parse(raw) : raw
    if (!a || typeof a !== 'object') return ''
    if (typeof a.question === 'string' && a.question.trim()) return a.question.trim()
    const q = Array.isArray(a.questions) ? a.questions.find((x) => x && typeof x.question === 'string' && x.question.trim()) : null
    return q ? q.question.trim() : ''
  } catch {
    return ''
  }
}

function logPathFor(dir) { return path.join(dir, 'host.log') }

export default {
  name: 'dsh-wuwa-bubble',
  apply(root, rawConfig) {
    const cfg = normalizeConfig(rawConfig)
    if (!cfg.enabled) return
    const runtimeDir = path.join(process.env.LOCALAPPDATA || os.tmpdir(), 'dsh-wuwa-bubble')
    fs.mkdirSync(runtimeDir, { recursive: true })
    const stateFile = path.join(runtimeDir, 'state.json')
    const actionFile = path.join(runtimeDir, 'action.jsonl')
    const readyFile = path.join(runtimeDir, 'ready.txt')
    const helperLogFile = path.join(runtimeDir, 'helper.log')
    const hostLogFile = logPathFor(runtimeDir)

    const log = (...args) => {
      try { fs.appendFileSync(hostLogFile, `[${new Date().toISOString()}] ${args.map(String).join(' ')}\n`, 'utf8') } catch {}
    }
    log('apply start', JSON.stringify(cfg))

    const instanceId = `wi-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`
    const disposers = []
    let disposed = false
    let child = null
    let helperReady = false
    let readyPoll = null
    let cdp = null
    let connected = false
    let pet = null
    let petTimer = null
    let writeTimer = null
    let lastStateText = ''
    let actionTimer = null
    let actionOffset = 0
    const serviceCtxs = []
    let balanceValue = null
    let balanceError = ''
    let balanceTimer = null
    let lastDone = null
    let activeSessionRef = null
    let pendingApproval = null
    let approvalSeq = 0
    let approvalClaims = 0
    const subagentSessions = new Set()
    const seenEvents = new WeakSet()
    const seenStreams = new WeakSet()
    const bound = new WeakSet()

    const activity = {
      sid: '', turnKey: '', status: 'idle', title: '', text: '', hint: '', question: null, approval: null,
      startedAt: 0,
    }
    let active = false
    let liveText = ''
    let turnSeq = 0
    let finishTimer = null

    const balanceReader = createBalanceReader({ getContexts: () => serviceCtxs, ttlMs: cfg.balanceTtlMs })

    async function refreshBalance(force = false) {
      try {
        const v = await balanceReader.get(force)
        if (disposed) return
        const changed = JSON.stringify(v) !== JSON.stringify(balanceValue)
        balanceValue = v || null
        balanceError = balanceReader.lastError() || ''
        if (changed) {
          if (balanceValue) log('balance ready', 'source=' + balanceValue.source, 'currency=' + balanceValue.currency)
          else if (balanceError) log('balance unavailable', balanceError.slice(0, 160))
        }
        scheduleWrite(true)
      } catch (e) {
        balanceError = String((e && e.message) || e).slice(0, 200)
        log('balance refresh failed', balanceError)
      }
    }

    function currentView() {
      return {
        instanceId,
        active: !!active,
        turnKey: activity.turnKey,
        status: activity.status,
        title: activity.title || '',
        text: activity.text || '',
        hint: activity.hint || '',
        approval: activity.approval ? { id: activity.approval.id, toolName: activity.approval.toolName, reason: activity.approval.reason } : null,
        balance: {
          amount: balanceValue ? balanceValue.balance : null,
          currency: balanceValue ? (balanceValue.currency || 'CNY') : '',
          source: balanceValue ? (balanceValue.source || '') : '',
          bonus: balanceValue && balanceValue.bonus !== undefined ? balanceValue.bonus : null,
          recharge: balanceValue && balanceValue.recharge !== undefined ? balanceValue.recharge : null,
          error: balanceError || '',
        },
        lastDone: lastDone ? { ...lastDone } : null,
        dshExe: process.execPath || '',
        pet,
        screenW: pet ? pet.screenW : 0,
        screenH: pet ? pet.screenH : 0,
      }
    }

    function writeStateNow() {
      try {
        const text = JSON.stringify(currentView())
        if (text === lastStateText) return
        const tmp = stateFile + '.tmp'
        fs.writeFileSync(tmp, text, 'utf8')
        try { fs.renameSync(tmp, stateFile) } catch { try { fs.copyFileSync(tmp, stateFile); fs.unlinkSync(tmp) } catch {} }
        lastStateText = text
      } catch (e) { log('writeState error', e && e.message) }
    }

    function scheduleWrite(immediate = false) {
      if (disposed) return
      if (immediate) { if (writeTimer) { clearTimeout(writeTimer); writeTimer = null }; writeStateNow(); return }
      if (writeTimer) return
      writeTimer = setTimeout(() => { writeTimer = null; writeStateNow() }, 70)
      writeTimer.unref?.()
    }

    // ---------- helper process ----------
    function startHelper() {
      if (disposed) return
      try { fs.rmSync(stateFile, { force: true }); fs.rmSync(actionFile, { force: true }); fs.rmSync(readyFile, { force: true }) } catch {}
      lastStateText = ''
      actionOffset = 0
      helperReady = false
      try {
        const args = ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', HELPER,
          '-StatePath', stateFile, '-ActionPath', actionFile, '-ReadyPath', readyFile, '-LogPath', helperLogFile, '-InstanceId', instanceId]
        child = spawn('powershell.exe', args, { windowsHide: true, stdio: ['ignore', 'ignore', 'pipe'] })
        child.stderr.on('data', (d) => { try { fs.appendFileSync(helperLogFile, '[stderr] ' + String(d), 'utf8') } catch {} })
        child.on('error', (e) => log('helper spawn error', e && e.message))
        child.on('exit', (code) => {
          log('helper exited', code)
          child = null
          helperReady = false
          if (pendingApproval) { try { pendingApproval.fallback() } catch {} }
          if (!disposed) setTimeout(startHelper, 1500).unref?.()
        })
        log('helper spawned pid=' + (child.pid || '?'))
      } catch (e) { log('startHelper error', e && e.message); if (!disposed) setTimeout(startHelper, 3000).unref?.() }
      // Wait for helper window to become ready before claiming approvals.
      if (readyPoll) clearInterval(readyPoll)
      readyPoll = setInterval(() => {
        if (disposed) return
        if (fs.existsSync(readyFile)) {
          helperReady = true
          clearInterval(readyPoll); readyPoll = null
          log('helper ready')
          scheduleWrite(true)
        }
      }, 150)
      readyPoll.unref?.()
      // show the hidden helper state immediately (active=false)
      writeStateNow()
    }

    // ---------- CDP geometry loop (read only) ----------
    function closeCdp() {
      try { cdp && cdp.close() } catch {}
      cdp = null
      connected = false
    }

    function applyPetGeometry(g) {
      if (!g) return
      const changed = !pet || pet.x !== g.x || pet.y !== g.y || pet.w !== g.w || pet.h !== g.h || pet.screenW !== g.screenW || pet.screenH !== g.screenH
      pet = g
      if (!connected) { connected = true; log('pet geometry', JSON.stringify(g)) }
      if (changed) writeStateNow() // active or idle: the small badge and big bubble follow the drag immediately
    }

    async function petLoop() {
      if (disposed) return
      try {
        if (!cdp || cdp.closed) {
          const wasConnected = connected
          connected = false
          const info = await connectPet(cfg.cdpPort)
          if (info) {
            cdp = info.session
            log('CDP connected')
            try { applyPetGeometry(await readPetGeometry(cdp)) } catch {}
          } else if (wasConnected || pet !== null) {
            pet = null
            scheduleWrite(true)
          }
        }
        if (cdp && !cdp.closed) {
          // Waits inside WuwaTappo's requestAnimationFrame loop and resolves on the first frame the pet box moves.
          const g = await watchPetGeometry(cdp, active ? 900 : 1800)
          if (g) applyPetGeometry(g)
          else if (pet !== null) { pet = null; scheduleWrite(true) }
        }
      } catch (e) {
        log('petLoop error', e && e.message)
        closeCdp()
        if (pet !== null) { pet = null; scheduleWrite(true) }
      } finally {
        if (!disposed) {
          // Connected movement is resolved by watchPetGeometry itself; this zero-delay timer only continues the loop.
          petTimer = setTimeout(petLoop, connected ? 0 : 1500)
          petTimer.unref?.()
        }
      }
    }

    // ---------- state helpers ----------
    function beginTurn(sid, session) {
      active = true
      if (session) activeSessionRef = session
      if (sid) activity.sid = sid
      if (!activity.turnKey || activity.status === 'idle' || activity.status === 'done' || activity.status === 'error') {
        activity.turnKey = `${activity.sid || 's'}:${Date.now()}:${++turnSeq}`
        activity.startedAt = Date.now()
      }
      activity.status = 'running'
    }

    function endTurn() {
      if (finishTimer) { clearTimeout(finishTimer); finishTimer = null }
      if (active && (activity.title || activity.text) && (activity.status === 'done' || activity.status === 'error')) {
        lastDone = {
          title: activity.title || '',
          text: activity.text || '',
          hint: activity.hint || '',
          status: activity.status,
          sid: activity.sid || '',
          completedAt: Date.now(),
        }
      }
      active = false
      activity.status = 'idle'
      activity.title = ''
      activity.text = ''
      activity.hint = ''
      activity.question = null
      activity.approval = null
      activity.turnKey = ''
      liveText = ''
      if (pendingApproval) { try { pendingApproval.settle('cancelled', 'endTurn') } catch {} }
      scheduleWrite(true)
    }

    function cancelFinishTimer() {
      if (finishTimer) { clearTimeout(finishTimer); finishTimer = null }
    }

    // turn/end 不立刻收起气泡：先显示完成勾（或错误标记），停 doneHoldMs 再真正隐藏。
    function finishTurn(kind) {
      if (!active) return
      cancelFinishTimer()
      const k = String(kind || 'completed')
      const normal = k === 'completed' || k === 'aborted' || k === 'cancelled'
      activity.status = normal ? 'done' : 'error'
      activity.hint = k === 'completed' ? '' : k === 'aborted' || k === 'cancelled' ? '已中止' : '出错了'
      activity.question = null
      activity.approval = null
      scheduleWrite(true)
      finishTimer = setTimeout(() => {
        finishTimer = null
        if (activity.status === 'done' || activity.status === 'error') endTurn()
      }, cfg.doneHoldMs)
      finishTimer.unref?.()
      refreshBalance(false)
    }

    function handlePageAction(action) {
      if (!action) return
      if (action.type === 'refresh_balance') { refreshBalance(true); return }
      if (action.type === 'dismiss_done') {
        if (finishTimer) cancelFinishTimer()
        lastDone = null
        if (active && (activity.status === 'done' || activity.status === 'error')) {
          // 标记为 idle 再收尾，避免 endTurn 把这次“确认过”的内容重新写回 lastDone。
          activity.status = 'idle'
          endTurn()
        } else {
          scheduleWrite(true)
        }
        return
      }
      if (action.type === 'extend_done') {
        if (active && (activity.status === 'done' || activity.status === 'error')) {
          if (finishTimer) clearTimeout(finishTimer)
          finishTimer = setTimeout(() => {
            finishTimer = null
            if (activity.status === 'done' || activity.status === 'error') endTurn()
          }, cfg.doneHoldMs)
          finishTimer.unref?.()
        }
        return
      }
      if (action.type !== 'approval') return
      const p = pendingApproval
      if (!p || p.delegated || String(action.id) !== String(p.id)) return
      const outcome = action.decision === 'allow' ? 'allowed-once' : action.decision === 'deny' ? 'rejected' : null
      if (!outcome) return
      log('approval from bubble', action.decision, p.id)
      p.settle(outcome, 'bubble')
    }

    function pollActions() {
      if (disposed) return
      try {
        if (!fs.existsSync(actionFile)) return
        const st = fs.statSync(actionFile)
        if (st.size <= actionOffset) return
        const len = st.size - actionOffset
        const buf = Buffer.alloc(len)
        const fd = fs.openSync(actionFile, 'r')
        try { fs.readSync(fd, buf, 0, len, actionOffset) } finally { fs.closeSync(fd) }
        actionOffset = st.size
        for (const line of buf.toString('utf8').split(/\r?\n/)) {
          if (!line.trim()) continue
          try { handlePageAction(JSON.parse(line)) } catch (e) { log('bad action', e && e.message) }
        }
      } catch (e) { log('pollActions error', e && e.message) }
    }

    // ---------- approval waterfall ----------
    function claimApproval(req, next) {
      if (!cfg.enabled) return next()
      if (!helperReady) {
        log('approval passthrough: bubble helper not ready')
        return next()
      }
      const session = req && req.agent && req.agent.session
      const sid = String((session && session.id) || activity.sid || 'default')
      const id = `ap-${++approvalSeq}-${Date.now().toString(36)}`
      approvalClaims++
      log('claim approval', id, 'tool=' + ((req && req.toolName) || ''), 'sid=' + sid)
      return new Promise((resolve) => {
        let settled = false
        let fallbackTimer = null
        let onAbort = null
        const p = { id, delegated: false, settle: null, fallback: null }
        function cleanupSignal() { try { if (req && req.signal && onAbort) req.signal.removeEventListener('abort', onAbort) } catch {} }
        function finish(outcome, source) {
          if (settled) return
          settled = true
          clearTimeout(fallbackTimer)
          cleanupSignal()
          if (pendingApproval === p) pendingApproval = null
          if (activity.approval && activity.approval.id === id) {
            activity.approval = null
            if (activity.status === 'approval') {
              activity.status = 'running'
              activity.hint = outcome === 'allowed-once' ? '已允许，继续处理…' : outcome === 'rejected' ? '已拒绝' : outcome === 'cancelled' ? '已取消' : ''
            }
            scheduleWrite(true)
          }
          log('approval finish', id, outcome, source || '')
          resolve(outcome)
        }
        onAbort = () => finish('cancelled', 'abort')
        p.settle = finish
        p.fallback = () => {
          if (settled || p.delegated) return
          p.delegated = true
          log('approval fallback -> DSH', id)
          if (activity.approval && activity.approval.id === id) {
            activity.approval = null
            activity.status = 'running'
            activity.hint = '请在 DSH 窗口里完成授权'
            scheduleWrite(true)
          }
          Promise.resolve().then(() => next()).then((out) => finish(out, 'fallback'), () => finish('unavailable', 'fallback'))
        }
        pendingApproval = p
        try {
          if (session) activeSessionRef = session
          active = true
          activity.sid = sid
          if (!activity.turnKey) activity.turnKey = `${sid}:${Date.now()}:${++turnSeq}`
          activity.status = 'approval'
          activity.approval = {
            id,
            toolName: String((req && req.toolName) || ''),
            reason: cleanSnippet(approvalReasonText(req) || '这个操作需要你确认。', 180),
          }
          activity.hint = ''
          scheduleWrite(true)
        } catch {}
        if (req && req.signal) {
          if (req.signal.aborted) { finish('cancelled', 'abort'); return }
          try { req.signal.addEventListener('abort', onAbort, { once: true }) } catch {}
        }
        if (cfg.approvalFallbackMs > 0) {
          fallbackTimer = setTimeout(() => { try { p.fallback() } catch {} }, cfg.approvalFallbackMs)
          fallbackTimer.unref?.()
        }
      })
    }

    // ---------- DSH events ----------
    function trackSessionEvent(session, event) {
      if (!event || typeof event !== 'object') return
      if (seenEvents.has(event)) return
      seenEvents.add(event)
      try {
        const sid = String((session && session.id) || 'default')
        if (subagentSessions.has(sid)) return
        const type = event.type
        const d = event.data || {}
        if (type === 'user/message') {
          if (!d.source || d.source.kind !== 'user') return
          const txt = messageText(d.content)
          if (!txt.trim()) return
          if (session) activeSessionRef = session
          activity.sid = sid
          active = true
          activity.status = 'running'
          activity.title = cleanSnippet(txt, 32)
          activity.text = ''
          activity.hint = ''
          activity.question = null
          activity.approval = null
          activity.startedAt = Date.now()
          activity.turnKey = `${sid}:${Date.now()}:${++turnSeq}`
          cancelFinishTimer()
          liveText = ''
          scheduleWrite(true)
          return
        }
        if (type === 'turn/start') {
          if (session) activeSessionRef = session
          cancelFinishTimer()
          if (!active) {
            activity.sid = sid
            beginTurn(sid, session)
            activity.title = activity.title || ''
            activity.text = ''
            activity.hint = ''
          }
          scheduleWrite()
          return
        }
        if (type === 'assistant/message') {
          if (!active || (activity.sid && activity.sid !== sid)) return
          const txt = messageText(d.message && d.message.content)
          if (txt.trim()) activity.text = cleanSnippet(txt, 160)
          if (activity.status !== 'approval' && activity.status !== 'question') activity.status = 'running'
          scheduleWrite()
          return
        }
        if (type === 'tool/call') {
          if (!active || (activity.sid && activity.sid !== sid)) return
          const name = String(d.name || d.toolName || '')
          if (name === 'ask_user_question') {
            const q = questionFromArgs(d.arguments)
            activity.question = { text: cleanSnippet(q || '有个问题等你回答。', 180) }
            if (activity.status !== 'approval') { activity.status = 'question'; activity.text = activity.question.text; activity.hint = '' }
          } else if (activity.status !== 'approval' && activity.status !== 'question') {
            activity.hint = name ? '正在调用 ' + name : ''
          }
          scheduleWrite()
          return
        }
        if (type === 'tool/result') {
          if (!active || (activity.sid && activity.sid !== sid)) return
          if (activity.status === 'question') {
            activity.question = null
            activity.status = 'running'
            activity.hint = ''
            scheduleWrite()
          }
          return
        }
        if (type === 'approval/decided') {
          if (activity.approval) {
            activity.approval = null
            if (activity.status === 'approval') { activity.status = 'running'; activity.hint = '' }
            scheduleWrite(true)
          }
          return
        }
        if (type === 'turn/end') {
          if (activity.sid && activity.sid !== sid && active) return
          finishTurn((d.reason && d.reason.kind) || d.reason || 'completed')
          return
        }
        if (type === 'session/disposed') {
          if (activity.sid === sid && active) endTurn()
        }
      } catch (e) { log('trackSessionEvent error', e && e.message) }
    }

    function onAssistantStream(payload) {
      try {
        if (!payload || typeof payload !== 'object' || seenStreams.has(payload)) return
        seenStreams.add(payload)
        if (!active && !payload.frame) return
        const frame = payload.frame
        const agent = payload.agent
        const session = agent && agent.session
        if (!session) return
        const sid = String(session.id || (session.header && session.header.id) || '')
        if (!sid || subagentSessions.has(sid)) return
        if (activity.sid && activity.sid !== sid) return
        if (!active) {
          active = true
          activity.sid = sid
          activeSessionRef = session
          if (!activity.turnKey) activity.turnKey = `${sid}:${Date.now()}:${++turnSeq}`
          activity.status = 'running'
        }
        activeSessionRef = session
        if (frame.type === 'start') {
          cancelFinishTimer()
          liveText = ''
          activity.status = activity.status === 'approval' || activity.status === 'question' ? activity.status : 'running'
          if (!activity.hint && !activity.text) activity.hint = '思考中…'
          scheduleWrite()
          return
        }
        if (frame.type === 'chunk' && frame.chunk) {
          const c = frame.chunk
          if (c.type === 'text-delta' && typeof c.text === 'string') {
            liveText += c.text
            activity.text = cleanSnippet(liveText, 160)
            activity.hint = ''
            scheduleWrite()
          } else if (c.type === 'reasoning-delta' && !liveText) {
            activity.hint = '思考中…'
            scheduleWrite()
          }
          return
        }
        if (frame.type === 'end') {
          scheduleWrite()
        }
      } catch (e) { log('stream error', e && e.message) }
    }

    function bind(ctx) {
      if (!ctx || typeof ctx.on !== 'function' || bound.has(ctx)) return
      bound.add(ctx)
      try {
        const off = ctx.on('session/event', (session, event) => trackSessionEvent(session, event))
        if (typeof off === 'function') disposers.push(off)
      } catch (e) { log('bind session/event failed', e && e.message) }
      try {
        const off = ctx.on('agent/assistant-stream', (payload) => onAssistantStream(payload))
        if (typeof off === 'function') disposers.push(off)
      } catch (e) { log('bind assistant-stream failed', e && e.message) }
      try {
        const off = ctx.on('subagent/start', (info) => {
          const id = String((info && (info.id || info.sessionId || (info.agent && info.agent.session && info.agent.session.id))) || '')
          if (id) subagentSessions.add(id)
        })
        if (typeof off === 'function') disposers.push(off)
      } catch {}
    }

    // credentials / deepseekAccount live in child service contexts; root.inject gets us there.
    function onServiceContext(ctx) {
      try {
        if (ctx && !serviceCtxs.includes(ctx)) serviceCtxs.push(ctx)
        refreshBalance(true)
      } catch (e) { log('service inject callback error', e && e.message) }
    }
    try {
      if (typeof root.inject === 'function') {
        root.inject(['credentials'], (ctx) => { log('credentials injected'); onServiceContext(ctx) })
        root.inject(['deepseekAccount'], (ctx) => { log('deepseekAccount injected'); onServiceContext(ctx) })
      }
    } catch (e) { log('root.inject balance services failed', e && e.message) }
    bind(root)

    // approval/request: prepend so we can claim it before other answerers.
    try {
      if (typeof root.on === 'function') {
        const off = root.on('approval/request', claimApproval, { prepend: true })
        if (typeof off === 'function') disposers.push(off)
        log('approval/request listener bound (prepend)')
      }
    } catch (e) { log('bind approval/request failed', e && e.message) }

    // ---------- start ----------
    startHelper()
    petLoop()
    actionTimer = setInterval(pollActions, 140)
    actionTimer.unref?.()
    refreshBalance(true)
    balanceTimer = setInterval(() => { refreshBalance(false) }, Math.max(15000, Math.floor(cfg.balanceTtlMs / 2)))
    balanceTimer.unref?.()

    function dispose() {
      if (disposed) return
      disposed = true
      try { if (petTimer) clearTimeout(petTimer) } catch {}
      try { if (finishTimer) clearTimeout(finishTimer) } catch {}
      try { if (writeTimer) clearTimeout(writeTimer) } catch {}
      try { if (actionTimer) clearInterval(actionTimer) } catch {}
      try { if (balanceTimer) clearInterval(balanceTimer) } catch {}
      try { if (readyPoll) clearInterval(readyPoll) } catch {}
      try { if (pendingApproval) pendingApproval.fallback() } catch {}
      try { child && child.kill() } catch {}
      try { closeCdp() } catch {}
      for (const d of disposers) { try { d() } catch {} }
      disposers.length = 0
      try { writeStateNow() } catch {}
      log('disposed')
    }
    try {
      if (typeof root.effect === 'function') root.effect(() => dispose)
      else disposers.push(dispose)
    } catch { disposers.push(dispose) }

    // Diagnostics for troubleshooting (not used by the UI).
    try {
      globalThis.__DSH_WUWA_BUBBLE__ = {
        config: cfg,
        state: currentView,
        stats: () => ({ approvalClaims, active, helperReady, connected, pid: child && child.pid }),
      }
    } catch {}
  },
}
