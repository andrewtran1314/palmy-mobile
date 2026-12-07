# palmy-app

## Design rules

Before any UI work (web or mobile): apply the `ui-design-core`, `web-ui`, and `mobile-ui` skills in `.agents/skills/` (also linked under `.claude/skills/`), and read `DESIGN.md`. Copy is locked during restyles. <!-- design-kit:UI -->

## Verification workflow (keep it fast and light)

- One simulator only: iPhone 18 Pro `7A386E95-F065-4025-B5E4-730E8CA18669`. Never boot/clone others; pass `-parallel-testing-enabled NO -disable-concurrent-destination-testing` to `xcodebuild test`.
- Build once (`build-for-testing`), then `test-without-building -only-testing:<Class>` for just the affected tests. Full UI suite only right before a TestFlight upload.
- Tiers: logic change → PalmyCore `swift test --filter` + backend `npx vitest run` + one app build. UI change → plus the one related UI test and 1–2 screenshots. No screen recordings unless explicitly asked.
- Artifacts (screenshots, frames, logs) go to `/tmp/palmy-artifacts/` and are deleted after review. In `docs/design/shots/` overwrite existing shots, don't add variants; revert shots that tests rewrite incidentally. Delete `.xcresult` bundles after reading them.
- Hand off small, related batches; urgent fixes ship on their own.
