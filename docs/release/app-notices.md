# Publish a Home notice or App Store update requirement

After applying migration `0008_app_config.sql`, set `ADMIN_SECRET` as a Worker secret through Wrangler. Use a distinct high-entropy secret and keep it out of the app, config JSON and command history. There is no automatic publishing: an empty table means no notice and no update rule.

Create a JSON file with the complete configuration; publishing replaces the previous values:

```json
{
  "minSupportedVersion": null,
  "latestVersion": null,
  "appStoreUrl": null,
  "announcement": {
    "id": "policy-2027-01",
    "severity": "info",
    "title": { "en": "Privacy policy update", "vi": "Cập nhật chính sách quyền riêng tư" },
    "body": {
      "en": "We’ve clarified how saved photo locations are handled.",
      "vi": "Chúng tôi đã giải thích rõ hơn cách xử lý vị trí chụp ảnh đã lưu."
    },
    "ctaLabel": { "en": "Read the policy", "vi": "Đọc chính sách" },
    "ctaUrl": "https://your-public-host.example/privacy/",
    "expiresAt": "2027-02-01T00:00:00Z"
  }
}
```

Run `bash backend/scripts/publish-notice.sh https://your-worker.example config.json`. It prompts for the secret if not already provided in the environment. Check that `GET /v1/app/config` returns the intended public values; verify both languages, destination links and dismissal against staging before publishing to production. Never include private data in a notice. `severity` accepts `info`, `important` or `maintenance`; it never changes the notice into a blocking alert. CTA label and URL must be provided together; use HTTPS. `expiresAt` is optional and takes an ISO-8601 timestamp with an explicit timezone. Use a new `id` only for a genuinely new notice; the same ID stays dismissed.

Once an update is actually available on the App Store, set `appStoreUrl` to its `https://apps.apple.com/.../id…` product link and `latestVersion` to the released marketing version. Use this soft update first. Set `minSupportedVersion` only if older versions can no longer work safely; confirm the update is installable in all regions and OS versions you still support. Keep both version fields at or below the live release. An announcement takes priority over a soft update in the single Home slot.

To retract a notice or update rule, set its field to `null` and republish (all three `minSupportedVersion`, `latestVersion` and `announcement` fields are required; they can all be null). The app refreshes on foreground, connectivity changes and periodically while active. The client never force-blocks from disk cache: a fresh, successful online response is required, and an error or going offline lifts the gate. Previously fetched non-blocking notices can be shown for up to 24 hours even without a connection, subject to expiry. This is not an enforcement substitute for server compatibility or App Store host/version availability. No system push delivery or notification permission is involved.

## Weekly usage and account deletion

Apply `0009_weekly_usage_carryover.sql` and provision a separate high-entropy Worker secret named `USAGE_CARRYOVER_PEPPER`. Without it, account deletion still works but will not retain a quota record. Avoid rotating the key midweek unless necessary: rotation intentionally makes old aliases unusable. Only keyed identity digests, debit IDs, weekly usage counters and their expiry survive deletion. Daily maintenance purges them once the week has ended across time zones; a new week never inherits the previous week’s usage.
