# Palmy website

An English/Vietnamese, statically exported Next.js site. English is at `/`; Vietnamese
is at `/vi/`. Both locales have privacy, terms, and support pages.

```sh
npm ci
npm run dev
npm run build
npm run check
npx playwright install chromium
npm run smoke
```

The asset step generates the web icon and mascot from app assets. The landing
screenshots in `assets/screenshots/` are separate from the historical design
shots. To refresh them, build the current iOS app and run
`PalmyUITests/AuditUITests/testLandingScreenshots` on the authorized simulator.
Export the four `landing-*` attachments, then replace the corresponding WebP
files (720 px wide; uncropped Home, feature crops that retain the relevant
controls and content). Use the test's seeded data, never account data.
The `*-global.webp` variants use real English UI crops without localized receipts.
The display face is Be Vietnam Pro from `../Palmy/Fonts`; its license is in that
directory. Legal pages render the same policy text as `../backend/src/legal.ts`.

## Cloudflare Pages

- Deploy the **whole repository**, not a copy of `web/`, because the build reads
  the app assets and backend policy module.
- Root directory: `web`
- Build command: `npm run build`
- Build output directory: `out`
- Set `NODE_VERSION` to `22` or a newer supported Node.js LTS.
- `PALMY_SITE_URL` defaults to `https://palmyapp.com`. Set the production origin
  if it differs.
- Set `PALMY_APP_STORE_URL` to the confirmed Apple product URL (for example,
  `https://apps.apple.com/us/app/palmy/id...`) once the listing is available.
  Until then, the primary action jumps to the product walkthrough.
- Set `PALMY_SUPPORT_EMAIL` to a monitored public email address. Without it,
  the support page provides troubleshooting and Apple's billing support without
  publishing a guessed address.

Environment values are read at build time and must not contain secrets. The
Pages Function must be discovered from `web/functions/` (with `web` as the
project root); `out/_routes.json` limits it to document URLs, not assets.
The function uses Cloudflare's country code only, not precise location, and
passes that code to the page through the short-lived `palmy_country` cookie.
The EN/VI links save an explicit `palmy_lang` preference independently of the
visitor's billing market. First-time visitors in the VN market start at `/vi/`;
the root remains the English page for visitors who prefer it. With static
hosting alone, the browser uses its Vietnam time zone as a fallback.

U.S. reference prices come from StoreKit; the Vietnam reference prices come
from `lib/pricing.ts`. Neither is a live App Store quote. Verify the prices in
App Store Connect, the public install/contact values, and the policy wording
before release.

`npm run smoke` serves `out` locally, simulates Pages country metadata through
the real middleware, checks both languages, pricing, and document routes,
and can export review images when `PALMY_SCREENSHOT_DIR` points at a directory.
Use `PALMY_BROWSER_CHANNEL=chrome` to test an existing Chrome installation.
