import { ChevronDown } from 'lucide-react'

export interface VerifiedBoxProps { title: string; fetchedAt: string | null; error?: string; snapshot?: boolean; defaultOpen?: boolean; children: React.ReactNode }

function formatAge(iso: string): { label: string; isStale: boolean } | null {
  const ts = Date.parse(iso)
  if (Number.isNaN(ts)) return null
  const ageMs = Math.max(0, Date.now() - ts)
  const mins = Math.floor(ageMs / 60_000)
  const label = mins < 1 ? 'just now' : mins < 60 ? `${mins} min ago` : `${Math.floor(mins / 60)} hr ago`
  return { label, isStale: ageMs > 600_000 }
}

const BADGE = {
  snapshot: ['Snapshot', 'bg-muted text-muted-foreground border-border'],
  live: ['Live', 'bg-emerald-500/15 text-emerald-400 border-emerald-500/30'],
  stale: ['Stale', 'bg-amber-500/15 text-amber-400 border-amber-500/30'],
  unavailable: ['Unavailable', 'bg-red-500/15 text-red-400 border-red-500/30'],
} as const

export function VerifiedBox({ title, fetchedAt, error, snapshot, defaultOpen = false, children }: VerifiedBoxProps) {
  const timing = !error && fetchedAt ? formatAge(fetchedAt) : null
  const status = error || !timing ? 'unavailable' : snapshot ? 'snapshot' : timing.isStale ? 'stale' : 'live'
  const [badgeText, badgeStyle] = BADGE[status]

  return (
    <details open={defaultOpen} className="group rounded-xl border border-border bg-muted/20">
      <summary className="flex cursor-pointer list-none items-center justify-between gap-3 px-4 py-3 text-sm font-medium text-foreground marker:content-none [&::-webkit-details-marker]:hidden">
        <span>{title}</span>
        <span className="flex items-center gap-2 shrink-0">
          {timing && !snapshot && <span className="font-mono text-xs text-muted-foreground">{timing.label}</span>}
          <span className={`inline-flex items-center rounded-md border px-2 py-0.5 font-mono text-xs font-medium ${badgeStyle}`}>
            {badgeText}
          </span>
          <ChevronDown className="h-4 w-4 text-muted-foreground transition-transform group-open:rotate-180" aria-hidden="true" />
        </span>
      </summary>
      <div className="border-t border-border px-4 py-4 text-sm">
        {snapshot && timing && <p className="mb-3 text-muted-foreground">Fetched {fetchedAt}</p>}
        {error && <p className="mb-3 text-red-400">{error}</p>}
        {children}
      </div>
    </details>
  )
}
