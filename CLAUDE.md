# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A lightweight macOS **menu bar** app showing real-time crypto prices via the Binance WebSocket + REST API. No main window — it lives entirely in the status bar (`NSStatusItem`) with a custom dropdown panel. Shows BTC and ETH; the menu bar shows whichever coin(s) the user chooses (`ALL`, `BTC`, or `ETH`), and the panel always gives each coin an equal block with its pair (`/ USDT`), price, change and UTC-day sparkline. There is no search — the coin set is fixed.

The panel follows the **[Looseleaf](https://github.com/kevintngo/looseleaf)** design system: a sheet of paper drawn on in ink and pencil, colour only where it encodes data status. Looseleaf is a React library; the app does not use it — its look is ported to AppKit (tokens, font, textures, seeded ink geometry). See `## Design system` below before changing anything visual.

## Build & test

There are two build paths and they are deliberately separate:

- **The shippable app** is built from `Tickbyte.xcodeproj` (open in Xcode and Run/Archive). `xcodebuild`'s IDE plugins are broken in this environment, so building the app from the CLI is unreliable.
- **The logic is tested** via SwiftPM:
  ```bash
  swift test                                   # all tests
  swift test --filter PriceFormatterTests      # one test class
  swift test --filter WebSocketPlanTests/testReconnect  # one method
  ```

`Package.swift` is a **test-only harness**, not a second product. It compiles the *same* source files the Xcode target uses (no duplicated code) by listing them explicitly in the `TickbyteCore` target's `sources:`. **When you add a new `.swift` file to the app, add it to that `sources:` list** or `swift test` won't see it. `TickbyteApp.swift` is excluded because its `@main` entry point is only valid in an executable target, and `Fonts/` and `Paper/` because they are resource directories, not source.

## Architecture

Entry point is `TickbyteApp.swift` (`@main`, SwiftUI `App` with an empty `Settings` scene) which hands off to `AppDelegate` via `@NSApplicationDelegateAdaptor`. All real work is in AppKit, not SwiftUI.

Two cooperating layers:

- **`AppDelegate`** — owns the `NSStatusItem` and the panel controller. Renders state to the UI; holds no market data of its own.
- **`TickerPanelController` / `TickerPanelView`** — the dropdown. A borderless `NSPanel`, not an `NSMenu` or `NSPopover`: both of those impose a system material, a shadow and a fixed row shape, and the design is a torn, taped sheet of paper that casts its own shadow. The window is larger than the sheet (`Metric.shadowInsets`) to hold that shadow and the tape's overhang; positioning hangs the *sheet*, not the window, under the status item. The controller re-implements what `NSMenu` gave for free — positioning under the status item, dismissal on outside click and on Escape.
- **`WebSocketManager`** — owns *all* market state (`prices`, `priceTimes`, `priceChanges`, `selectedSymbols`, `connectionStates`) and all networking. The single source of truth.

They communicate via one `NotificationCenter` notification, `.connectionStateChanged` (defined in `WebSocketManager.swift`); prices are read, not pushed.

### Concurrency model (important)

Both `AppDelegate` and `WebSocketManager` are `@MainActor`. **All mutable state lives on the main actor.** The only off-actor work is the network I/O itself; every URLSession completion (`task.receive`, `sendPing`) hops back via `Task { @MainActor in ... }` *before* touching shared state. Preserve this — don't read/write manager state from a background callback directly.

### Data flow

1. At launch `WebSocketManager` REST-fetches prices for the **selected** symbols only, then opens a `@miniTicker` WebSocket per selected symbol. Prices for all supported coins are refreshed (debounced) when the panel opens.
2. Ticker messages (one a second) update `prices` and notify no one. One 1 Hz timer refreshes the status-bar title and, while it is open (`isPanelVisible`), the panel. **Do not go back to `@trade`:** it pushes every trade — 50+ a second for BTC in an ordinary market — and decoding them on the main actor kept the app at 10–60% CPU with the panel closed, for a UI that only shows one price a second.
3. Status bar title: lists every selected coin (BTC and ETH). Rebuilt every 1s by a timer, but `button.attributedTitle` is only assigned when the title actually changed. `StatusBarText.Title` is `Equatable` so a *colour-only* change (an item going stale at the same price) still counts as a change.
4. Panel: every view is built once in `TickerPanelView.init` for the fixed symbol list and refreshed in place through `update(with:)` — never rebuilt. `AppDelegate` resolves a `PanelSnapshot` and hands it over; the view holds no market state, exactly as the menu it replaced did not.

### Connection resilience

- **Reconnect:** exponential backoff with a ceiling (`BackoffPolicy`, base 5s → cap 60s); a successful connect resets the attempt counter.
- **Half-open detection:** a dead connection delivers neither data nor an error, so a ping timer (`pingInterval` = 30s) pings every active socket; a ping error triggers the same failure path as a receive error.
- **Wake:** a socket that died during sleep still reads `.connected` until its next ping fails, so on `NSWorkspace.didWakeNotification` every socket is dropped and reopened (`reconnectAll`) and the day refetched.
- **Market-data hosts:** `data-api.binance.vision` and `data-stream.binance.vision`, not `api.binance.com` / `stream.binance.com` — those answer US addresses with HTTP 451, and the app is sold there.
- **Stale-callback guard:** socket callbacks act only if the firing task is *identically* (`===`) the current socket for that symbol (`WebSocketPlan.isCurrentSocket`). A callback from a socket already replaced by a healthy reconnect is ignored — this prevents a stale teardown from killing the live connection.

### Pure logic (the testable core)

Side-effect-free decision/formatting code is factored out of the AppKit classes so it can be unit-tested without live sockets or AppKit:

- `WebSocketPlan` — which sockets to open/close/reconnect (pure set math over selected vs. active symbols).
- `BackoffPolicy` — reconnect delay calculation.
- `PriceFormatter` — raw feed strings → display text (magnitude-dependent precision; zero-ICU ASCII fixed-point formatting with a fallback `NumberFormatter` for extreme magnitudes; unparseable input returns a placeholder rather than echoing untrusted feed strings).
- `DisplayText` (`PanelText`, `StatusBarText`) — Foundation-only builders for the panel and status-bar strings. `PanelText` owns the per-coin state tag (nothing while live, `CONNECTING`, `LOST · HH:mm`); `StatusBarText.make` returns the exact ranges to colour, computed by construction rather than by searching the finished string.
- `Ink` (`SeededRandom`, `Noise1D`, `Ink`, `Paper`, `Sparkline`) — CoreGraphics-only geometry for everything hand-drawn: wobbled pen lines, dashes, the pen-drawn box, the torn sheet, tape, and the monotone sparkline curve. Seeded, so the same seed draws the same line on every launch and redraw.
- `SymbolCatalog` — the fixed supported-symbol list, whitelist validation (`validSymbols`, the URL-injection guard) and display-code derivation (`displayCode`, e.g. `btcusdt` → `BTC`).

When adding behavior to networking or rendering, prefer extending these pure types and testing them, rather than putting logic inside the `@MainActor` classes.

## Design system

Looseleaf in one paragraph: every surface is paper and every line is drawn with a pen — clean outlines, solid colour, a little wobble. Here that means one sheet of slip stock, torn along the top and held up by masking tape; ink for the numbers and the day's line, pencil for anything provisional. Decoration is the paper, the tape and the pen; information is the code, the price, the change and the line, and nothing else earns a place.

- **Tokens live in `LooseleafTheme`** — colour, type, spacing, metrics, paper textures. Values are Looseleaf's (`src/styles/looseleaf.css`). No hex literal or point size belongs in view code.
- **Light only.** Paper does not invert: the palette is static and `TickerPanel` pins the `.aqua` appearance. Do not add dark variants to panel colours.
- **The menu bar is not our canvas, and not paper.** It is a vibrant system surface over the wallpaper: its compositing tints any mid-grey toward the wallpaper's complement (`#999999` renders tan over a blue desktop) and any translucent ink (including the system `secondaryLabelColor`) loses font smoothing and reads blurred. Only the opaque extreme survives, so the status-bar title keeps Space Mono and one ink for code and value (`LooseleafTheme.MenuBar.ink`); a stale item dims to `MenuBar.stale`. These two follow the system appearance. Do not reintroduce a secondary grey, an alpha colour or Kevin Sans on the bar.
- **The sheet is slip stock with its `fine` tooth** — `--ll-slip` plus three tiled textures in `Tickbyte/Paper/` (fibre, slip, cloud; from Looseleaf's `textures-paper.generated.ts`). No ruled, graph or dot-grid stock: the sparkline is the only line drawing on the page, and grid lines compete with it.
- **Two equal coins.** Each block is the pair (`BTC / USDT`), the price and change on one baseline, and the UTC-day sparkline, separated from the footer by a pencilled rule, with a Looseleaf `ToggleGroup` (`ALL | BTC | ETH`) opposite `QUIT`. No hero/compact split, no app name, no per-chart axis.
- **State is shown only when it needs attention.** Live has no tag; the ticking price says it. Connecting: a dashed pencil box and pencil figures. Lost: `LOST · HH:mm` in bold red (the last price's time), pencil figures, pencilled sparkline, and a `NO FEED` rubber stamp over the chart.
- **The sparkline:** felt-tip ink over a graphite wash when live (pencil when not live), a pencilled dash at the day's 00:00 UTC open, and an end dot in the change colour — an empty pencil ring when not live. No high/low/open labels. Both coins share one vertical **span** (`Sparkline.sharedSpan`, never less than `Sparkline.minimumSpan` = 2 points) so 1% occupies the same height on both charts, while each coin centers vertically around its own range so a down-day coin never gets crushed against the bottom.
- **Change colour:** defaults to green up / red down, with a one-click footer toggle (`InkColorSchemeButton`) to swap to red up / green down (persisted in `UserDefaults`). A `+0.00%` print stays pencil. Sign and colour carry the direction — no arrow, which would be a third encoding of the same fact.
- **Three type sizes on the panel** (`TypeSize.hero` 27 / `.value` 14 / `.label` 10) and one on the menu bar. A fourth size is almost always a spacing problem — add distance instead.
- **Spacing follows Looseleaf's Card, not its Popover:** 24pt sides, 32pt between coins. The popover's 16pt inset is for a few lines of text, not two charts.
- **Ink is seeded geometry, stroked in AppKit.** `Ink.swift` builds the shapes; `LooseleafControls.swift` only strokes and fills them. Every view keeps its marks inside its own bounds (the button draws its box `InkButton.overhang` inside), so nothing depends on a superview not clipping.
- **Kevin Sans is the panel's only face.** Its digits are tabular, so a ticking price never shifts sideways. Looseleaf's `Hand` / `Script` / `Type` roles are size-adjusted copies of the same face; the point sizes in `TypeSize` already include that adjustment.
- **Fonts are bundled, not assumed.** `Tickbyte/Fonts/` holds Kevin Sans (MIT, `KevinSans-LICENSE.txt`, shipped as Looseleaf's WOFF2 — CoreText reads it directly) and Space Mono (OFL). They are registered into the *process* on first font lookup by `LooseleafTheme.registration`; the app never installs fonts system-wide. `LooseleafTheme.resolve` goes through a family + weight `NSFontDescriptor` and verifies the family actually matched — a missing face falls back to a system font rather than silently rendering the wrong one.
- **Adding a font or texture?** Drop it in `Tickbyte/Fonts/` or `Tickbyte/Paper/`; the Xcode target uses a filesystem-synchronized group, so it is bundled automatically.

## Conventions

- **Symbol sanitization:** symbols loaded from `UserDefaults` are filtered through `SymbolCatalog.validSymbols` against the supported list before reaching request URLs — a tampered plist must not inject an arbitrary URL segment. Keep this when touching persistence or URL construction.
- **Config lives in `AppConfiguration`** (API URLs, timing, UserDefaults keys, log subsystem); **design tokens live in `LooseleafTheme`**. No magic numbers/strings scattered in the logic.
- Code comments reference audit findings by ID (e.g. `F7`, `run3 F1`); these point at past fixes — don't regress the behavior they describe.
