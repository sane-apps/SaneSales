# Privacy Policy

> [README](README.md) · [ARCHITECTURE](ARCHITECTURE.md) · [DEVELOPMENT](DEVELOPMENT.md) · [PRIVACY](PRIVACY.md) · [SECURITY](SECURITY.md)

**Last updated: December 17, 2026**

SaneSales is built to keep your sales data off SaneApps servers and your provider keys in Apple-managed Keychain storage.

## The Short Version

- Your sales data stays on your device.
- Your API keys are stored in iCloud Keychain so your own Apple devices can reconnect automatically when Apple Keychain sync is enabled.
- There is no SaneApps server in the middle for your provider data.
- From version 1.3.13 the app sends no usage counts or analytics. The current iPhone and iPad app and the current Mac direct download send none. The Mac App Store version gets this change in its next update; until then, it and any other version before 1.3.13 still send a few anonymous counts, such as whether the app opened in Basic or Pro, whether demo mode was started, and whether connecting a store worked.
- The public website may use cookie-free aggregate traffic stats and counts of download and purchase button clicks.
- The website's button-click counter does not use cookies, user IDs, advertising IDs, email addresses, sales data, API keys, page paths, or clicked URLs.
- SaneApps does not sell customer data to advertisers or data brokers.

## What Stays Local

- API keys stored in Apple Keychain, with iCloud Keychain sync available for your own Apple devices
- Cached sales data and settings stored on your device
- Searches, filters, dashboards, and exports

## Network Use

SaneSales uses network access only for:

- Direct API requests to LemonSqueezy, Gumroad, and Stripe after you configure them
- Sparkle update checks for direct-download macOS builds only

## Third-Party Services

- LemonSqueezy API, Gumroad API, and Stripe API: only if you connect them
- Apple iCloud Keychain: for syncing provider keys across your own Apple devices when enabled
- Sparkle: for direct-download macOS app updates only
- SaneApps distribution service: website download and purchase button-click counts. App versions before 1.3.13, including the current Mac App Store version, also send it a few anonymous counts; from 1.3.13 the app sends nothing to it
- Cloudflare Web Analytics on the public website only for cookie-free aggregate traffic stats, such as page views and referrers
- Google Fonts on the public website only: pages load fonts from Google, which receives your IP address

## Source of Truth

The public website privacy page at [docs/privacy.html](docs/privacy.html) should match this file. If they drift, update this file first and then sync the website copy.
