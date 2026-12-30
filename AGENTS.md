# SaneSales Agent Instructions

Follow `~/AGENTS.md` first (cross-LLM policy source of truth). This file carries SaneSales-specific facts.

Philosophy: `~/SaneApps/meta/Brand/NORTH_STAR.md`

## Retired · 23 December 2026

The owner retired SaneSales on 23 December. It is no longer sold, listed or promoted on
saneapps.com (removed 29 December, commit 4261e5d there). Build nothing new and submit nothing.
sanesales.com, its downloads, updates and privacy page stay up for people who already use it.
The App Store listing was still live (free, 1.3.13) on 29 December; removing it is a separate step
in App Store Connect.

## What Is This

Universal indie sales tracker. iOS + macOS. Tracks revenue from LemonSqueezy, Gumroad, and Stripe. Free MIT app: setup stays, every feature stays unlocked, Buy is Donate.

## Source Of Truth

- Product behavior and setup: `README.md`
- Development workflow: `DEVELOPMENT.md`
- Architecture: `ARCHITECTURE.md`
- Current session context: `SESSION_HANDOFF.md`

## Architecture

- **Core/Models/** — `Order`, `Product`, `Store`, `SalesMetrics` (all Codable, Sendable)
- **Core/Services/** — `SalesProvider` protocol, `LemonSqueezyProvider` actor, `KeychainService`, `CacheService`
- **Core/SalesManager.swift** — `@MainActor @Observable`, central state coordinator
- **iOS/Views/** — SwiftUI views shared by iOS and macOS
- **macOS/** — macOS-specific entry point
- **Widgets/** — WidgetKit (small, medium, rectangular)
- **Tests/** — Swift Testing (API parsing, metrics, cache, providers)

## Conventions

- Follow SaneClip patterns (same repo family)
- `SalesProvider` protocol for all platform adapters
- Actors for network services, `@Observable` for state
- UserDefaults cache for offline mode
- Keychain for API keys (service: `com.sanesales.app`)
- iOS 17+ / macOS 14+ minimum
- Swift 6 strict concurrency

## Build and test

The order is in SaneProcess `docs/AI_RESOURCES.md`. From this checkout, before a Mini build or test:

```bash
./scripts/SaneMaster.rb github_mac --app SaneSales --commit SHA
```

Do not prefix that with ruby. `SHA` is the full commit. `xcodegen generate` regenerates the `.xcodeproj` from `project.yml`. Call github_mac before the heavy lock. If GitHub's Mac queue is still waiting after 20 minutes, the command cancels that run and exits 75. It does not start the Mini. Exit 75 means the Mini job may start. An app that is not proven yet may still use the Mini queue. A green run does not replace the Mini until three matching test counts are accepted. Release is never refused. The Mini still does signing, notarizing, uploads, Mac screen checks, update checks, and tests that need a real screen, camera or Touch ID. Do not build on the Air.

| Target | Platform | Type |
|--------|----------|------|
| SaneSales | macOS 14+ | App |
| SaneSalesIOS | iOS 17+ | App |
| SaneSalesWidgets | macOS | Widget Extension |
| SaneSalesIOSWidgets | iOS | Widget Extension |
| SaneSalesTests | macOS | Unit Tests |
| SaneSalesIOSTests | iOS | Unit Tests |

## API Keys

Do not ask the user for provider API keys — they are already provisioned.

App keychain (runtime, under service `com.sanesales.app`):
- `lemonsqueezy-api-key` — LemonSqueezy API key
- `gumroad-api-key` — Gumroad API key
- `stripe-api-key` — Stripe secret key

Dev-secret lookup (testing/validation) uses the shared resolver order: env var → `~/.config/nv/env` → keychain (see `~/AGENTS.md` preferred-secret-path rule).
