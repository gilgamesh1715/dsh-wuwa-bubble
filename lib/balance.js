/**
 * Read the user's actual DeepSeek money balance through DSH's own services:
 *   1. DEEPSEEK_API_KEY credential -> https://api.deepseek.com/user/balance
 *   2. signed-in DeepSeek account -> deepseekAccount.getBalance()
 * Never returns or logs the API key itself.
 */

const BALANCE_URL = 'https://api.deepseek.com/user/balance'
const KEY_REF = 'DEEPSEEK_API_KEY'
const ACCOUNT_TIMEOUT_MS = 6000

function numOrNull(value) {
  const n = Number(value)
  return Number.isFinite(n) ? n : null
}

function pickApiInfo(infos) {
  if (!Array.isArray(infos) || infos.length === 0) return null
  const num = (x) => (x && x.total_balance !== undefined ? Number(x.total_balance) : NaN)
  return (
    infos.find((x) => x && x.currency === 'CNY' && num(x) > 0) ||
    infos.find((x) => num(x) > 0) ||
    infos.find((x) => x && x.currency === 'CNY') ||
    infos[0]
  )
}

export function createBalanceReader({ getContexts, ttlMs = 60000 } = {}) {
  let cache = { at: 0, value: null, error: '', source: null }
  let inFlight = null
  let retryAt = 0
  let diag = { at: 0, route: null, error: '', notes: [] }

  function findService(name) {
    let contexts = []
    try { contexts = getContexts() || [] } catch {}
    for (const ctx of contexts) {
      try { if (ctx[name]) return ctx[name] } catch {}
      try {
        if (typeof ctx.get === 'function') {
          const svc = ctx.get(name)
          if (svc) return svc
        }
      } catch {}
    }
    return null
  }

  async function viaApiKey() {
    const credentials = findService('credentials')
    if (!credentials || typeof credentials.resolve !== 'function') {
      throw new Error('没有凭据服务')
    }
    let cred = null
    for (let attempt = 0; attempt < 2; attempt++) {
      try { cred = await credentials.resolve(KEY_REF); break } catch (err) {
        if (attempt === 0) { await new Promise((r) => setTimeout(r, 700)); continue }
        throw new Error('凭据读取失败: ' + String((err && err.message) || err).slice(0, 120))
      }
    }
    const key = cred && (cred.value || cred.secret || cred.key)
    if (!key) throw new Error('没有配置 DEEPSEEK_API_KEY')
    const res = await fetch(BALANCE_URL, {
      headers: { Authorization: 'Bearer ' + key },
      signal: AbortSignal.timeout(8000),
    })
    if (!res.ok) throw new Error('余额接口 HTTP ' + res.status)
    const data = await res.json()
    const info = pickApiInfo(data && data.balance_infos)
    const total = info ? Number(info.total_balance) : NaN
    if (!isFinite(total)) throw new Error('余额接口返回结构异常')
    return {
      balance: total,
      currency: String(info.currency || 'CNY'),
      bonus: numOrNull(info.granted_balance),
      recharge: numOrNull(info.topped_up_balance),
      source: 'apikey',
    }
  }

  async function viaAccount() {
    const account = findService('deepseekAccount')
    if (!account || typeof account.getBalance !== 'function') throw new Error('没有账号服务')
    const args = {
      version: String(process.env.DSH_CLIENT_VERSION || process.env.DSH_VERSION || '') || 'unknown',
      locale: String(process.env.DSH_LOCALE || '') || 'zh_CN',
      timezoneOffsetSeconds: -new Date().getTimezoneOffset() * 60,
    }
    let timer = null
    let result = null
    try {
      result = await Promise.race([
        account.getBalance(args),
        new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error('账号余额超时')), ACCOUNT_TIMEOUT_MS)
          timer.unref?.()
        }),
      ])
    } finally {
      if (timer) clearTimeout(timer)
    }
    if (!result) throw new Error('未登录 DeepSeek 账号')
    if (result.status !== 'ready') throw new Error('账号余额未就绪(' + String(result.status || 'unknown') + ')')
    const norm = (Array.isArray(result.value) ? result.value : []).filter((w) => w && numOrNull(w.balance) !== null)
    const bonus = (Array.isArray(result.bonusWallets) ? result.bonusWallets : []).filter((w) => w && numOrNull(w.balance) !== null)
    const all = norm.concat(bonus)
    if (all.length === 0) throw new Error('账号没有余额钱包')
    const curOf = (w) => String((w && w.currency) || 'CNY').toUpperCase()
    const nonzero = all.filter((w) => Number(w.balance) > 0)
    const pick = nonzero.find((w) => curOf(w) === 'CNY') || nonzero[0] || all.find((w) => curOf(w) === 'CNY') || all[0]
    const currency = curOf(pick)
    const sumOf = (list) => list.filter((w) => curOf(w) === currency).reduce((s, w) => s + Number(w.balance), 0)
    const recharge = sumOf(norm)
    const bonusSum = sumOf(bonus)
    return {
      balance: Number((recharge + bonusSum).toFixed(6)),
      currency,
      bonus: Number(bonusSum.toFixed(6)),
      recharge: Number(recharge.toFixed(6)),
      source: 'account',
    }
  }

  async function fetchOnce() {
    const notes = []
    try {
      const v = await viaApiKey()
      diag = { ...diag, at: Date.now(), route: 'apikey', error: '', notes }
      return v
    } catch (err) {
      notes.push('API 路：' + String((err && err.message) || err).slice(0, 120))
    }
    try {
      const v = await viaAccount()
      diag = { ...diag, at: Date.now(), route: 'account', error: '', notes }
      return v
    } catch (err) {
      notes.push('账户路：' + String((err && err.message) || err).slice(0, 120))
      diag = { ...diag, at: Date.now(), route: null, error: notes.join('；'), notes }
      throw new Error(notes.join('；'))
    }
  }

  return {
    async get(force = false) {
      const now = Date.now()
      if (!force && cache.value !== null && now - cache.at < ttlMs) return cache.value
      if (!force && now < retryAt) return cache.value
      if (inFlight) return inFlight
      inFlight = fetchOnce()
        .then((value) => {
          cache = { at: Date.now(), value, error: '', source: value.source }
          retryAt = 0
          return value
        })
        .catch((err) => {
          cache = { at: Date.now(), value: cache.value, error: String((err && err.message) || err).slice(0, 200), source: cache.source }
          retryAt = Date.now() + 15000
          return cache.value
        })
        .finally(() => {
          inFlight = null
        })
      return inFlight
    },
    peek() { return cache.value },
    lastError() { return cache.error },
    source() { return cache.source },
    diag() { return diag },
  }
}
