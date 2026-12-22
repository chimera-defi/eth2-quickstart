# Quickstart render and run_2.sh flag audit (2026-12-22)

- Page renders ok at /quickstart/ (static export built from frontend/, served on 127.0.0.1:8781, server stopped by PID).
- No horizontal overflow: overflowPx 0 at 390 and 1280 in light and dark. Long code spans scroll inside their code block.
- Probe warnings (pre-existing): link contrast 3.96:1 (2 at 390, 3 at 1280), 16 touch targets under 44px at 390, 11 headings weight 600, 1 clipped sr-only skip link.
- Light/dark screenshots are byte-identical because the theme uses class dark mode with no scheme switch (frontend/tailwind.config.js:7).
- Flags on the page are real and accepted: frontend/app/quickstart/page.tsx:58 and frontend/lib/constants.ts:251 show `--execution=geth --consensus=prysm --mev=mev-boost`, matching run_2.sh:19-21 help and the parser at run_2.sh:43-66. `./run_2.sh --help` exits 0; an invalid value exits 1 before side effects.
- No source change needed: page flags already match the parser and the page renders without overflow.
- Screenshots: /tmp/eth2-mev-render/390-light.png, 390-dark.png, 1280-light.png, 1280-dark.png; reports report-light.json, report-dark.json.
