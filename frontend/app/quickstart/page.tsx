import type { Metadata } from 'next'
import { CodeBlock } from '@/components/ui/CodeBlock'
import { Button } from '@/components/ui/Button'
import { VerifiedBox } from '@/components/ui/VerifiedBox'
import { GET as getNetworkStats } from '@/app/api/network-stats/route'
import {
  INSTALLATION_STEPS_ONELINER,
  INSTALLATION_STEPS_MANUAL,
  PREREQUISITES,
  DOCUMENTATION_LINKS,
  EXECUTION_CLIENTS,
  CONSENSUS_CLIENTS,
  SITE_CONFIG,
} from '@/lib/constants'
import { ArrowRight, Server, HardDrive, Cpu, ExternalLink } from 'lucide-react'

const PAGE_TITLE = 'Get Started - ETH2 Quick Start'
const PAGE_DESCRIPTION =
  'Get your Ethereum node running in 30 minutes. One-liner or manual install with run_1.sh and run_2.sh.'
const PAGE_OG_ALT = 'Get your Ethereum node running in 30 minutes — one-liner or manual install'

export const metadata: Metadata = {
  title: PAGE_TITLE,
  description: PAGE_DESCRIPTION,
  alternates: { canonical: '/quickstart' },
  openGraph: {
    type: 'website',
    siteName: SITE_CONFIG.shortName,
    url: '/quickstart',
    title: PAGE_TITLE,
    description: PAGE_DESCRIPTION,
    images: [{ url: '/og.png', width: 1200, height: 630, alt: PAGE_OG_ALT }],
  },
  twitter: {
    card: 'summary_large_image',
    title: PAGE_TITLE,
    description: PAGE_DESCRIPTION,
    images: [{ url: '/og.png', width: 1200, height: 630, alt: PAGE_OG_ALT }],
  },
}

const RECOMMENDED_SPECS = [
  { label: 'CPU', value: '8+ cores', icon: Cpu },
  { label: 'RAM', value: '32GB+', icon: Server },
  { label: 'Storage', value: '4TB NVMe', icon: HardDrive },
]

const CONFIG_EXAMPLES = [
  {
    title: 'Basic Setup',
    code: `# exports.sh
export ETH_NETWORK='mainnet'
export FEE_RECIPIENT='0xYourAddress'`,
  },
  {
    title: 'Client Selection',
    code: `export EXEC_CLIENT='geth'
export CONS_CLIENT='prysm'`,
  },
  {
    title: 'MEV Configuration',
    code: `export MEV_RELAYS='https://relay1,https://relay2'
export MIN_BID=0.002`,
  },
]

type Step = { step: number; title: string; description: string; code: string }

function InstallationStepsList({ steps, idPrefix }: { steps: Step[]; idPrefix: string }) {
  return (
    <div className="mt-6 sm:mt-8 space-y-8 sm:space-y-12">
      {steps.map((item, index) => (
        <div key={`${idPrefix}-${item.step}`}>
          <div className="flex items-start gap-3 sm:gap-4">
            <span className="font-mono text-sm text-muted-foreground shrink-0 mt-0.5">
              {String(index + 1).padStart(2, '0')}
            </span>
            <div className="flex-1 min-w-0">
              <h3 className="font-medium text-foreground">{item.title}</h3>
              <p className="mt-1 text-sm text-muted-foreground">{item.description}</p>
            </div>
          </div>
          <div className="mt-3 sm:mt-4 ml-0 sm:ml-10 overflow-x-auto">
            <CodeBlock code={item.code} language="bash" />
          </div>
        </div>
      ))}
    </div>
  )
}

interface NetworkStats {
  fetchedAt: string
  epoch: { current: number; finalized: number; participation: number } | null
  queue: { entering: number; exiting: number; churn: number } | null
  spec: { fork: string; maxEffectiveBalance: string; maxConsolidations: string } | null
  clients: Array<{ name: string; version: string; date: string | null }>
  validator?: { index: string; credentialType: '0x00' | '0x01' | '0x02' | 'unknown'; status: string; balance: string; pendingChanges: string[]; mismatch: boolean; sources: string[]; fetchedAt: string }
  source_errors: Record<string, string>
}

const CLIENT_ALIASES: Record<string, string> = { 'Nimbus-eth1': 'Nimbus-EL', Nimbus: 'Nimbus-CL' }

async function loadNetworkStats(raw?: string): Promise<NetworkStats | null> {
  try {
    const q = raw?.trim()
    const qs = q ? `?${new URLSearchParams({ [q.startsWith('0x') ? 'pubkey' : 'index']: q })}` : ''
    const res = await getNetworkStats(new Request(`http://localhost/api/network-stats${qs}`))
    return res.ok ? ((await res.json()) as NetworkStats) : null
  } catch { return null }
}

export default async function QuickstartPage({ searchParams }: { searchParams?: { validator?: string; index?: string; pubkey?: string } }) {
  const rawQuery = searchParams?.validator ?? searchParams?.index ?? searchParams?.pubkey
  const stats = await loadNetworkStats(rawQuery)
  const clientMap = new Map((stats?.clients ?? []).map((c) => [c.name.toLowerCase(), c]))
  const allClients = [
    ...EXECUTION_CLIENTS.map((c) => ({ name: c.name, type: 'EL' as const })),
    ...CONSENSUS_CLIENTS.map((c) => ({ name: c.name, type: 'CL' as const })),
  ]
  const part = stats?.epoch?.participation
  const netParams: Array<[string, string | number]> = [
    ['Current Epoch', stats?.epoch?.current ?? '—'],
    ['Finalized Epoch', stats?.epoch?.finalized ?? '—'],
    ['Participation', part == null ? '—' : `${(part <= 1 ? part * 100 : part).toFixed(2)}%`],
    ['Queue (Enter / Exit / Churn)', stats?.queue ? `${stats.queue.entering} / ${stats.queue.exiting} / ${stats.queue.churn}` : '—'],
    ['Fork', stats?.spec?.fork ?? '—'],
    ['MAX_EFFECTIVE_BALANCE', stats?.spec?.maxEffectiveBalance ?? '—'],
    ['MAX_CONSOLIDATION_REQUESTS_PER_PAYLOAD', stats?.spec?.maxConsolidations ?? '—'],
  ]
  return (
    <div className="min-h-screen py-12 sm:py-16 md:py-24">
      <div className="mx-auto max-w-5xl px-4 sm:px-6">
        {/* Header */}
        <header>
          <p className="font-mono text-sm text-muted-foreground uppercase tracking-wide">
            Get Started
          </p>
          <h1 className="mt-2 text-2xl font-semibold tracking-tight text-foreground sm:text-3xl md:text-4xl">
            Set up your Ethereum node in 30 minutes
          </h1>
          <p className="mt-3 sm:mt-4 text-base sm:text-lg text-muted-foreground">
            Transform a fresh server into a fully-configured Ethereum node. Choose the one-liner or manual install.
          </p>
        </header>
        
        {/* Prerequisites */}
        <section className="mt-10 sm:mt-16">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Prerequisites
          </h2>
          <ul className="mt-4 space-y-3">
            {PREREQUISITES.map((prereq) => (
              <li key={prereq.label} className="flex items-start gap-3">
                <span className="h-1.5 w-1.5 rounded-full bg-primary shrink-0 mt-2" />
                <div className="min-w-0">
                  <span className="font-medium text-foreground">{prereq.label}</span>
                  <span className="text-muted-foreground"> — {prereq.value}</span>
                </div>
              </li>
            ))}
          </ul>
        </section>

        {/* Live Network & Validator Data */}
        <section className="mt-10 sm:mt-16 space-y-4">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">Live Network Data</h2>
          <VerifiedBox title="Validator Lookup" fetchedAt={stats?.validator?.fetchedAt ?? stats?.fetchedAt ?? null} error={stats?.source_errors?.validator} defaultOpen={Boolean(rawQuery)}>
            <form action="/quickstart" method="GET" className="flex flex-col sm:flex-row gap-2">
              <input type="text" name="validator" placeholder="Validator index (e.g. 12345) or 0x pubkey" aria-label="Validator index or pubkey" className="flex-1 rounded-lg border border-border bg-background px-3 py-2 font-mono text-xs text-foreground placeholder:text-muted-foreground" />
              <button type="submit" className="rounded-lg bg-primary px-4 py-2 text-xs font-medium text-primary-foreground hover:opacity-90">Look up</button>
            </form>
            {stats?.validator && (
              <dl className="mt-4 grid grid-cols-2 sm:grid-cols-4 gap-3 text-xs">
                <div><dt className="text-muted-foreground">Credential</dt><dd className="font-mono text-foreground">{stats.validator.credentialType}</dd></div>
                <div><dt className="text-muted-foreground">Status</dt><dd className="font-mono text-foreground">{stats.validator.status}</dd></div>
                <div><dt className="text-muted-foreground">Balance</dt><dd className="font-mono text-foreground">{stats.validator.balance}</dd></div>
                <div><dt className="text-muted-foreground">Pending</dt><dd className="font-mono text-foreground">{stats.validator.pendingChanges.join(', ') || 'None'}</dd></div>
                {stats.validator.mismatch && (
                  <p className="col-span-full rounded-md border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-amber-400">
                    Source mismatch detected: {stats.validator.sources.join(' vs ')}
                  </p>
                )}
              </dl>
            )}
          </VerifiedBox>
          <VerifiedBox title="Network Parameters" fetchedAt={stats?.fetchedAt ?? null} error={!stats ? 'Network parameters unavailable' : undefined}>
            <dl className="grid grid-cols-2 sm:grid-cols-3 gap-3 text-xs">
              {netParams.map(([label, val]) => (
                <div key={label}><dt className="text-muted-foreground">{label}</dt><dd className="font-mono text-foreground">{val}</dd></div>
              ))}
            </dl>
          </VerifiedBox>
          <VerifiedBox title="Client Versions" fetchedAt={stats?.fetchedAt ?? null} error={!stats ? 'Client versions unavailable' : undefined}>
            <div className="overflow-x-auto">
              <table className="w-full text-xs">
                <thead><tr className="border-b border-border text-left text-muted-foreground"><th className="pb-2 font-medium">Client</th><th className="pb-2 font-medium">Type</th><th className="pb-2 font-medium">Latest version</th><th className="pb-2 font-medium">Date</th></tr></thead>
                <tbody className="divide-y divide-border">
                  {allClients.map(({ name, type }) => {
                    const rel = clientMap.get((CLIENT_ALIASES[name] ?? name).toLowerCase())
                    return (
                      <tr key={`${type}-${name}`}>
                        <td className="py-2 font-medium text-foreground">{name}</td><td className="py-2 font-mono text-muted-foreground">{type}</td><td className="py-2 font-mono text-foreground">{rel?.version ?? '—'}</td><td className="py-2 font-mono text-muted-foreground">{rel?.date ? rel.date.slice(0, 10) : '—'}</td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </div>
          </VerifiedBox>
        </section>
        
        {/* Recommended Specs */}
        <section className="mt-10 sm:mt-16">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Recommended Specs
          </h2>
          <p className="mt-2 text-sm text-muted-foreground">
            Minimum: 4 cores, 16GB RAM, 2TB SSD. Cloud instances may not finish syncing; bare metal VPS preferred.
          </p>
          <div className="mt-4 flex flex-wrap gap-3 sm:gap-4">
            {RECOMMENDED_SPECS.map(({ label, value, icon: Icon }) => (
              <div
                key={label}
                className="flex items-center gap-2 rounded-lg border border-border bg-muted/30 px-3 py-2 sm:px-4 sm:py-2.5"
              >
                <Icon className="h-4 w-4 shrink-0 text-primary" />
                <span className="text-sm">
                  <span className="font-medium text-foreground">{label}:</span>{' '}
                  <span className="text-muted-foreground">{value}</span>
                </span>
              </div>
            ))}
          </div>
        </section>
        
        {/* Installation - One-liner */}
        <section className="mt-10 sm:mt-16">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Option A: One-Line Installer
          </h2>
          <p className="mt-2 text-sm text-muted-foreground">
            Same command as the homepage. Generates install_phase1.sh and install_phase2.sh, with auto non-interactive fallback for piped installs.
          </p>
          
          <InstallationStepsList steps={INSTALLATION_STEPS_ONELINER} idPrefix="oneline" />
        </section>
        
        {/* Installation - Manual */}
        <section id="manual" className="mt-10 sm:mt-16">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Option B: Manual (run_1.sh and run_2.sh)
          </h2>
          <p className="mt-2 text-sm text-muted-foreground">
            Clone the repo and use the pre-existing <code className="rounded bg-muted px-1.5 py-0.5 font-mono text-xs">run_1.sh</code> and <code className="rounded bg-muted px-1.5 py-0.5 font-mono text-xs">run_2.sh</code> scripts. No wizard—these scripts are included in the repository.
          </p>
          
          <InstallationStepsList steps={INSTALLATION_STEPS_MANUAL} idPrefix="manual" />
        </section>
        
        {/* Documentation Links */}
        <section className="mt-10 sm:mt-16">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Documentation
          </h2>
          <div className="mt-4 sm:mt-6 grid gap-3 sm:gap-4 sm:grid-cols-2">
            {DOCUMENTATION_LINKS.map((doc) => (
              <a
                key={doc.path}
                href={`${SITE_CONFIG.github}/blob/master/${doc.path}`}
                target="_blank"
                rel="noopener noreferrer"
                className="group flex items-start gap-3 sm:gap-4 rounded-xl border border-border p-3 sm:p-4 transition-colors hover:border-primary/20 hover:bg-muted/30"
              >
                <div className="flex-1 min-w-0">
                  <h3 className="flex items-center gap-2 font-medium text-foreground">
                    {doc.title}
                    <ExternalLink className="h-3.5 w-3.5 shrink-0 text-muted-foreground opacity-0 transition-opacity group-hover:opacity-100" />
                  </h3>
                  <p className="mt-1 text-sm text-muted-foreground">
                    {doc.description}
                  </p>
                </div>
              </a>
            ))}
          </div>
        </section>
        
        {/* Clients - Execution */}
        <section className="mt-10 sm:mt-16">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Execution Clients
          </h2>
          <div className="mt-4 sm:mt-6 hidden sm:block overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-border text-left">
                  <th className="pb-3 font-medium text-muted-foreground">Client</th>
                  <th className="pb-3 font-medium text-muted-foreground">Language</th>
                  <th className="pb-3 font-medium text-muted-foreground">Best For</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-border">
                {EXECUTION_CLIENTS.map((client) => (
                  <tr key={client.name}>
                    <td className="py-3 font-medium text-foreground">{client.name}</td>
                    <td className="py-3 text-muted-foreground">{client.language}</td>
                    <td className="py-3 text-muted-foreground">{client.bestFor}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="mt-4 space-y-3 sm:hidden">
            {EXECUTION_CLIENTS.map((client) => (
              <div key={client.name} className="rounded-lg border border-border p-3">
                <div className="flex items-center justify-between">
                  <span className="font-medium text-foreground">{client.name}</span>
                  <span className="text-xs text-muted-foreground font-mono">{client.language}</span>
                </div>
                <p className="mt-1 text-sm text-muted-foreground">{client.bestFor}</p>
              </div>
            ))}
          </div>
        </section>
        
        {/* Clients - Consensus */}
        <section className="mt-8 sm:mt-12">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Consensus Clients
          </h2>
          <div className="mt-4 sm:mt-6 hidden sm:block overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-border text-left">
                  <th className="pb-3 font-medium text-muted-foreground">Client</th>
                  <th className="pb-3 font-medium text-muted-foreground">Language</th>
                  <th className="pb-3 font-medium text-muted-foreground">Best For</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-border">
                {CONSENSUS_CLIENTS.map((client) => (
                  <tr key={client.name}>
                    <td className="py-3 font-medium text-foreground">{client.name}</td>
                    <td className="py-3 text-muted-foreground">{client.language}</td>
                    <td className="py-3 text-muted-foreground">{client.bestFor}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="mt-4 space-y-3 sm:hidden">
            {CONSENSUS_CLIENTS.map((client) => (
              <div key={client.name} className="rounded-lg border border-border p-3">
                <div className="flex items-center justify-between">
                  <span className="font-medium text-foreground">{client.name}</span>
                  <span className="text-xs text-muted-foreground font-mono">{client.language}</span>
                </div>
                <p className="mt-1 text-sm text-muted-foreground">{client.bestFor}</p>
              </div>
            ))}
          </div>
        </section>
        
        {/* Configuration Examples */}
        <section className="mt-10 sm:mt-16">
          <h2 className="text-lg sm:text-xl font-semibold text-foreground">
            Configuration Examples
          </h2>
          <p className="mt-2 text-sm text-muted-foreground">
            For manual install, edit exports.sh before running run_2.sh.
          </p>
          <div className="mt-4 sm:mt-6 space-y-5 sm:space-y-6">
            {CONFIG_EXAMPLES.map((example) => (
              <div key={example.title}>
                <h3 className="text-sm font-medium text-foreground">{example.title}</h3>
                <div className="mt-2 overflow-x-auto">
                  <CodeBlock code={example.code} language="bash" />
                </div>
              </div>
            ))}
          </div>
        </section>
        
        {/* Help section */}
        <section className="mt-10 sm:mt-16 rounded-xl border border-border bg-muted/30 p-4 sm:p-6">
          <h2 className="font-medium text-foreground">
            Need help?
          </h2>
          <p className="mt-2 text-sm text-muted-foreground">
            Check the documentation or open an issue on GitHub.
          </p>
          <div className="mt-4 flex flex-wrap gap-3">
            <Button href="/#install" variant="secondary" size="sm">
              Install Command
            </Button>
            <Button 
              href={`${SITE_CONFIG.github}/issues`} 
              variant="ghost" 
              size="sm" 
              external
            >
              Report Issue
            </Button>
          </div>
        </section>
        
        {/* GitHub CTA */}
        <section className="mt-10 sm:mt-16 flex flex-col sm:flex-row sm:items-center justify-between gap-4 rounded-xl border border-border p-4 sm:p-6">
          <div>
            <h2 className="font-medium text-foreground">
              Contribute on GitHub
            </h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Found an issue? Contributions are welcome.
            </p>
          </div>
          <Button href={SITE_CONFIG.github} external size="sm" className="shrink-0 self-start sm:self-center">
            View Repository
            <ArrowRight className="ml-2 h-4 w-4" />
          </Button>
        </section>
      </div>
    </div>
  )
}
