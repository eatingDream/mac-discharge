# Changelog

All notable changes to this project will be documented in this file.

## [2.5.3](https://github.com/eatingDream/mac-discharge/compare/v2.5.2...v2.5.3) (2026-12-29)


### Bug Fixes

* **daemon,install:** reuse stable tick status sample and reload menubar agent on upgrade ([#38](https://github.com/eatingDream/mac-discharge/issues/38)) ([4cbaeef](https://github.com/eatingDream/mac-discharge/commit/4cbaeefba9f70ee172be5a65f95f1716eba048c7))

## [2.5.2](https://github.com/eatingDream/mac-discharge/compare/v2.5.1...v2.5.2) (2026-12-23)


### Documentation

* **readme:** add prebuilt release install instructions above source build ([1327375](https://github.com/eatingDream/mac-discharge/commit/13273759f3bd892ec37f97105f516e365580f990))

## [2.5.1](https://github.com/eatingDream/mac-discharge/compare/v2.5.0...v2.5.1) (2026-12-21)


### Bug Fixes

* **watchdog:** persist external sleep pause and fail closed on AC blocking ([#34](https://github.com/eatingDream/mac-discharge/issues/34)) ([be446fa](https://github.com/eatingDream/mac-discharge/commit/be446fa2f99684f7d67584684153b6860d0d4609))

## [2.5.0](https://github.com/eatingDream/mac-discharge/compare/v2.4.1...v2.5.0) (2026-12-07)


### Features

* **sleep-guard:** enable 24/7 clamshell keep-awake and wait for powerd propagation ([#28](https://github.com/eatingDream/mac-discharge/issues/28)) ([e7e2669](https://github.com/eatingDream/mac-discharge/commit/e7e2669ac548b471819f0ac8fc29e4ad95dfcdc1))

## [2.4.1](https://github.com/eatingDream/mac-discharge/compare/v2.4.0...v2.4.1) (2026-12-04)


### Documentation

* prune restated architecture file map from AGENTS.md ([#26](https://github.com/eatingDream/mac-discharge/issues/26)) ([f2cfa70](https://github.com/eatingDream/mac-discharge/commit/f2cfa70328928c0baedfd749ed613e263560f842))

## [2.4.0](https://github.com/eatingDream/mac-discharge/compare/v2.3.1...v2.4.0) (2026-11-30)


### Features

* **upgrade:** add zero-prompt daemon self-upgrade and background auto-update ([#21](https://github.com/eatingDream/mac-discharge/issues/21)) ([e85aeea](https://github.com/eatingDream/mac-discharge/commit/e85aeea6fb55eb44849e34a0b1044f3cb2e61e5b))

## [2.3.1](https://github.com/eatingDream/mac-discharge/compare/v2.3.0...v2.3.1) (2026-11-30)


### Bug Fixes

* **security:** enforce 0600 permissions and O_NOFOLLOW symlink checks on state files ([#20](https://github.com/eatingDream/mac-discharge/issues/20)) ([165da9f](https://github.com/eatingDream/mac-discharge/commit/165da9f0fddc01137c19e91a5645c0d16da7d240))

## [2.3.0](https://github.com/eatingDream/mac-discharge/compare/v2.2.1...v2.3.0) (2026-11-30)


### Features

* **ui:** rebalance compact menu bar monitor and settings popovers ([#18](https://github.com/eatingDream/mac-discharge/issues/18)) ([5763bb4](https://github.com/eatingDream/mac-discharge/commit/5763bb4dc75d6734c54f0f04861604e5356e8fa2))

## [2.2.1](https://github.com/eatingDream/mac-discharge/compare/v2.2.0...v2.2.1) (2026-11-30)


### Bug Fixes

* **build:** wire Release Please extra-files for BuildVersion and Info.plist ([#14](https://github.com/eatingDream/mac-discharge/issues/14)) ([f991f4c](https://github.com/eatingDream/mac-discharge/commit/f991f4c1c9b89b376d77842997e299d82108dcc7))

## [2.2.0](https://github.com/eatingDream/mac-discharge/compare/v2.1.1...v2.2.0) (2026-11-30)


### Features

* **ui,cli:** surface live clamshell sleep state and ownership across CLI and menu bar ([#9](https://github.com/eatingDream/mac-discharge/issues/9)) ([28387db](https://github.com/eatingDream/mac-discharge/commit/28387db162b7ed90669e9529c8f01c77d9f8d2e3))


### Bug Fixes

* **smc,ui:** reconcile live charging state, replace Off segment with Active toggle, and refresh screenshots ([#12](https://github.com/eatingDream/mac-discharge/issues/12)) ([ca57d0c](https://github.com/eatingDream/mac-discharge/commit/ca57d0c13ea0aa5798148a6de9e1507855c03a80))
* **ui:** disable active cycle action buttons and clarify floor/ceiling labels ([#13](https://github.com/eatingDream/mac-discharge/issues/13)) ([4b88336](https://github.com/eatingDream/mac-discharge/commit/4b88336faa7224fca310cde56e0726e62b3b2969))

## [2.1.1](https://github.com/eatingDream/mac-discharge/compare/v2.1.0...v2.1.1) (2026-11-29)


### Bug Fixes

* polish native MenuBarApp typography, deduplication, and flat hairline cards ([#7](https://github.com/eatingDream/mac-discharge/issues/7)) ([38620fe](https://github.com/eatingDream/mac-discharge/commit/38620feffb7eaac35e7517ed655268c56699026d))

## [2.1.0](https://github.com/eatingDream/mac-discharge/compare/v2.0.1...v2.1.0) (2026-11-29)


### Features

* sync Agy Deck Discharge parity controls, health card, and live status pills ([#5](https://github.com/eatingDream/mac-discharge/issues/5)) ([1705dbc](https://github.com/eatingDream/mac-discharge/commit/1705dbc088d72a206132b66b8c13b613fb52d59f))

## [2.0.1](https://github.com/eatingDream/mac-discharge/compare/v2.0.0...v2.0.1) (2026-11-28)


### Bug Fixes

* unambiguous cycling copy, idiomatic EN/ZH polish, and 2D color-vs-mode hierarchy ([#3](https://github.com/eatingDream/mac-discharge/issues/3)) ([7fff46e](https://github.com/eatingDream/mac-discharge/commit/7fff46e79b0c811264b460f38543717c971a2fd6))

## 2.0.0

### Features

* Native SwiftPM build (`Package.swift`) with zero external dependencies and `XCTest` / Swift Testing suite (`WatchdogCoreTests`, `./scripts/test.sh`)
* `LOCAL_PEERTOKEN` + SHA-256 `CDHash` peer verification against root-owned `/Library/Application Support/MacDischarge/allowed_clients.json`
* Event-driven daemon run loop (`IOPSNotification` + `IORegisterForSystemPower` + coalesced `DispatchSourceTimer`) and SMC keyinfo/probe caching (`<0.03%` idle CPU)
* Hardware thermal cutoff (`45°C` trip / `41°C` hysteresis) and non-clobbering `SleepGuard` coexistence with `Clam Guard`
* Bilingual (`EN` / `ZH`) error code localization and modularized SwiftUI menu bar app
