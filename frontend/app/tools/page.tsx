import type { Metadata } from 'next'
import { AnchorHeading } from '@/components/ui/AnchorHeading'
import { Badge } from '@/components/ui/Badge'
import { Button } from '@/components/ui/Button'
import { Card } from '@/components/ui/Card'
import { CodeBlock } from '@/components/ui/CodeBlock'
import {
  SITE_CONFIG,
  VALIDATOR_MANAGEMENT_DOC_PATH,
  VALIDATOR_TOOLS,
} from '@/lib/constants'
import { ArrowRight, ExternalLink } from 'lucide-react'

const PAGE_TITLE = 'eth2qs CLI Tools - ETH2 Quick Start'
const PAGE_DESCRIPTION =
  'Static reference for the eth2qs CLI validator tooling: inventory, exits, 0x01/0x02 creation, withdrawal credential changes, and EIP-7251 consolidation.'
const PAGE_OG_ALT = 'eth2-quickstart eth2qs CLI validator tools'

const DOCS_URL = `${SITE_CONFIG.github}/blob/master/${VALIDATOR_MANAGEMENT_DOC_PATH}`

export const metadata: Metadata = {
  title: PAGE_TITLE,
  description: PAGE_DESCRIPTION,
  alternates: { canonical: '/tools/' },
  openGraph: {
    type: 'website',
    siteName: SITE_CONFIG.shortName,
    url: '/tools',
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

const QUICK_REFERENCE_SNIPPET = `# run from an eth2-quickstart checkout
./scripts/eth2qs.sh validators --json
./scripts/eth2qs.sh validator-exit
./scripts/eth2qs.sh validator-create-0x01
./scripts/eth2qs.sh validator-create-0x02
./scripts/eth2qs.sh validator-withdrawal-changes --dry-run
./scripts/eth2qs.sh validator-manage`

export default function ToolsPage() {
  return (
    <div className="min-h-screen py-12 sm:py-16 md:py-24">
      <div className="mx-auto max-w-4xl px-4 sm:px-6">
        <header>
          <Badge variant="primary">Tools</Badge>
          <h1 className="mt-4 text-2xl font-semibold tracking-tight text-foreground sm:text-3xl md:text-4xl">
            eth2qs CLI validator tools
          </h1>
          <p className="mt-3 sm:mt-4 text-base sm:text-lg text-muted-foreground">
            Standalone validator helper scripts shipped in the repo, available
            through the unified{' '}
            <code className="rounded bg-muted px-1.5 py-0.5 font-mono text-sm">
              ./scripts/eth2qs.sh
            </code>{' '}
            wrapper. Full command details, keystore paths, and troubleshooting
            live in the{' '}
            <a
              href={DOCS_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="font-medium text-foreground underline underline-offset-4 hover:text-primary"
            >
              eth2qs CLI validator management docs
            </a>
            .
          </p>
        </header>

        <div
          role="note"
          className="mt-8 rounded-xl border border-primary bg-muted/30 p-4 sm:p-6 text-sm text-muted-foreground"
        >
          <p className="font-medium text-foreground">
            Not ready for mainnet yet (1 January 2027)
          </p>
          <p className="mt-1">
            Fixes are in progress. Until this note is gone, do not run these on
            mainnet:
          </p>
          <ul className="mt-3 list-disc space-y-2 pl-5">
            <li>
              <code className="font-mono text-xs">validator-withdrawal-changes</code>,{' '}
              <code className="font-mono text-xs">credentials change-prepare</code> and{' '}
              <code className="font-mono text-xs">credentials change-submit</code>: a
              mistyped all-lowercase address, or the zero address, is accepted and
              signed.
            </li>
            <li>
              <code className="font-mono text-xs">validator-create-0x01</code>, and{' '}
              <code className="font-mono text-xs">validator-deploy</code> asked for
              0x01: they can create 0x02 validators.
            </li>
            <li>
              <code className="font-mono text-xs">credentials consolidate-submit</code>{' '}
              and{' '}
              <code className="font-mono text-xs">validator-manage --consolidate</code>:
              they do not check that your key owns the validator&apos;s withdrawal
              address.
            </li>
          </ul>
        </div>

        <section id="tools" className="mt-10 sm:mt-16">
          <AnchorHeading
            id="validator-tools"
            className="text-lg sm:text-xl font-semibold text-foreground"
          >
            Validator tools
          </AnchorHeading>
          <div className="mt-4 sm:mt-6 grid gap-3 sm:gap-4 sm:grid-cols-2">
            {VALIDATOR_TOOLS.map((tool) => (
              <Card key={tool.script} className="border-border/60 bg-muted/30">
                <h3 className="font-medium text-foreground">{tool.title}</h3>
                <p className="mt-1 font-mono text-xs text-muted-foreground">
                  {tool.script}
                </p>
                <p className="mt-2 text-sm text-muted-foreground">
                  {tool.description}
                </p>
                <code className="mt-3 block overflow-x-auto rounded bg-background px-2 py-1.5 font-mono text-xs text-foreground">
                  {tool.command}
                </code>
              </Card>
            ))}
          </div>
        </section>

        <section className="mt-10 sm:mt-16">
          <AnchorHeading
            id="quick-reference"
            className="text-lg sm:text-xl font-semibold text-foreground"
          >
            Quick reference
          </AnchorHeading>
          <div className="mt-4 overflow-x-auto">
            <CodeBlock code={QUICK_REFERENCE_SNIPPET} language="bash" />
          </div>
          <p className="mt-3 text-sm text-muted-foreground">
            Funds-affecting operations are interactive and irreversible. Read the{' '}
            <a
              href={DOCS_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="font-medium text-foreground underline underline-offset-4 hover:text-primary"
            >
              validator management guide
            </a>{' '}
            before running exits, credential changes, or consolidations.
          </p>
        </section>

        <section className="mt-10 sm:mt-16">
          <AnchorHeading
            id="tool-docs"
            className="text-lg sm:text-xl font-semibold text-foreground"
          >
            Documentation
          </AnchorHeading>
          <div className="mt-4 sm:mt-6 grid gap-3 sm:gap-4 sm:grid-cols-2">
            <a
              href={DOCS_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="group flex items-start gap-3 sm:gap-4 rounded-xl border border-border p-3 sm:p-4 transition-colors hover:border-primary/20 hover:bg-muted/30"
            >
              <div className="min-w-0 flex-1">
                <h3 className="flex items-center gap-2 font-medium text-foreground">
                  Validator management
                  <ExternalLink className="h-3.5 w-3.5 shrink-0 text-muted-foreground opacity-0 transition-opacity group-hover:opacity-100" />
                </h3>
                <p className="mt-1 text-sm text-muted-foreground">
                  eth2qs CLI docs for validator inventory, exits, creation, withdrawal changes, and consolidation.
                </p>
              </div>
            </a>
            <a
              href={`${SITE_CONFIG.github}/blob/master/docs/SCRIPTS.md`}
              target="_blank"
              rel="noopener noreferrer"
              className="group flex items-start gap-3 sm:gap-4 rounded-xl border border-border p-3 sm:p-4 transition-colors hover:border-primary/20 hover:bg-muted/30"
            >
              <div className="min-w-0 flex-1">
                <h3 className="flex items-center gap-2 font-medium text-foreground">
                  Script reference
                  <ExternalLink className="h-3.5 w-3.5 shrink-0 text-muted-foreground opacity-0 transition-opacity group-hover:opacity-100" />
                </h3>
                <p className="mt-1 text-sm text-muted-foreground">
                  All repo scripts, flags, and the eth2qs.sh wrapper surface.
                </p>
              </div>
            </a>
          </div>
        </section>

        <section className="mt-10 sm:mt-16 flex flex-col sm:flex-row sm:items-center justify-between gap-4 rounded-xl border border-border p-4 sm:p-6">
          <div>
            <h2 className="font-medium text-foreground">Driving the CLI from an agent?</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              The JSON CLI and read-only MCP preview contract are on the agents page.
            </p>
          </div>
          <Button href="/agents" size="sm" className="shrink-0 self-start sm:self-center">
            For Agents
            <ArrowRight className="ml-2 h-4 w-4" />
          </Button>
        </section>
      </div>
    </div>
  )
}
