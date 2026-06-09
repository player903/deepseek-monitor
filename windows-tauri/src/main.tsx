import React, { useEffect, useMemo, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { invoke } from '@tauri-apps/api/core'
import './style.css'

type BalanceInfo = {
  currency: string
  total_balance: string
  granted_balance: string
  topped_up_balance: string
}

type BalanceResponse = {
  is_available: boolean
  balance_infos: BalanceInfo[]
}

type ModelUsage = {
  model: string
  input_tokens: number
  output_tokens: number
  total_tokens: number
  request_count: number
  amount: number
  currency: string
}

type DailyUsage = {
  date: string
  label: string
  total_tokens: number
  amount: number
}

type UsageSummary = {
  today_tokens: number
  today_amount: number
  month_tokens: number
  month_amount: number
  currency: string
  model_usages: ModelUsage[]
  daily_usages: DailyUsage[]
}

type AppConfig = {
  api_key: string
  platform_authorization: string
  refresh_interval_seconds: number
}

type Snapshot = {
  balance?: BalanceResponse
  usage?: UsageSummary
  usage_error?: string
  last_error?: string
  last_refresh_at?: string
}

const intervals = [60, 300, 900, 1800]

function formatCurrency(value: number, currency = 'CNY') {
  return new Intl.NumberFormat('zh-CN', {
    style: 'currency',
    currency,
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  }).format(value || 0)
}

function formatInteger(value: number) {
  return new Intl.NumberFormat('zh-CN').format(value || 0)
}

function compactTokens(value: number) {
  if (value >= 1_000_000) return `${(value / 1_000_000).toFixed(1)}M`
  if (value >= 1_000) return `${(value / 1_000).toFixed(1)}K`
  return value > 0 ? String(value) : ''
}

function maskToken(token: string) {
  if (token.length <= 16) return '<短 token>'
  return `${token.slice(0, 8)}...${token.slice(-8)}`
}

function App() {
  const [config, setConfig] = useState<AppConfig>({ api_key: '', platform_authorization: '', refresh_interval_seconds: 300 })
  const [snapshot, setSnapshot] = useState<Snapshot>({})
  const [loading, setLoading] = useState(false)
  const [readingBrowserToken, setReadingBrowserToken] = useState(false)
  const [browserTokenStatus, setBrowserTokenStatus] = useState('')
  const [settingsOpen, setSettingsOpen] = useState(false)

  async function loadConfig() {
    const value = await invoke<AppConfig>('load_config')
    setConfig(value)
    return value
  }

  async function refresh() {
    setLoading(true)
    try {
      const value = await invoke<Snapshot>('refresh_now')
      setSnapshot(value)
    } finally {
      setLoading(false)
    }
  }

  async function saveConfig() {
    await invoke('save_config', { config })
    await refresh()
    setSettingsOpen(false)
  }

  async function readPlatformAuthorizationFromBrowser(options: { automatic?: boolean; baseConfig?: AppConfig } = {}) {
    if (readingBrowserToken) return
    setReadingBrowserToken(true)
    if (!options.automatic) setBrowserTokenStatus('正在从浏览器读取...')

    try {
      const token = await invoke<string>('read_platform_authorization_from_browser')
      const nextConfig = { ...(options.baseConfig ?? config), platform_authorization: token }
      setConfig(nextConfig)
      setBrowserTokenStatus(`已读取：${maskToken(token)}，长度 ${token.length}`)
      await invoke('save_config', { config: nextConfig })
      await refresh()
    } catch (error) {
      if (!options.automatic) setBrowserTokenStatus(`读取失败：${String(error)}`)
    } finally {
      setReadingBrowserToken(false)
    }
  }

  useEffect(() => {
    loadConfig().then((loadedConfig) => {
      void readPlatformAuthorizationFromBrowser({ automatic: true, baseConfig: loadedConfig })
      void refresh()
    })
  }, [])

  useEffect(() => {
    const timer = window.setInterval(refresh, Math.max(config.refresh_interval_seconds, 60) * 1000)
    return () => window.clearInterval(timer)
  }, [config.refresh_interval_seconds])

  const primaryBalance = snapshot.balance?.balance_infos?.[0]
  const currency = primaryBalance?.currency?.toUpperCase() || snapshot.usage?.currency || 'CNY'
  const dailyUsages = snapshot.usage?.daily_usages?.length ? snapshot.usage.daily_usages : Array.from({ length: 7 }, (_, i) => ({ date: '', label: '--', total_tokens: 0, amount: 0 }))
  const maxTokens = Math.max(1, ...dailyUsages.map((item) => item.total_tokens))

  const status = useMemo(() => {
    if (!config.api_key) return { text: '未配置 API Key', color: 'orange' }
    if (!snapshot.balance) return { text: '等待刷新', color: '#999' }
    return snapshot.balance.is_available ? { text: '账户可用', color: '#18a058' } : { text: '账户不可用', color: '#d03050' }
  }, [config.api_key, snapshot.balance])

  return (
    <main className="app">
      <section className="header">
        <div className="logo">✦</div>
        <div>
          <h1>DeepSeek Monitor</h1>
          <div className="status"><span style={{ background: status.color }} />{status.text} · {snapshot.last_refresh_at || '尚未刷新'}</div>
        </div>
        <div className="spacer" />
        <button onClick={refresh} disabled={loading}>{loading ? '刷新中' : '刷新'}</button>
        <button onClick={() => setSettingsOpen(true)}>设置</button>
      </section>

      <section className="balance-card">
        <div className="muted-row"><span>余额</span><span>{currency}</span></div>
        <div className="balance-value">{primaryBalance ? formatCurrency(Number(primaryBalance.total_balance), currency) : '未配置'}</div>
        {primaryBalance ? (
          <div className="pill-grid">
            <div><span>赠金</span><b>{formatCurrency(Number(primaryBalance.granted_balance), currency)}</b></div>
            <div><span>充值</span><b>{formatCurrency(Number(primaryBalance.topped_up_balance), currency)}</b></div>
          </div>
        ) : <p className="muted">请在设置中填写 DeepSeek API Key。</p>}
      </section>

      <section className="metric-grid">
        <Metric title="今日花费" value={snapshot.usage ? formatCurrency(snapshot.usage.today_amount, snapshot.usage.currency) : '--'} subtitle={snapshot.usage ? `${formatInteger(snapshot.usage.today_tokens)} Tokens` : '等待用量接口'} />
        <Metric title="本月花费" value={snapshot.usage ? formatCurrency(snapshot.usage.month_amount, snapshot.usage.currency) : '--'} subtitle={snapshot.usage ? `${formatInteger(snapshot.usage.month_tokens)} Tokens` : '等待用量接口'} />
      </section>

      <section className="card">
        <div className="section-title"><h2>模型使用情况</h2><span>{snapshot.usage ? `${snapshot.usage.model_usages.length} 个模型` : '未获取'}</span></div>
        {snapshot.usage?.model_usages?.length ? snapshot.usage.model_usages.map((item) => (
          <div className="model-row" key={item.model}>
            <div className="model-icon">▣</div>
            <div>
              <b>{item.model}</b>
              <p>{formatInteger(item.total_tokens)} Tokens</p>
            </div>
            <div className="model-right">
              <b>{formatCurrency(item.amount, item.currency)}</b>
              <p>入 {formatInteger(item.input_tokens)} · 出 {formatInteger(item.output_tokens)} · {formatInteger(item.request_count)} 次</p>
            </div>
          </div>
        )) : <p className="muted">{snapshot.usage_error || '请填写 Platform Authorization 后刷新。'}</p>}
      </section>

      <section className="card">
        <div className="section-title"><h2>近 7 日用量</h2><span>Tokens</span></div>
        <div className="chart">
          {dailyUsages.map((item, index) => (
            <div className="bar-wrap" key={`${item.label}-${index}`}>
              <small>{compactTokens(item.total_tokens)}</small>
              <div className="bar" style={{ height: item.total_tokens > 0 ? Math.max(18, 92 * item.total_tokens / maxTokens) : 18, opacity: item.total_tokens > 0 ? 0.9 : 0.2 }} />
              <span>{item.label}</span>
            </div>
          ))}
        </div>
        {!snapshot.usage && <p className="muted">{snapshot.usage_error || '等待用量接口返回。'}</p>}
      </section>

      {snapshot.last_error && <section className="error">{snapshot.last_error}</section>}

      {settingsOpen && (
        <div className="modal-backdrop">
          <section className="settings-modal">
            <h2>设置</h2>
            <label>DeepSeek API Key / SK</label>
            <input type="password" value={config.api_key} onChange={(event) => setConfig({ ...config, api_key: event.target.value })} placeholder="sk-..." />
            <label>Platform Authorization</label>
            <input type="password" value={config.platform_authorization} onChange={(event) => setConfig({ ...config, platform_authorization: event.target.value })} placeholder="Bearer ... 或直接填写 token" />
            <p className="muted">用量接口只需要 Request Headers Authorization。如果只填 token，会自动补 Bearer。</p>
            <button type="button" onClick={() => readPlatformAuthorizationFromBrowser()} disabled={readingBrowserToken}>
              {readingBrowserToken ? '读取中...' : '从浏览器读取 Authorization'}
            </button>
            {browserTokenStatus && <p className="muted">{browserTokenStatus}</p>}
            <label>刷新间隔</label>
            <select value={config.refresh_interval_seconds} onChange={(event) => setConfig({ ...config, refresh_interval_seconds: Number(event.target.value) })}>
              {intervals.map((value) => <option value={value} key={value}>{value / 60} 分钟</option>)}
            </select>
            <div className="modal-actions">
              <button onClick={() => setSettingsOpen(false)}>取消</button>
              <button onClick={saveConfig}>保存并刷新</button>
            </div>
          </section>
        </div>
      )}
    </main>
  )
}

function Metric({ title, value, subtitle }: { title: string; value: string; subtitle: string }) {
  return <section className="metric"><span>{title}</span><b>{value}</b><small>{subtitle}</small></section>
}

createRoot(document.getElementById('root')!).render(<App />)
