import { render, screen } from '@testing-library/react'
import { SITE_CONFIG, VALIDATOR_MANAGEMENT_DOC_PATH, VALIDATOR_TOOLS } from '@/lib/constants'

jest.mock('@/components/ui/CodeBlock', () => ({
  CodeBlock: ({ code }: { code: string }) => <pre>{code}</pre>,
}))

import ToolsPage from '@/app/tools/page'

const DOCS_URL = `${SITE_CONFIG.github}/blob/master/${VALIDATOR_MANAGEMENT_DOC_PATH}`

describe('ToolsPage', () => {
  it('links to the eth2qs CLI validator management docs', () => {
    render(<ToolsPage />)
    const links = screen.getAllByRole('link')
    const docLinks = links.filter((link) => link.getAttribute('href') === DOCS_URL)
    expect(docLinks.length).toBeGreaterThan(0)
  })

  it('renders every static validator tool with its eth2qs command', () => {
    render(<ToolsPage />)
    VALIDATOR_TOOLS.forEach((tool) => {
      expect(screen.getByText(tool.title)).toBeInTheDocument()
      expect(screen.getByText(tool.command)).toBeInTheDocument()
    })
  })

  it('links to the agents page and quickstart-adjacent docs', () => {
    render(<ToolsPage />)
    const hrefs = screen.getAllByRole('link').map((link) => link.getAttribute('href'))
    expect(hrefs).toContain('/agents')
  })
})
