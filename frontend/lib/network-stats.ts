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

export async function getNetworkStats() {
  const fetchedAt = new Date().toISOString()
  const source_errors: Record<string, string> = {}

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

  return { fetchedAt, epoch, queue, spec, clients, source_errors }
}
