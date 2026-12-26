/**
 * Minimal read-only CDP client for the new dsh-wuwa-bubble plugin.
 * No dependencies. It only lists WuwaTappo's page target, reads the pet's
 * bounding box, and closes again; nothing is injected into the page.
 */
import net from 'node:net'
import crypto from 'node:crypto'

class Socket {
  constructor(socket) {
    this.socket = socket
    this.buf = Buffer.alloc(0)
    this.parts = []
    this.onmessage = null
    this.onclose = null
    this.closed = false
    socket.on('data', (d) => this._data(d))
    socket.on('close', () => this._closed())
    socket.on('error', () => this._closed())
  }
  _closed() {
    if (this.closed) return
    this.closed = true
    try { this.onclose && this.onclose() } catch {}
  }
  _data(chunk) {
    this.buf = this.buf.length ? Buffer.concat([this.buf, chunk]) : Buffer.from(chunk)
    for (;;) {
      const f = this._frame()
      if (!f) break
      if (f.opcode === 9) { this._send(10, f.payload); continue }
      if (f.opcode === 8) { try { this.socket.destroy() } catch {}; continue }
      if (f.opcode === 0) {
        this.parts.push(f.payload)
        if (f.fin) { const all = Buffer.concat(this.parts); this.parts = []; try { this.onmessage && this.onmessage(all.toString('utf8')) } catch {} }
      } else if (f.fin) {
        try { this.onmessage && this.onmessage(f.payload.toString('utf8')) } catch {}
      } else {
        this.parts = [f.payload]
      }
    }
  }
  _frame() {
    const b = this.buf
    if (b.length < 2) return null
    const fin = (b[0] & 0x80) !== 0
    const opcode = b[0] & 0x0f
    const masked = (b[1] & 0x80) !== 0
    let len = b[1] & 0x7f
    let off = 2
    if (len === 126) { if (b.length < 4) return null; len = b.readUInt16BE(2); off = 4 }
    else if (len === 127) { if (b.length < 10) return null; len = Number(b.readBigUInt64BE(2)); off = 10 }
    let mask = null
    if (masked) { if (b.length < off + 4) return null; mask = b.subarray(off, off + 4); off += 4 }
    if (b.length < off + len) return null
    const payload = Buffer.from(b.subarray(off, off + len))
    if (mask) for (let i = 0; i < payload.length; i++) payload[i] ^= mask[i % 4]
    this.buf = b.subarray(off + len)
    return { fin, opcode, payload }
  }
  _send(opcode, payload) {
    if (this.closed) return
    const len = payload.length
    const mask = crypto.randomBytes(4)
    let head
    if (len < 126) { head = Buffer.alloc(2); head[1] = 0x80 | len }
    else if (len < 65536) { head = Buffer.alloc(4); head[1] = 0x80 | 126; head.writeUInt16BE(len, 2) }
    else { head = Buffer.alloc(10); head[1] = 0x80 | 127; head.writeBigUInt64BE(BigInt(len), 2) }
    head[0] = 0x80 | opcode
    const masked = Buffer.alloc(len)
    for (let i = 0; i < len; i++) masked[i] = payload[i] ^ mask[i % 4]
    try { this.socket.write(Buffer.concat([head, mask, masked])) } catch {}
  }
  sendText(text) { this._send(1, Buffer.from(text, 'utf8')) }
  close() { try { this._send(8, Buffer.alloc(0)); this.socket.end() } catch {} }
}

function openWs(url, timeoutMs = 3000) {
  return new Promise((resolve, reject) => {
    const u = new URL(url)
    const socket = net.connect(Number(u.port), u.hostname)
    const key = crypto.randomBytes(16).toString('base64')
    let done = false
    const timer = setTimeout(() => { if (done) return; done = true; socket.destroy(); reject(new Error('CDP websocket timeout')) }, timeoutMs)
    const fail = (err) => { if (done) return; done = true; clearTimeout(timer); try { socket.destroy() } catch {}; reject(err) }
    const onData = (chunk) => {
      if (done) return
      const text = chunk.toString('latin1')
      const end = text.indexOf('\r\n\r\n')
      if (end < 0) return
      done = true
      clearTimeout(timer)
      socket.removeListener('data', onData)
      if (!/^HTTP\/1\.1 101/i.test(text)) { fail(new Error('CDP handshake failed: ' + text.split('\r\n')[0])); return }
      const rest = chunk.subarray(Buffer.byteLength(text.slice(0, end + 4), 'latin1'))
      const ws = new Socket(socket)
      if (rest.length) ws._data(rest)
      resolve(ws)
    }
    socket.on('data', onData)
    socket.on('error', (err) => fail(err))
    socket.write(
      `GET ${u.pathname}${u.search} HTTP/1.1\r\nHost: ${u.host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n` +
      `Sec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`
    )
  })
}

export class CdpSession {
  constructor(ws) {
    this.ws = ws
    this.nextId = 1
    this.pending = new Map()
    this.closed = false
    ws.onmessage = (text) => {
      let msg
      try { msg = JSON.parse(text) } catch { return }
      if (msg.id && this.pending.has(msg.id)) {
        const p = this.pending.get(msg.id)
        this.pending.delete(msg.id)
        clearTimeout(p.timer)
        msg.error ? p.reject(new Error('CDP error: ' + JSON.stringify(msg.error))) : p.resolve(msg.result)
      }
    }
    ws.onclose = () => {
      this.closed = true
      for (const p of this.pending.values()) { clearTimeout(p.timer); p.reject(new Error('CDP closed')) }
      this.pending.clear()
    }
  }
  send(method, params = {}, timeoutMs = 3000) {
    if (this.closed) return Promise.reject(new Error('CDP closed'))
    const id = this.nextId++
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error(method + ' timeout')) }, timeoutMs)
      timer.unref?.()
      this.pending.set(id, { resolve, reject, timer })
      this.ws.sendText(JSON.stringify({ id, method, params }))
    })
  }
  async eval(expression, timeoutMs = 3000) {
    const r = await this.send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true }, timeoutMs)
    if (r && r.exceptionDetails) {
      const d = r.exceptionDetails
      throw new Error('page eval failed: ' + (d.exception?.description || d.text || 'unknown'))
    }
    return r && r.result ? r.result.value : undefined
  }
  close() { try { this.ws.close() } catch {} }
}

/** Connect to WuwaTappo's main page if its debugging port is open. */
export async function connectPet(port = 9222, timeoutMs = 1800) {
  let list
  try {
    const res = await fetch(`http://127.0.0.1:${port}/json/list`, { signal: AbortSignal.timeout(timeoutMs) })
    list = await res.json()
  } catch {
    return null
  }
  if (!Array.isArray(list)) return null
  const pages = list.filter((t) => t.type === 'page' && !/#\/[a-z0-9_-]+/i.test(String(t.url || '')) && t.webSocketDebuggerUrl)
  for (const page of pages) {
    try {
      const ws = await openWs(page.webSocketDebuggerUrl, timeoutMs)
      const session = new CdpSession(ws)
      const ok = await session.eval(`!!(document.querySelector('.cat-mainbox') || document.querySelector('.pet-dock-content'))`, timeoutMs)
      if (ok) return { session, target: page }
      session.close()
    } catch {}
  }
  return null
}

/** Read pet geometry in CSS/DIP coordinates; never modifies the page. */
export async function readPetGeometry(session) {
  const raw = await session.eval(`(function(){
    var el = document.querySelector('.cat-mainbox') || document.querySelector('.pet-dock-content') || document.querySelector('.pet-dock');
    if (!el) return '';
    var r = el.getBoundingClientRect();
    var sx = (typeof window.screenX === 'number' ? window.screenX : 0);
    var sy = (typeof window.screenY === 'number' ? window.screenY : 0);
    var sc = window.screen || {};
    return JSON.stringify({
      x: sx + r.left, y: sy + r.top, w: r.width, h: r.height,
      screenW: (typeof sc.availWidth === 'number' && sc.availWidth > 0) ? sc.availWidth : window.innerWidth,
      screenH: (typeof sc.availHeight === 'number' && sc.availHeight > 0) ? sc.availHeight : window.innerHeight,
      dpr: window.devicePixelRatio || 1
    });
  })()`)
  if (!raw) return null
  try {
    const g = JSON.parse(raw)
    if (![g.x, g.y, g.w, g.h].every(Number.isFinite) || g.w <= 0 || g.h <= 0) return null
    return {
      x: Math.round(g.x), y: Math.round(g.y), w: Math.round(g.w), h: Math.round(g.h),
      screenW: Math.round(g.screenW), screenH: Math.round(g.screenH),
    }
  } catch {
    return null
  }
}

/**
 * Resolve as soon as the pet's bounding box changes (or after maxWaitMs).
 * The wait happens inside the page's requestAnimationFrame loop, so a drag
 * costs one CDP round-trip per frame instead of one poll per setTimeout tick.
 * It only reads getBoundingClientRect(); nothing in the page is modified.
 */
export async function watchPetGeometry(session, maxWaitMs = 850) {
  const wait = Math.max(80, Math.min(5000, Math.round(Number(maxWaitMs) || 850)))
  const expr = `new Promise(function(resolve){
    function snap(){
      var el = document.querySelector('.cat-mainbox') || document.querySelector('.pet-dock-content') || document.querySelector('.pet-dock');
      if (!el) return '';
      var r = el.getBoundingClientRect();
      var sx = (typeof window.screenX === 'number' ? window.screenX : 0);
      var sy = (typeof window.screenY === 'number' ? window.screenY : 0);
      var sc = window.screen || {};
      return JSON.stringify({
        x: sx + r.left, y: sy + r.top, w: r.width, h: r.height,
        screenW: (typeof sc.availWidth === 'number' && sc.availWidth > 0) ? sc.availWidth : window.innerWidth,
        screenH: (typeof sc.availHeight === 'number' && sc.availHeight > 0) ? sc.availHeight : window.innerHeight,
        dpr: window.devicePixelRatio || 1
      });
    }
    var first = snap();
    var started = Date.now();
    function check(){
      var now = snap();
      if (now !== first || Date.now() - started >= ${wait}) { resolve(now); return; }
      requestAnimationFrame(check);
    }
    requestAnimationFrame(check);
    setTimeout(function(){ resolve(snap()); }, ${wait + 120});
  })`
  const raw = await session.eval(expr, wait + 2200)
  if (!raw) return null
  try {
    const g = JSON.parse(raw)
    if (![g.x, g.y, g.w, g.h].every(Number.isFinite) || g.w <= 0 || g.h <= 0) return null
    return {
      x: Math.round(g.x), y: Math.round(g.y), w: Math.round(g.w), h: Math.round(g.h),
      screenW: Math.round(g.screenW), screenH: Math.round(g.screenH),
    }
  } catch {
    return null
  }
}
