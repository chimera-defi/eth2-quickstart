/** @jest-environment node */
import { GET } from '@/app/api/network-stats/route'

const jsonRes = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

describe('GET /api/network-stats', () => {
  const origFetch = global.fetch
  afterEach(() => { global.fetch = origFetch })

  it('stops on GitHub 429 and marks remaining clients rate_limited', async () => {
    let ghCalls = 0
    global.fetch = jest.fn(async (input: RequestInfo | URL) => {
      const u = String(input)
      if (u.includes('/epoch/latest')) return jsonRes({ data: { epoch: 300, globalparticipationrate: 0.99, validatorscount: 1000000 } })
      if (u.includes('/validators/queue')) return jsonRes({ data: { beaconchain_entering: 10, beaconchain_exiting: 2 } })
      if (u.includes('/config/spec')) return jsonRes({ data: { MAX_EFFECTIVE_BALANCE_ELECTRA: '2048000000000', MAX_CONSOLIDATION_REQUESTS_PER_PAYLOAD: '2' } })
      return ++ghCalls === 1 ? jsonRes({ tag_name: 'v1.15.0', published_at: '2026-12-01T00:00:00Z' }) : jsonRes({}, 429)
    }) as typeof fetch
    const res = await GET(new Request('http://localhost/api/network-stats'))
    const data = await res.json()
    expect(ghCalls).toBe(2)
    expect(data.clients[0]).toEqual({ name: 'Geth', version: 'v1.15.0', date: '2026-12-01T00:00:00Z' })
    expect(data.clients[1].version).toBe('rate_limited')
    expect(res.headers.get('Cache-Control')).toContain('s-maxage=300')
  })

  it('returns required top-level shape (smoke check)', async () => {
    global.fetch = jest.fn(async (input: RequestInfo | URL) => {
      const u = String(input)
      if (u.includes('/epoch/latest')) return jsonRes({ data: { epoch: 1, globalparticipationrate: 0.99, validatorscount: 1000000 } })
      if (u.includes('/validators/queue')) return jsonRes({ data: { beaconchain_entering: 0, beaconchain_exiting: 0 } })
      if (u.includes('/config/spec')) return jsonRes({ data: { MAX_EFFECTIVE_BALANCE_ELECTRA: '2048000000000', MAX_CONSOLIDATION_REQUESTS_PER_PAYLOAD: '2' } })
      return jsonRes({ tag_name: 'v1.0.0', published_at: '2026-01-01T00:00:00Z' })
    }) as typeof fetch
    const res = await GET(new Request('http://localhost/api/network-stats'))
    expect(res.status).toBe(200)
    const data = await res.json()
    expect(data).toHaveProperty('fetchedAt')
    expect(Array.isArray(data.clients)).toBe(true)
    expect(data.clients.length).toBeGreaterThan(0)
    expect(data.clients[0]).toHaveProperty('name')
    expect(data.clients[0]).toHaveProperty('version')
    expect(data).toHaveProperty('epoch')
    expect(data).toHaveProperty('queue')
    expect(typeof data.queue.entering).toBe('number')
    expect(res.headers.get('Cache-Control')).toContain('s-maxage=300')
  })

  it('cross-checks validator credentials, flags mismatch, and never leaks invalid query', async () => {
    global.fetch = jest.fn(async (input: RequestInfo | URL) => {
      const u = String(input)
      if (u.includes('/deposits')) return jsonRes({ data: [{ withdrawal_credentials: '0x00aaaa' }] })
      if (u.includes('/validator/')) return jsonRes({ data: { validatorindex: 42, withdrawalcredentials: '0x01bbbb', status: 'active_online', balance: 32000000000 } })
      return jsonRes({ data: {} })
    }) as typeof fetch
    const res = await GET(new Request('http://localhost/api/network-stats?index=42'))
    const data = await res.json()
    expect(res.headers.get('Cache-Control')).toBe('no-store')
    expect(data.validator.mismatch).toBe(true)
    expect(data.validator.index).toBeUndefined()
    expect(data.validator.sources.join(' ')).not.toContain('42')
    const bad = await (await GET(new Request('http://localhost/api/network-stats?index=secret_bad_id'))).json()
    expect(bad.validator).toBeUndefined()
    expect(bad.source_errors.validator).not.toContain('secret_bad_id')
  })
})
