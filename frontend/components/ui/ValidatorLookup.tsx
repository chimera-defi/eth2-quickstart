'use client'

import { useState } from 'react'

interface ValidatorResult {
  credentialType: '0x00' | '0x01' | '0x02' | 'unknown'
  status: string
  balance: string
  pendingChanges: string[]
  mismatch: boolean
  sources: string[]
  fetchedAt: string
}

export function ValidatorLookup() {
  const [query, setQuery] = useState('')
  const [result, setResult] = useState<ValidatorResult | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(false)

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault()
    const q = query.trim()
    if (!q) return
    setLoading(true)
    setResult(null)
    setError(null)
    try {
      const param = q.startsWith('0x') ? `pubkey=${encodeURIComponent(q)}` : `index=${encodeURIComponent(q)}`
      const res = await fetch(`/api/network-stats?${param}`)
      if (res.status === 404 || res.status === 503) {
        setError('Validator lookup is temporarily unavailable — the API is deploying. Try again shortly.')
        return
      }
      const data = await res.json()
      if (data.source_errors?.validator) {
        setError(data.source_errors.validator)
      } else if (data.validator) {
        setResult(data.validator)
      } else {
        setError('Validator not found')
      }
    } catch {
      setError('Request failed — check your connection')
    } finally {
      setLoading(false)
    }
  }

  return (
    <div>
      <form onSubmit={handleSubmit} className="flex flex-col sm:flex-row gap-2">
        <input
          type="text"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder="Validator index (e.g. 12345) or 0x pubkey"
          aria-label="Validator index or pubkey"
          className="flex-1 rounded-lg border border-border bg-background px-3 py-2 font-mono text-xs text-foreground placeholder:text-muted-foreground"
        />
        <button
          type="submit"
          disabled={loading}
          className="rounded-lg bg-primary px-4 py-2 text-xs font-medium text-primary-foreground hover:opacity-90 disabled:opacity-50"
        >
          {loading ? 'Looking up…' : 'Look up'}
        </button>
      </form>
      {error && <p className="mt-3 text-xs text-red-400">{error}</p>}
      {result && (
        <dl className="mt-4 grid grid-cols-2 sm:grid-cols-4 gap-3 text-xs">
          <div><dt className="text-muted-foreground">Credential</dt><dd className="font-mono text-foreground">{result.credentialType}</dd></div>
          <div><dt className="text-muted-foreground">Status</dt><dd className="font-mono text-foreground">{result.status}</dd></div>
          <div><dt className="text-muted-foreground">Balance</dt><dd className="font-mono text-foreground">{result.balance}</dd></div>
          <div><dt className="text-muted-foreground">Pending</dt><dd className="font-mono text-foreground">{result.pendingChanges.join(', ') || 'None'}</dd></div>
          {result.mismatch && (
            <p className="col-span-full rounded-md border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-amber-400">
              Source mismatch: {result.sources.join(' vs ')}
            </p>
          )}
          <p className="col-span-full text-muted-foreground">
            Sources: {result.sources.join(', ')} · fetched {new Date(result.fetchedAt).toLocaleTimeString()}
          </p>
        </dl>
      )}
    </div>
  )
}
