import { render } from '@testing-library/react'
import Page from '@/app/blog/ethereum-client-bakeoff/page'

function hasBaseHiddenClass(el: Element) {
  return (el.getAttribute('class') ?? '').split(/\s+/).includes('hidden')
}

function isVisibleOnMobile(el: Element, boundary: Element) {
  for (let node: Element | null = el; node && node !== boundary; node = node.parentElement) {
    if (hasBaseHiddenClass(node)) return false
  }
  return true
}

describe('EthereumClientBakeoffPage', () => {
  it('shows mobile labels inside the ethrex servable-window figure', () => {
    const { container } = render(<Page />)
    const figure = container.querySelector('figure[aria-label*="servable RPC window"]')
    expect(figure).not.toBeNull()

    const nullLabels = Array.from(figure!.querySelectorAll('span')).filter((el) =>
      /all of Ethereum history/i.test(el.textContent ?? '')
    )
    expect(nullLabels.some((el) => isVisibleOnMobile(el, figure!))).toBe(true)

    const servedLabels = Array.from(figure!.querySelectorAll('span')).filter(
      (el) => (el.textContent ?? '').trim() === 'served'
    )
    expect(servedLabels.some((el) => isVisibleOnMobile(el, figure!))).toBe(true)
  })

  it('places the ethrex null cutoff one block before the snap-sync pivot', () => {
    const { container } = render(<Page />)
    const figure = container.querySelector('figure[aria-label*="servable RPC window"]')
    expect(figure).not.toBeNull()
    const aria = figure!.getAttribute('aria-label') ?? ''
    expect(aria).toMatch(/before the snap-sync pivot/i)
    expect(aria).not.toMatch(/through the snap-sync pivot/i)
    expect(figure!.textContent ?? '').toMatch(/genesis\s*→\s*pivot\s*[−-]\s*1/)
  })

  it('keeps paragraph content out of the definition list', () => {
    const { container } = render(<Page />)
    expect(container.querySelector('dl > p')).toBeNull()
    const paragraphs = Array.from(container.querySelectorAll('p')).filter((el) =>
      /Full-history nethermind/.test(el.textContent ?? '')
    )
    expect(paragraphs.length).toBeGreaterThan(0)
  })
})
