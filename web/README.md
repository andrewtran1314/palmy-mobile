# Palmy web

Marketing site for Palmy: landing page and pricing. No login or app features yet.

Built with Next.js and Tailwind, using the same tokens, font (Be Vietnam Pro), mascot and Solar icons as the iOS app. See `../DESIGN.md`.

```bash
npm install
npm run dev     # http://localhost:3000
npm run build
npm run lint
```

- Prices and the App Store link live in `src/lib/site.ts`.
- Screenshots in `public/shots/` are resized from `docs/design/shots/v8-tabbar/`.
- Icons: add a Solar name to `scripts/icons.mjs`, then run `node scripts/icons.mjs`.
