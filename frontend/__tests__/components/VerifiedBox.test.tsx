import { render, screen } from '@testing-library/react'
import { VerifiedBox } from '@/components/ui/VerifiedBox'

describe('VerifiedBox', () => {
  it('shows Live badge when fetchedAt is within 10 minutes', () => {
    render(<VerifiedBox title="Params" fetchedAt={new Date().toISOString()}><p>ok</p></VerifiedBox>)
    expect(screen.getByText('Live')).toBeInTheDocument()
    expect(screen.getByText('just now')).toBeInTheDocument()
  })

  it('shows Stale badge when fetchedAt is older than 10 minutes', () => {
    const old = new Date(Date.now() - 20 * 60_000).toISOString()
    render(<VerifiedBox title="Params" fetchedAt={old}><p>ok</p></VerifiedBox>)
    expect(screen.getByText('Stale')).toBeInTheDocument()
    expect(screen.getByText('20 min ago')).toBeInTheDocument()
  })

  it('shows Unavailable badge and error while keeping children rendered', () => {
    render(<VerifiedBox title="Lookup" fetchedAt={null} error="Rate limited"><form aria-label="lookup" /></VerifiedBox>)
    expect(screen.getByText('Unavailable')).toBeInTheDocument()
    expect(screen.getByText('Rate limited')).toBeInTheDocument()
    expect(screen.getByRole('form', { name: 'lookup' })).toBeInTheDocument()
  })
})
