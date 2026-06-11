import React, { useEffect, useMemo, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { invoke } from '@tauri-apps/api/core'
import { getCurrentWindow } from '@tauri-apps/api/window'
import {
  AlertTriangle,
  BarChart3,
  Bolt,
  Brain,
  CalendarDays,
  CreditCard,
  ExternalLink,
  KeyRound,
  RefreshCw,
  Settings,
  Sparkles,
  SunMedium,
  X,
} from 'lucide-react'
import {
  Bar,
  BarChart,
  CartesianGrid,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
  type TooltipContentProps,
} from 'recharts'
import { Button } from './components/ui/button'
import { Card } from './components/ui/card'
import { Dialog } from './components/ui/dialog'
import { cn } from './lib/utils'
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

type StatusInfo = {
  label: string
  shortLabel: string
  dotClass: string
  textClass: string
}

type TauriWindow = Window &
  typeof globalThis & {
    __TAURI_INTERNALS__?: {
      invoke?: unknown
    }
  }

const intervals = [60, 300, 900, 1800]
const defaultConfig: AppConfig = { api_key: '', platform_authorization: '', refresh_interval_seconds: 300 }
const previewConfigStorageKey = 'deepseek-monitor-preview-config'

// 普通浏览器预览没有 Tauri invoke，先做能力判断再决定走本地命令还是预览降级。
function canUseTauriInvoke() {
  return typeof (window as TauriWindow).__TAURI_INTERNALS__?.invoke === 'function'
}

// 预览模式用 localStorage 保存表单，方便只调 UI 时不依赖桌面壳。
function loadPreviewConfig() {
  try {
    const rawConfig = window.localStorage.getItem(previewConfigStorageKey)
    return rawConfig ? ({ ...defaultConfig, ...JSON.parse(rawConfig) } as AppConfig) : defaultConfig
  } catch {
    return defaultConfig
  }
}

function savePreviewConfig(config: AppConfig) {
  try {
    window.localStorage.setItem(previewConfigStorageKey, JSON.stringify(config))
  } catch {
    // 浏览器预览保存失败不影响 Tauri 正式版，只做静默降级。
  }
}

function formatCurrency(value: number, currency = 'CNY') {
  return new Intl.NumberFormat('zh-CN', {
    style: 'currency',
    currency,
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  }).format(Number.isFinite(value) ? value : 0)
}

function formatInteger(value: number) {
  return new Intl.NumberFormat('zh-CN').format(Number.isFinite(value) ? value : 0)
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

// 没有用量数据时仍然给图表稳定的 7 天占位，避免布局高度跳动。
function chartFallback(): DailyUsage[] {
  return Array.from({ length: 7 }, () => ({
    amount: 0,
    date: '',
    label: '--',
    total_tokens: 0,
  }))
}

function App() {
  const [config, setConfig] = useState<AppConfig>(defaultConfig)
  const [snapshot, setSnapshot] = useState<Snapshot>({})
  const [loading, setLoading] = useState(false)
  const [readingBrowserToken, setReadingBrowserToken] = useState(false)
  const [browserTokenStatus, setBrowserTokenStatus] = useState('')
  const [settingsOpen, setSettingsOpen] = useState(false)

  // 配置在 Tauri 里来自 Rust 命令，浏览器预览则使用本地缓存。
  async function loadConfig() {
    if (!canUseTauriInvoke()) {
      const previewConfig = loadPreviewConfig()
      setConfig(previewConfig)
      return previewConfig
    }

    const value = await invoke<AppConfig>('load_config')
    setConfig(value)
    return value
  }

  // 手动刷新只在桌面壳中请求真实接口，避免浏览器预览环境报 invoke 未定义。
  async function refresh() {
    if (!canUseTauriInvoke()) return

    setLoading(true)
    try {
      const value = await invoke<Snapshot>('refresh_now')
      setSnapshot(value)
    } finally {
      setLoading(false)
    }
  }

  // 保存后立即刷新，让设置弹窗关闭时主界面展示最新余额和用量。
  async function saveConfig() {
    if (!canUseTauriInvoke()) {
      savePreviewConfig(config)
      setSettingsOpen(false)
      return
    }

    await invoke('save_config', { config })
    await refresh()
    setSettingsOpen(false)
  }

  function closeApp() {
    if (canUseTauriInvoke()) {
      void getCurrentWindow().close()
      return
    }

    window.close()
  }

  // Windows 版从 Chrome/Edge 本地存储里提取 Platform token，自动读取时失败不打扰用户。
  async function readPlatformAuthorizationFromBrowser(options: { automatic?: boolean; baseConfig?: AppConfig } = {}) {
    if (readingBrowserToken) return
    setReadingBrowserToken(true)
    if (!options.automatic) setBrowserTokenStatus('正在从浏览器读取...')

    try {
      if (!canUseTauriInvoke()) {
        if (!options.automatic) {
          setBrowserTokenStatus('当前是浏览器预览模式，无法读取本机浏览器 Authorization。请在 Windows/Tauri 应用中使用此功能，或手动填写。')
        }
        return
      }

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

  // 启动时先载入配置，再尝试自动读取浏览器 token，最后刷新主界面数据。
  useEffect(() => {
    loadConfig().then((loadedConfig) => {
      void readPlatformAuthorizationFromBrowser({ automatic: true, baseConfig: loadedConfig })
      void refresh()
    })
  }, [])

  // 刷新间隔最小限制在 60 秒，避免误配置导致接口被高频调用。
  useEffect(() => {
    const timer = window.setInterval(refresh, Math.max(config.refresh_interval_seconds, 60) * 1000)
    return () => window.clearInterval(timer)
  }, [config.refresh_interval_seconds])

  const primaryBalance = snapshot.balance?.balance_infos?.[0]
  const currency = primaryBalance?.currency?.toUpperCase() || snapshot.usage?.currency || 'CNY'
  const dailyUsages = snapshot.usage?.daily_usages?.length ? snapshot.usage.daily_usages : chartFallback()
  const weeklyTokens = dailyUsages.reduce((total, item) => total + item.total_tokens, 0)
  const maxModelTokens = Math.max(1, ...(snapshot.usage?.model_usages ?? []).map((item) => item.total_tokens))

  const status = useMemo<StatusInfo>(() => {
    if (!config.api_key) {
      return {
        dotClass: 'bg-amber-300 shadow-[0_0_14px_rgba(252,211,77,0.7)]',
        label: '未配置 API Key',
        shortLabel: '未配置',
        textClass: 'text-amber-100',
      }
    }

    if (!snapshot.balance) {
      return {
        dotClass: 'bg-white/70 shadow-[0_0_14px_rgba(255,255,255,0.45)]',
        label: '等待刷新',
        shortLabel: '刷新中',
        textClass: 'text-white/80',
      }
    }

    return snapshot.balance.is_available
      ? {
          dotClass: 'bg-emerald-300 shadow-[0_0_14px_rgba(110,231,183,0.75)]',
          label: '账户可用',
          shortLabel: '可用',
          textClass: 'text-emerald-100',
        }
      : {
          dotClass: 'bg-red-300 shadow-[0_0_14px_rgba(252,165,165,0.75)]',
          label: '账户不可用',
          shortLabel: '不可用',
          textClass: 'text-red-100',
        }
  }, [config.api_key, snapshot.balance])

  return (
    <main className="h-screen overflow-hidden bg-[#08202b] text-white">
      <div className="relative h-full overflow-hidden p-2">
        <div className="absolute inset-0 bg-[linear-gradient(135deg,#0b4056_0%,#136069_33%,#d6b962_68%,#071c2c_100%)]" />
        <div className="absolute inset-0 bg-[radial-gradient(circle_at_18%_16%,rgba(82,214,255,0.30),transparent_34%),radial-gradient(circle_at_88%_18%,rgba(255,230,142,0.38),transparent_35%),linear-gradient(145deg,rgba(255,255,255,0.22),transparent_44%,rgba(75,172,255,0.18))]" />

        <div className="relative mx-auto flex h-full w-full max-w-[440px] flex-col rounded-[30px] border border-white/40 bg-white/10 p-3 shadow-[0_24px_70px_rgba(14,32,50,0.38)] backdrop-blur-2xl">
          <Header loading={loading} onClose={closeApp} onRefresh={refresh} onSettings={() => setSettingsOpen(true)} status={status} snapshot={snapshot} />

          <div className="glass-scroll min-h-0 flex-1 overflow-y-auto pr-1">
            <BalancePanel currency={currency} primaryBalance={primaryBalance} status={status} snapshot={snapshot} />

            <ModelUsagePanel maxTokens={maxModelTokens} snapshot={snapshot} />

            <TrendPanel dailyUsages={dailyUsages} snapshot={snapshot} weeklyTokens={weeklyTokens} />

            {snapshot.last_error && (
              <div className="mt-3 flex gap-2 rounded-[16px] border border-red-300/24 bg-red-500/16 p-3 text-xs font-medium text-red-50">
                <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-red-200" />
                <span>{snapshot.last_error}</span>
              </div>
            )}
          </div>

          <footer className="mt-2 flex shrink-0 items-center justify-between text-xs font-medium text-white/72">
            <a className="inline-flex items-center gap-1 transition hover:text-white" href="https://platform.deepseek.com/usage">
              DeepSeek 控制台
              <ExternalLink className="h-3.5 w-3.5" />
            </a>
            <button className="transition hover:text-white" onClick={closeApp} type="button">
              关闭
            </button>
          </footer>
        </div>
      </div>

      <SettingsDialog
        browserTokenStatus={browserTokenStatus}
        config={config}
        onConfigChange={setConfig}
        onOpenChange={setSettingsOpen}
        onReadBrowserToken={() => readPlatformAuthorizationFromBrowser()}
        onSave={saveConfig}
        open={settingsOpen}
        readingBrowserToken={readingBrowserToken}
      />
    </main>
  )
}

function Header({
  loading,
  onClose,
  onRefresh,
  onSettings,
  snapshot,
  status,
}: {
  loading: boolean
  onClose: () => void
  onRefresh: () => void
  onSettings: () => void
  snapshot: Snapshot
  status: StatusInfo
}) {
  return (
    <header className="mb-2.5 flex shrink-0 items-center gap-3">
      <div className="grid h-10 w-10 shrink-0 place-items-center rounded-[13px] bg-gradient-to-br from-blue-500 to-cyan-300 shadow-[0_10px_24px_rgba(59,130,246,0.48)]">
        <Sparkles className="h-5.5 w-5.5 text-white" />
      </div>

      <div className="min-w-0 flex-1">
        <h1 className="truncate text-[22px] font-extrabold leading-tight tracking-normal text-white">DeepSeek Monitor</h1>
        <div className="mt-1 flex items-center gap-1.5 truncate text-[11px] font-medium text-white/72">
          <span className={cn('h-1.5 w-1.5 shrink-0 rounded-full', status.dotClass)} />
          <span>{status.label}</span>
          <span>·</span>
          <span className="truncate">{snapshot.last_refresh_at || '尚未刷新'}</span>
        </div>
      </div>

      <div className="flex shrink-0 items-center gap-1.5">
        <Button aria-label="立即刷新" disabled={loading} onClick={onRefresh} size="iconLg" type="button" variant="default">
          <RefreshCw className={cn('h-5 w-5', loading && 'animate-spin')} />
        </Button>
        <Button aria-label="设置" onClick={onSettings} size="iconLg" type="button" variant="default">
          <Settings className="h-5 w-5" />
        </Button>
        <Button aria-label="关闭" onClick={onClose} size="iconLg" type="button" variant="default">
          <X className="h-5 w-5" />
        </Button>
      </div>
    </header>
  )
}

function BalancePanel({
  currency,
  primaryBalance,
  snapshot,
  status,
}: {
  currency: string
  primaryBalance?: BalanceInfo
  snapshot: Snapshot
  status: StatusInfo
}) {
  return (
    <Card className="p-3.5">
      <div className="mb-3 flex items-center justify-between gap-3">
        <div className="flex items-center gap-2 text-base font-bold">
          <CreditCard className="h-5 w-5 text-white" />
          <span>账户余额</span>
        </div>
        <div className="inline-flex items-center gap-2 rounded-full border border-white/16 bg-white/10 px-3 py-1.5">
          <span className={cn('h-2 w-2 rounded-full', status.dotClass)} />
          <span className={cn('text-sm font-bold', status.textClass)}>{status.shortLabel}</span>
        </div>
      </div>

      <div className="mb-3 truncate bg-gradient-to-b from-white to-blue-300 bg-clip-text text-[38px] font-black leading-none tracking-normal text-transparent drop-shadow-[0_8px_16px_rgba(59,130,246,0.35)]">
        {primaryBalance ? formatCurrency(Number(primaryBalance.total_balance), currency) : '未配置'}
      </div>

      {primaryBalance ? (
        <div className="mb-3 grid grid-cols-2 gap-2.5">
          <BalanceChip label="赠金" value={formatCurrency(Number(primaryBalance.granted_balance), currency)} />
          <BalanceChip label="充值" value={formatCurrency(Number(primaryBalance.topped_up_balance), currency)} />
        </div>
      ) : (
        <p className="mb-3 text-xs font-medium text-white/72">点击设置填写 DeepSeek API Key 后开始监控。</p>
      )}

      <div className="grid grid-cols-2 gap-3">
        <MetricCard
          icon={<SunMedium className="h-5 w-5" />}
          subtitle={snapshot.usage ? `${formatInteger(snapshot.usage.today_tokens)} Tokens` : '等待用量接口'}
          title="当日消耗"
          value={snapshot.usage ? formatCurrency(snapshot.usage.today_amount, snapshot.usage.currency) : '--'}
        />
        <MetricCard
          icon={<CalendarDays className="h-5 w-5" />}
          subtitle={snapshot.usage ? `${formatInteger(snapshot.usage.month_tokens)} Tokens` : '等待用量接口'}
          title="本月花费"
          value={snapshot.usage ? formatCurrency(snapshot.usage.month_amount, snapshot.usage.currency) : '--'}
        />
      </div>
    </Card>
  )
}

function BalanceChip({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-[14px] border border-white/12 bg-white/10 px-3 py-2">
      <span className="block text-[11px] font-medium text-white/62">{label}</span>
      <strong className="mt-1 block truncate text-xs font-bold text-white/92">{value}</strong>
    </div>
  )
}

function MetricCard({ icon, subtitle, title, value }: { icon: React.ReactNode; subtitle: string; title: string; value: string }) {
  return (
    <div className="rounded-[18px] border border-white/16 bg-white/12 p-2.5">
      <div className="mb-2 flex items-center gap-2 text-sm font-bold text-amber-300">
        {icon}
        <span>{title}</span>
      </div>
      <strong className="block truncate text-[24px] font-black leading-none tracking-normal text-amber-300">{value}</strong>
      <span className="mt-2 block truncate text-[10px] font-medium text-white/68">{subtitle}</span>
    </div>
  )
}

function ModelUsagePanel({ maxTokens, snapshot }: { maxTokens: number; snapshot: Snapshot }) {
  const usages = snapshot.usage?.model_usages ?? []

  return (
    <Card className="mt-2 p-3">
      <SectionTitle icon={<Bolt className="h-4.5 w-4.5" />} title="模型使用情况" trailing={snapshot.usage ? `${usages.length} 个模型` : '未获取'} />

      <div className="mt-2.5 space-y-2">
        {usages.length ? (
          usages.map((item) => <ModelRow item={item} key={item.model} maxTokens={maxTokens} />)
        ) : (
          <div className="flex gap-3 rounded-[18px] border border-white/14 bg-white/10 p-2.5">
            <div className="grid h-11 w-11 shrink-0 place-items-center rounded-full bg-white/12 text-cyan-200">
              <Bolt className="h-5 w-5" />
            </div>
            <div className="min-w-0 flex-1">
              <div className="font-bold text-white">暂无模型数据</div>
              <p className="mt-1 text-xs font-medium leading-relaxed text-white/68">
                {snapshot.usage_error || '请填写 Platform Authorization 后刷新。'}
              </p>
            </div>
          </div>
        )}
      </div>
    </Card>
  )
}

function ModelRow({ item, maxTokens }: { item: ModelUsage; maxTokens: number }) {
  const isPro = item.model.toLowerCase().includes('pro')
  const accentClass = isPro ? 'from-fuchsia-400 to-violet-500 shadow-fuchsia-400/36' : 'from-cyan-300 to-blue-500 shadow-cyan-300/36'
  const progress = Math.max(4, Math.round((item.total_tokens / maxTokens) * 100))

  return (
    <div className="flex gap-3 rounded-[18px] border border-white/14 bg-white/10 p-2.5">
      <div className={cn('grid h-[52px] w-[52px] shrink-0 place-items-center rounded-full bg-gradient-to-br shadow-lg', accentClass)}>
        {isPro ? <Brain className="h-6 w-6 text-white" /> : <Bolt className="h-6 w-6 fill-white text-white" />}
      </div>

      <div className="min-w-0 flex-1">
        <div className="flex items-baseline justify-between gap-3">
          <strong className="truncate text-[17px] font-extrabold text-white">{item.model}</strong>
          <strong className="shrink-0 text-sm font-extrabold text-white/94">{formatCurrency(item.amount, item.currency)}</strong>
        </div>

        <div className="mt-1 flex items-center justify-between gap-3 text-xs font-medium text-white/78">
          <span className="truncate">{formatInteger(item.total_tokens)} Tokens</span>
          <span className="shrink-0 text-white/58">{compactTokens(item.total_tokens)}</span>
        </div>

        <div className="mt-2 h-2 overflow-hidden rounded-full border border-white/14 bg-slate-950/22">
          <div
            className={cn('h-full rounded-full bg-gradient-to-r shadow-[0_0_12px_currentColor]', isPro ? 'from-fuchsia-400 to-violet-400 text-fuchsia-300' : 'from-blue-400 to-cyan-200 text-cyan-200')}
            style={{ width: `${progress}%` }}
          />
        </div>

        <div className="mt-2 truncate text-[10px] font-medium text-white/62">
          入 {formatInteger(item.input_tokens)} · 出 {formatInteger(item.output_tokens)} · {formatInteger(item.request_count)} 次
        </div>
      </div>
    </div>
  )
}

// Recharts 需要稳定的数据字段，这里把后端 daily_usages 转成图表专用结构。
function TrendPanel({ dailyUsages, snapshot, weeklyTokens }: { dailyUsages: DailyUsage[]; snapshot: Snapshot; weeklyTokens: number }) {
  const data = dailyUsages.map((item) => ({
    amount: item.amount,
    label: item.label,
    tokens: item.total_tokens,
    tokensLabel: compactTokens(item.total_tokens),
  }))

  return (
    <Card className="mt-2 p-3">
      <SectionTitle icon={<BarChart3 className="h-4.5 w-4.5" />} title="消耗趋势" trailing={`合计 ${compactTokens(weeklyTokens) || '0'}`} />

      <div className="mt-2.5 h-[104px]">
        <ResponsiveContainer height="100%" width="100%">
          <BarChart data={data} margin={{ bottom: 0, left: -24, right: 0, top: 18 }}>
            <defs>
              <linearGradient id="tokenGradient" x1="0" x2="0" y1="0" y2="1">
                <stop offset="0%" stopColor="#dbeafe" />
                <stop offset="42%" stopColor="#60a5fa" />
                <stop offset="100%" stopColor="#22d3ee" />
              </linearGradient>
            </defs>
            <CartesianGrid stroke="rgba(255,255,255,0.12)" strokeDasharray="3 8" vertical={false} />
            <XAxis axisLine={false} dataKey="label" tick={{ fill: 'rgba(255,255,255,0.78)', fontSize: 12, fontWeight: 600 }} tickLine={false} />
            <YAxis axisLine={false} hide tickLine={false} />
            <Tooltip content={<UsageTooltip />} cursor={{ fill: 'rgba(255,255,255,0.08)', radius: 8 }} />
            <Bar dataKey="tokens" fill="url(#tokenGradient)" maxBarSize={32} minPointSize={dailyUsages.some((item) => item.total_tokens > 0) ? 4 : 18} radius={[8, 8, 8, 8]} />
          </BarChart>
        </ResponsiveContainer>
      </div>

      {!snapshot.usage && <p className="mt-2 text-xs font-medium leading-relaxed text-white/68">{snapshot.usage_error || '等待用量接口返回。'}</p>}
    </Card>
  )
}

function UsageTooltip({ active, payload, label }: Partial<TooltipContentProps<number, string>>) {
  if (!active || !payload?.length) return null
  const tokens = Number(payload[0]?.value ?? 0)
  const amount = Number(payload[0]?.payload?.amount ?? 0)

  return (
    <div className="rounded-[14px] border border-white/18 bg-slate-950/78 px-3 py-2 text-xs text-white shadow-xl backdrop-blur-xl">
      <div className="font-bold">{label}</div>
      <div className="mt-1 text-white/72">{formatInteger(tokens)} Tokens</div>
      <div className="text-white/72">{formatCurrency(amount)}</div>
    </div>
  )
}

function SectionTitle({ icon, title, trailing }: { icon: React.ReactNode; title: string; trailing: string }) {
  return (
    <div className="flex items-center gap-2">
      <span className="text-cyan-200">{icon}</span>
      <h2 className="text-[15px] font-extrabold text-white">{title}</h2>
      <span className="ml-auto text-xs font-bold text-white/72">{trailing}</span>
    </div>
  )
}

function SettingsDialog({
  browserTokenStatus,
  config,
  onConfigChange,
  onOpenChange,
  onReadBrowserToken,
  onSave,
  open,
  readingBrowserToken,
}: {
  browserTokenStatus: string
  config: AppConfig
  onConfigChange: (config: AppConfig) => void
  onOpenChange: (open: boolean) => void
  onReadBrowserToken: () => void
  onSave: () => void
  open: boolean
  readingBrowserToken: boolean
}) {
  return (
    <Dialog onOpenChange={onOpenChange} open={open} title="设置">
      <div className="space-y-4">
        <Field icon={<KeyRound className="h-4 w-4" />} label="DeepSeek API Key / SK">
          <input
            className="field-input"
            onChange={(event) => onConfigChange({ ...config, api_key: event.target.value })}
            placeholder="sk-..."
            type="password"
            value={config.api_key}
          />
        </Field>

        <Field icon={<CreditCard className="h-4 w-4" />} label="Platform Authorization">
          <input
            className="field-input"
            onChange={(event) => onConfigChange({ ...config, platform_authorization: event.target.value })}
            placeholder="Bearer ... 或直接填写 token"
            type="password"
            value={config.platform_authorization}
          />
          <p className="mt-2 text-[11px] font-medium leading-relaxed text-white/60">用量接口只需要 Request Headers Authorization。如果只填 token，会自动补 Bearer。</p>
        </Field>

        <Button disabled={readingBrowserToken} onClick={onReadBrowserToken} type="button" variant="default">
          <Sparkles className="h-4 w-4" />
          {readingBrowserToken ? '读取中...' : '从浏览器读取 Authorization'}
        </Button>

        {browserTokenStatus && (
          <p className={cn('rounded-[14px] border px-3 py-2 text-xs font-medium', browserTokenStatus.startsWith('已读取') ? 'border-emerald-300/24 bg-emerald-400/12 text-emerald-100' : 'border-red-300/24 bg-red-400/12 text-red-100')}>
            {browserTokenStatus}
          </p>
        )}

        <Field icon={<RefreshCw className="h-4 w-4" />} label="刷新间隔">
          <select
            className="field-input"
            onChange={(event) => onConfigChange({ ...config, refresh_interval_seconds: Number(event.target.value) })}
            value={config.refresh_interval_seconds}
          >
            {intervals.map((value) => (
              <option key={value} value={value}>
                {value / 60} 分钟
              </option>
            ))}
          </select>
        </Field>

        <div className="flex justify-end gap-2 pt-1">
          <Button onClick={() => onOpenChange(false)} type="button" variant="ghost">
            取消
          </Button>
          <Button onClick={onSave} type="button" variant="primary">
            保存并刷新
          </Button>
        </div>
      </div>
    </Dialog>
  )
}

function Field({ children, icon, label }: { children: React.ReactNode; icon: React.ReactNode; label: string }) {
  return (
    <label className="block">
      <span className="mb-2 flex items-center gap-2 text-xs font-bold text-white/74">
        {icon}
        {label}
      </span>
      {children}
    </label>
  )
}

createRoot(document.getElementById('root')!).render(<App />)
