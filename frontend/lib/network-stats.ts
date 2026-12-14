import { setTimeout as delay } from 'node:timers/promises'

const BEACON = 'https://beaconcha.in/api/v1'
const GH = 'https://api.github.com/repos'
const HEADERS: Record<string, string> = { Accept: 'application/json', 'User-Agent': 'eth2-quickstart' }
// Build-time only (server component during static export); never inlined into client JS.
const GH_HEADERS: Record<string, string> = process.env.GITHUB_TOKEN ? { ...HEADERS, Authorization: `Bearer ${process.env.GITHUB_TOKEN}` } : HEADERS
const REPOS: ReadonlyArray<readonly [string, string]> = [
  ['ethereum/go-ethereum', 'Geth'], ['paradigmxyz/reth', 'Reth'],
  ['ledgerwatch/erigon', 'Erigon'], ['NethermindEth/nethermind', 'Nethermind'],
  ['hyperledger/besu', 'Besu'], ['status-im/nimbus-eth1', 'Nimbus-EL'],
  ['prysmaticlabs/prysm', 'Prysm'], ['sigp/lighthouse', 'Lighthouse'],
  ['ConsenSys/teku', 'Teku'], ['status-im/nimbus-eth2', 'Nimbus-CL'],
  ['ChainSafe/lodestar', 'Lodestar'], ['grandinetech/grandine', 'Grandine'],
]

type Cred = '0x00' | '0x01' | '0x02' | 'unknown'
type Rec = Record<string, unknown>

async function fetchJson<T>(url: string, cacheable: boolean): Promise<{ data: T | null; limited: boolean; error?: string }> {
  try {
    const init: RequestInit = {
      headers: url.startsWith(GH) ? GH_HEADERS : HEADERS,
      signal: AbortSignal.timeout(8000),
      cache: cacheable ? 'force-cache' : 'no-store',
    }
    const res = await fetch(url, init)
    if (res.status === 429 || res.status === 403) {
      return { data: null, limited: true, error: 'rate_limited' }
    }
    if (!res.ok) return { data: null, limited: false, error: `HTTP ${res.status}` }
    return { data: (await res.json()) as T, limited: false }
  } catch (e) {
    return { data: null, limited: false, error: e instanceof Error ? e.message : 'fetch_failed' }
  }
}

const toCred = (raw: unknown): Cred => {
  const p = typeof raw === 'string' ? raw.slice(0, 4).toLowerCase() : ''
  return p === '0x00' || p === '0x01' || p === '0x02' ? p : 'unknown'
}

function parseQuery(params: URLSearchParams): { q: string | null; bad: boolean } {
  const idx = params.get('index')?.trim()
  const pk = params.get('pubkey')?.trim()
  if (idx) return /^\d{1,10}$/.test(idx) ? { q: idx, bad: false } : { q: null, bad: true }
  if (pk) return /^0x[0-9a-fA-F]{96}$/.test(pk) ? { q: pk, bad: false } : { q: null, bad: true }
  return { q: null, bad: false }
}

export async function getNetworkStats(params = new URLSearchParams()) {
  const fetchedAt = new Date().toISOString()
  const source_errors: Record<string, string> = {}
  const { q: valQuery, bad: valInvalid } = parseQuery(params)

  let epoch: { current: number; finalized: number; participation: number } | null = null
  let queue: { entering: number; exiting: number; churn: number } | null = null
  let spec: { fork: string; maxEffectiveBalance: string; maxConsolidations: string } | null = null
  let beaconLim = false
  let vc = 0

  const eRes = await fetchJson<{ data?: Rec }>(`${BEACON}/epoch/latest`, true)
  if (eRes.limited) { beaconLim = true; source_errors.epoch = 'rate_limited' }
  else if (eRes.data?.data) {
    const d = eRes.data.data
    const current = Number(d.epoch ?? 0)
    vc = Number(d.validatorscount ?? 0)
    epoch = { current, finalized: typeof d.finalized === 'number' ? d.finalized : Math.max(0, current - 2), participation: Number(d.globalparticipationrate ?? 0) }
  } else source_errors.epoch = eRes.error ?? 'unavailable'
  if (!beaconLim) {
    await delay(1000)
    const [qRes, sRes] = await Promise.all([fetchJson<{ data?: Rec }>(`${BEACON}/validators/queue`, true), fetchJson<{ data?: Rec }>(`${BEACON}/config/spec`, true)])
    if (qRes.limited || sRes.limited) beaconLim = true
    if (qRes.data?.data) {
      const q = qRes.data.data
      const n = Number(q.validatorscount ?? vc)
      queue = { entering: Number(q.beaconchain_entering ?? 0), exiting: Number(q.beaconchain_exiting ?? 0), churn: typeof q.churn === 'number' ? q.churn : n > 0 ? Math.max(4, Math.floor(n / 65536)) : 0 }
    } else source_errors.queue = qRes.error ?? 'unavailable'
    if (sRes.data?.data) {
      const s = sRes.data.data
      const electra = s.MAX_CONSOLIDATION_REQUESTS_PER_PAYLOAD != null || s.MAX_EFFECTIVE_BALANCE_ELECTRA != null
      spec = { fork: String(s.FORK_NAME ?? (electra ? 'Pectra (Electra)' : s.CONFIG_NAME ?? 'mainnet')), maxEffectiveBalance: String(s.MAX_EFFECTIVE_BALANCE_ELECTRA ?? s.MAX_EFFECTIVE_BALANCE ?? 'unknown'), maxConsolidations: String(s.MAX_CONSOLIDATION_REQUESTS_PER_PAYLOAD ?? 'unknown') }
    } else source_errors.spec = sRes.error ?? 'unavailable'
  } else { source_errors.queue = 'rate_limited'; source_errors.spec = 'rate_limited' }

  const clients: Array<{ name: string; version: string; date: string | null }> = []
  let ghLim = false
  for (const [repo, name] of REPOS) {
    if (ghLim) { clients.push({ name, version: 'rate_limited', date: null }); continue }
    await delay(1000)
    const r = await fetchJson<{ tag_name?: string; published_at?: string }>(`${GH}/${repo}/releases/latest`, true)
    if (r.limited) { ghLim = true; source_errors.clients = 'rate_limited'; clients.push({ name, version: 'rate_limited', date: null }) }
    else if (r.data?.tag_name) clients.push({ name, version: r.data.tag_name, date: r.data.published_at ?? null })
    else { source_errors[`client_${name}`] = r.error ?? 'unavailable'; clients.push({ name, version: 'unavailable', date: null }) }
  }

  let validator: { credentialType: Cred; status: string; balance: string; pendingChanges: string[]; mismatch: boolean; sources: string[]; fetchedAt: string } | undefined
  if (valInvalid) source_errors.validator = 'Invalid validator index or pubkey format'
  else if (valQuery && !beaconLim) {
    const enc = encodeURIComponent(valQuery)
    const [s1, s2] = await Promise.all([fetchJson<{ data?: Rec | Rec[] }>(`${BEACON}/validator/${enc}`, false), fetchJson<{ data?: Rec[] }>(`${BEACON}/validator/${enc}/deposits`, false)])
    const v = Array.isArray(s1.data?.data) ? s1.data.data[0] : s1.data?.data
    const deps = Array.isArray(s2.data?.data) ? s2.data.data : null
    if (v) {
      const c1 = toCred(v.withdrawalcredentials)
      const c2 = deps?.length ? toCred(deps[deps.length - 1]?.withdrawal_credentials) : null
      const mismatch = c2 !== null && c1 !== 'unknown' && c2 !== 'unknown' && c1 !== c2
      const status = String(v.status ?? 'unknown')
      validator = {
        credentialType: c1, status, mismatch, fetchedAt,
        balance: typeof v.balance === 'number' ? `${(v.balance / 1e9).toFixed(4)} ETH` : 'unknown',
        pendingChanges: status.includes('pending') || status.includes('exiting') ? [status] : [],
        sources: c2 !== null ? [`beaconcha.in/validator:${c1}`, `beaconcha.in/deposits:${c2}${mismatch ? ' (mismatch)' : ' (agreed)'}`] : [`beaconcha.in/validator:${c1}`],
      }
      if (!deps && s2.error) source_errors.validator_deposits = s2.error
    } else source_errors.validator = s1.limited ? 'rate_limited' : 'Validator lookup unavailable'
  } else if (valQuery) source_errors.validator = 'rate_limited'

  return { fetchedAt, epoch, queue, spec, clients, validator, source_errors }
}
