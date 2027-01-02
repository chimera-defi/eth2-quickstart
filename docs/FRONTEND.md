# Frontend Guide

This repo includes a marketing frontend in `frontend/`. It is live at
**[eth2quickstart.com](https://eth2quickstart.com)** (no hyphen), **`master` is published once a day**
(cron 06:17 UTC; GitHub has started it 6 to 11 h later), not on each merge. `.github/workflows/pages.yml` builds the Next.js static export and publishes it to GitHub Pages;
`gh workflow run pages.yml` publishes at once. A merged `frontend/` change goes public at the next run: build and preview it
locally first. Details in [`frontend/README.md`](../frontend/README.md#deployment); the blog and
slide deck are covered in [`BLOG_GUIDE.md`](BLOG_GUIDE.md).

## Canonical Sources

- `frontend/README.md` - Setup, local dev, and build commands
- `frontend/app/` - Routes/pages
- `frontend/components/` - Reusable UI components
- `frontend/lib/constants.ts` - Shared marketing content/config values

## Tooling Rules

- Use **Bun** (not npm): `bun install`, `bun run dev`, `bun run build`, `bun run lint`
- Keep content and docs links aligned with root `README.md` and `docs/README.md`

## Historical Docs

Older frontend planning, prompt, and migration documents were moved to
`docs/archive/frontend/` to reduce active-context bloat.
