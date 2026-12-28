# Lykta

Lykta shows server-defined native Live Activities, widgets and notifications
on iPhone. Agents send JSON to a self-hosted gateway, which validates it and
delivers it over APNs. Read the [architecture record](docs/architecture.md) before changing a
boundary below. `CLAUDE.md` is a symlink to this file.

## Ownership

| Path | Owns |
| --- | --- |
| `Core` | Layout language, templates, `Presses`, which finds what each press will change, `ContentState` wire format and device API types; no dependencies |
| `iOS/Rendering` | SwiftUI for every node and modifier, the tap intents and `PressView`; the app, both extensions and `LyktaRender` compile it. `LYKTA_APP` and `LYKTA_WIDGET` select what only one of them can draw, and ActivityKit's environment values do not exist on Mac Catalyst |
| `iOS/Widgets` | The Live Activity configuration, the Dynamic Island and the Lykta widget with its timeline provider and push handler |
| `iOS/Gateway` | The phone's link to its gateway, shared by the app and the widget extension: `GatewayClient`, the Keychain items, `WidgetSelection` and `WidgetCache` |
| `iOS/Previews` | The gallery's cards, which the app and `LyktaRender` share |
| `iOS/App` | Registration, ActivityKit observation, device reports and telemetry in `Model`, and every app screen |
| `iOS/Notifications`, `iOS/Avatars` | The notification service extension with its media cache; the bounded drawn avatar and the independent Core Graphics initials |
| `iOS/App/AppIcon.icon` | The final app icon; change it only when the maintainer asks |
| `Gateway` | HTTP API, `Store` (all durable state) and its `Schema`, delivery and APNs, and `RenderQueue`, which holds previews in memory |
| `scripts/ci-inputs` | Inputs per CI job. Exclude only files the job never reads |
| `Gateway/Sources/SkillFiles` | Compiles the skill into the gateway |
| `Gateway/Sources/LyktaGateway/Skill` | The agent skill the gateway serves, with the `lykta` command as `scripts/lykta` and `scripts/lykta.ps1`; `.agents/skills/lykta` links to it |
| `.agents/skills/self-host` | Setting up a gateway and app build |
| `scripts/render`, `iOS/Render`, `iOS/Widgets/RenderPreviews.swift` | `just render` and the gateway's render worker; the `LyktaRender` engine they drive; the previews `--xcode` draws from `.local/render` |
| `scripts/screenshots`, `iOS/AppStore`, `iOS/App/Capture.swift` | The [App Store slides](docs/architecture.md#release): capture, cards and composer |
| `scripts/app-store-connect` | A release's build in App Store Connect, for TestFlight and App Review |
| `.xcode-version`, `scripts/select-xcode` | The one Xcode version for CI, releases, `just ios` and `just screenshots` |
| `iOS/Config/entitlements.json`, `scripts/sign-bundles` | The entitlements every shipping bundle claims before export and must retain afterwards |
| `deploy/vps`, `deploy/mac-render` | The production gateway's attested updater and backup; the LaunchAgent that keeps a render worker on the release its gateway runs |
| `scripts/tap-latency` | Tap, agent and push timing from the gateway's events |
| `evals`, `scripts/eval-metrics` | The [agent runner](docs/evals.md) against `lykta-gateway simulate` |

## Invariants

- A layout change touches `Core`, `Rendering` and the skill's `layout.md` or
  `controls.md` together. Gateway tests compile every JSON example in both, start
  every activity in the skill's `examples`, send every notification in
  `examples/notifications` and put every widget in `examples/widgets`, and
  do the same for the App Store cards in `iOS/AppStore/cards`. Look at a layout change with
  `just render` before shipping it.
- Every layout feature (node, key, enum case and value form the decoder
  accepts) is recorded while decoding and has a row, by exact name, in
  `Layout.introduced` with the release that first drew it. A new feature gets a
  row with the next minor version; released rows never change, and release
  admission enforces both. Decode enum values through `Choice` or record them
  with `Choice.record`, and mark a new value form explicitly; a feature that is
  never recorded is never gated. A request field the layout decoder never
  sees, such as a notification's `link`, gets its row and a
  `Layout.Requirement` that `Store` checks. The gateway alone adds `pressed`
  and `revision`, which only delivered content may hold. Enum type names are part of feature names, so
  renaming one fails release admission. SVG markup counts as the single feature
  `svg`; when the SVG subset grows, record its new elements and attributes. The
  gateway refuses a layout with `app_update_required` when the phone's reported
  layout version predates a feature in it; never let such a layout through.
- Admission measures both of Apple's 4 KB limits, the APNs payload and the
  activity's attributes plus content, for the push of the current phase and
  the end push, in the form the phone receives: pushes as the previous release
  encodes them, attributes and content with Foundation's slash escaping. Every
  accepted activity can therefore still end after a gateway rollback. `payloadBytes` reports that
  measurement only in PUT responses; reads never compress.
- Phones reporting layout version 0.8.0 or later get compact content, framed
  with the legacy fingerprint and deflated with `WireDictionary.v1`; the
  gateway stores the legacy form. Released forms and dictionaries never change:
  a new one takes a new prefix, and phones keep reading every released form.
- Rendering is bounded: layouts stay within the `Layout` budgets, and views
  never fetch or parse JSON. Only the Lykta widget's timeline provider, its
  entity query and its push handler call the gateway, each with a bounded
  wait; the Live Activity makes no network requests.
- A widget push is a coalesced invalidation: a change raises the phone's
  generation only when a place shows the widget or the phone's places are
  unknown, and the gateway sends at most one push per phone per
  `Store.widgetPushInterval`, counting pushes with an unknown outcome. It
  carries no content, so retrying it is safe.
- The widget credential reads only its own phone's widgets and sends their
  report; the widget extension never holds the device secret. `WidgetCache`,
  under its file lock, is the only owner of cached widget answers. It belongs
  to one widget credential and records an answer only while that credential is
  current, and only 410 `widget_deleted`, a 401, a new credential, Reset and
  its 64-entry limit remove cached content. Widget reports apply in the order
  of a `sequence` the app and extension share under that lock, and only
  fetched content the phone can draw counts as `fetched`.
- Template equality resolves to an ordinary boolean `if` during filling,
  including for press results. Never send the comparison to a phone.
  A partial PUT's `set` replaces existing data paths before cursor merging.
  Reject a patch that removes a path protected by a later tap.
- The app bundles the skill's `examples` folder, and its gallery draws and
  sends exactly those files, so every example must render in the app built
  from the same commit. A notification example names its media files, kept
  beside it, where the ids go. List a new skill file in `SkillFiles.c`,
  which compiles it into the gateway. Example times stay within two days of 1793000000;
  Core's `movingExampleTimes` moves them to the present for the gallery and
  `just render`. The App Store cards in `iOS/AppStore/cards` keep the same
  folder layout and time window; a card joins the skill's `examples` only
  when it teaches a technique the examples lack.
- The gateway is the only content authority. The app never calls
  `Activity.request`, authors content or schedules local notifications; it
  applies every readable gateway-computed `ActionUpdate` to a live activity,
  unless a newer answer overtakes it within `Model.tapInterval`.
  The gateway stamps each answer with its own clock, at least one millisecond
  above the last push and answer. Start completion and first observation
  advance the push fence. Only the newest unexpired revision can receive a
  paced refresh, without another alert or extending its stale date. `Store.claim` sends update and end pushes
  only in a later whole second than both. Preserve both rules so ActivityKit
  can order pushes and answers. On a phone that applies every answer, 0.22.0
  or later, a tap's own push also waits `Store.tapAnswerHold` seconds after
  the last tap, because a push that arrives while iOS builds the answer makes
  it build twice; never hold content the phone lacks. The app ends an
  activity only when the gateway reports it ended, or on Reset. The gateway's
  answer to End Activity, which names the activity by its id, is such a
  report.
- A press result drawn at the touch is the gateway's own, computed by `Presses`
  from the stored template and data and admitted like the press itself. It
  must look exactly like the update that follows, so anything the comparison
  cannot prove waits for the update. A new layout key or modifier gets its case
  in that comparison in the same change, and a new node its measured weight in
  `drawingCost`: iOS kills the widget extension at 30 MB, and the activity then
  never appears. Stored content, fingerprints, admission and the end push stay
  unmarked, and marks give way to content at the 4 KB limits.
- An activity or widget tap changes data only through the gateway, in the
  transaction that logs it: a toggle sets its boolean and a button applies its
  `set`, `add` and `now`, all read from the data before the tap. A tap counts
  only for a control the current data shows, and a result that fails to fill,
  fit or pass the phone's decoder version changes nothing. Widget and activity
  taps share one log and cursor per phone, and each names exactly one target.
  A PUT with a `cursor` keeps the stored values at paths changed by later
  presses on that target, where both data objects contain the path.
- Unknown stays unknown. A start or notification with an unknown outcome is
  never sent again. A missing report never ends an activity, except when the
  activity is absent from the first report of a new app install or update.
- A push token goes to the APNs environment that accepted it, starting with
  the one its phone registered with, and only `BadDeviceToken` moves it, once,
  to the other environment. An activity's updates go to its channel's
  environment.
- Stored layout templates are expanded: `parts` and node `use` never reach
  database layouts or the phone. Expand before filling, with copy-paste scope and errors at authored use sites,
  and bound expansion while copying by `Layout.maximumNodes`. `Parts` expands
  only the node positions `Layout` decodes, so a new node-valued key joins it
  in the same change.
- Saved parts belong to one phone, with at most 64 names. Saving expands
  saved references into snapshots, and activity and widget PUTs expand once
  inside the store transaction before filling, validating and storing the
  snapshot. Body parts shadow saved parts, and unused body parts are dropped.
  Data-only updates and taps use stored snapshots without library reads.
- `Store` commits every state change in one transaction. Ending fences later
  updates, updates coalesce to the latest revision, and starts and ends are
  never dropped.
- Migrations are additive, so the previous release runs on the new schema and
  a rollback needs no restore. Bump `Schema.version` only for a change the
  previous release cannot read; older gateways then refuse to start.
- Never run a second gateway with another gateway's APNs keys, even briefly:
  its channel cleanup deletes every channel its own database does not know.
- `lykta-gateway simulate` keeps its store in memory and pushes to
  `SimulatedPhone`, never to APNs. `evals/prompt.md` is the app's Copy Agent
  Setup paste for that phone, so change it with `copySetup()` in `Model.swift`.
- Agents pay most for what they write and for each tool call, not for what
  they read. Keep each step of the skill's sending path to one `lykta`
  command, fold steps agents would chain into the gateway or `lykta`, as the
  waiting PUT, `now` and `media` do, and spend input, such as longer docs or
  fuller answers, to save output or a call.
- `lykta` and `lykta.ps1` are one contract: the same commands, output, exit
  codes and setup in `~/.config/lykta`, so change both in one commit and
  extend `scripts/check-cli` with them. They need only sh with curl, or
  PowerShell 5.1 or later, never print the token, and retry only a refused
  connection, because only that proves a request was never sent. `lykta`
  writes only its own installed file, the SKILL.md of folders `lykta install`
  created and the `.render.png` beside a body file, each through a temporary
  file and one rename. It replaces only files that end with its `lykta-skill`
  line, refuses a symlinked skill folder, updates only from the gateway setup
  saved, and never lets a failed update change a command's result.
- A render stores and pushes nothing. `POST /v1/render/...` admits its body
  through the same `Store` preparation as the PUT it previews, saved parts,
  `now` and version checks included, and `RenderQueue` keeps its job and
  image only in memory, the image for ten minutes and only for its own phone.
  Only the worker token, whose hash `LYKTA_RENDER_TOKEN_SHA256` holds, claims
  and answers jobs, and the worker reaches the gateway, never the reverse.
- A phone registers only with a verified App Attest attestation of a new key
  over a challenge this gateway signed, or with a one-time invite an operator
  created. Never add a registration path without such proof.
- Tokens are stored only as hashes. Never log tokens, push tokens or payloads.
- Drawn notification avatars store expanded nodes under `sender.drawing`,
  never the media-id key `sender.avatar`, and a push packs them without
  decoding or admission, so content from a newer gateway survives rollback.
  Core admits still nodes once, at PUT, by an exhaustive walk. Stored phone
  reports keep `image` and `initials`; `avatarFailure` travels only in the
  report query, and an unknown value never discards a report.
- The notification extension draws a node once, at scale 4 with a two-second
  deadline and no measuring render. `AvatarView` owns the viewport for the
  extension and the gallery, and the initials never depend on it.
- The notification extension talks only to its own gateway, with the fetch
  token its push carries, and follows no redirect. A fetch token is created
  when a notification is claimed for sending and authorizes only that
  notification's device routes, its report and the media it names, until the
  notification expires; the extension never holds the device secret.
- Media belongs to the phone that uploaded it: a notification may name only
  its own phone's media, of the kind its field expects, and `Store` removes a
  file a day after its last upload or reference, never sooner, within the
  per-phone cap.
- Every state change, push attempt and phone observation becomes an event in
  `Store`, so a phone's problems can be debugged from the gateway alone. Events
  carry IDs, states, fingerprints and errors, never tokens, activity or
  notification content, or media.
- Boundaries decode into validated types: enums for states, UUIDs for ids,
  `PushToken`, `Name` and `APIError.Code`. Invalid input fails at the
  decoder with a JSON path; stored rows that fail to parse throw rather than
  default.
- Mutable state has one owner: an actor, the main actor or a `Mutex` inside a
  `Sendable` class. Never silence isolation with `@unchecked Sendable` or
  `nonisolated(unsafe)`, which `just test` refuses; pass identifiers, not ActivityKit
  handles, across tasks.

## Code design

- Delete before adding. Each layout key, API field and `LYKTA_*` setting is a
  contract with agents, installed phones and self-hosters, so reuse or extend
  what exists and remove what a change makes redundant in the same commit.
  Declarations stay `private` unless another file needs them, and every
  parameter, option, setting and endpoint has a current caller.
- Values in, values out. `Core` reads no clock, file or network, and logic that
  depends on time takes it as `now` or `at:` so tests choose it. I/O stays in
  the types that own it, such as `Store`, `APNs`, `GatewayClient` and
  `EventQueue`.
- Alternatives are enums with associated values, as `Outcome` and
  `Model.Phase` are, not flags and optionals that allow contradictions.
- Failures are explicit. An error an agent, phone or operator sees says what to
  change, with a code or JSON path. `preconditionFailure` is for a broken
  internal guarantee, never for input from a phone, an agent or the network.
  Use `try?` only where `nil` is the meaning, such as trying another value form
  while decoding, or where nobody could act on the error, such as a client
  that drops its connection, and never return a default that hides a failure.
- One path. Compatibility lives where the wire needs it: `Layout.introduced`,
  additive migrations and the device API. Inside, replace rather than wrap:
  delete superseded code in the same change and add no flag, alias, fallback or
  extension point for a future need. A protocol needs a second conformer
  today, as `PushService` has `FakePush`.
- Test behavior at a boundary that can catch a plausible defect: gateway tests
  drive `API.handle` against an in-memory `Store` and `FakePush`, and Core
  tests decode real JSON and assert the exact message and path. Name each test
  for what it proves, use `@Test(arguments:)` for cases of one rule, and don't
  test private helpers or restate the implementation.

## Swift and SwiftUI

- The app and extension targets default to main-actor isolation with approachable
  concurrency, so their code, async functions included, runs on the main actor
  unless marked. Move work off it with a `nonisolated` type and a `@concurrent`
  function, as `Example.load` does, never with `Task.detached`.
- Prefer task groups, and `.task(id:)` in views, which SwiftUI cancels with
  the view. Start an unstructured `Task` only at a synchronous UI or lifecycle
  boundary, and store one that outlives its action, like `Model.runTask`, so
  its owner can cancel it. Code runs uninterrupted only between `await`s, so
  recheck what the next step relies on, as `Model.sync` rechecks the
  credentials on a 401.
- The notification extension is `nonisolated` and prepares each notification
  on the thread iOS calls it on, because its content handler is not `Sendable`
  and cannot move into a task. Its instance owns the best content and the
  handler under one lock shared with `serviceExtensionTimeWillExpire`, takes
  the handler out before calling it exactly once, and never renders under that
  lock. Every wait there is bounded, so the notification arrives within iOS's
  budget.
- A tap intent may run right after the system launches the app in the
  background for it, so intents only forward the action through `ActionSender`,
  which `LyktaApp.init` registers; register new intent dependencies there too.
  Intent titles and descriptions never name an Apple product such as iPhone,
  because App Store Connect rejects such a build after upload (ITMS-90626).
- `Rendering` runs in the widget extension for every presentation of every
  update, so `Core` parses and derives while decoding and node views only map
  values onto concrete SwiftUI views. Type erasure stays in `NodeView`'s
  modifier fold, whose types are known only at runtime, because `AnyView`
  rebuilds its subtree whenever the wrapped type changes. Child nodes are
  identified by position, since a layout names them only through the `id`
  modifier; app lists use their elements' IDs.
- The widget extension is not running while an activity shows, so anything
  that changes with time uses views the system keeps current, such as
  `Text(timerInterval:)` and `ProgressView(timerInterval:)`; only the app
  (`LYKTA_APP`) runs a `TimelineView`.
- `Model` is the app's one `@Observable` owner. Views take it as a plain `let`,
  change it only through its methods and hand leaf views the values they draw,
  since SwiftUI redraws a view when a model property its `body` reads changes.
- App screens explain themselves through system controls, layout and visible
  state; add copy only where the user would miss a consequence, as the Reset
  confirmation does. Text follows Dynamic Type, capped only to match the Lock
  Screen (`LockScreenCard.textSizes`) or to keep a control small with
  `accessibilityShowsLargeContentViewer()`. Custom drawings carry an
  accessibility label or are hidden.

## Dependencies and style

`Core` has no dependencies. `Gateway` may depend only on packages from
`github.com/apple`, pinned to exact versions; CI enforces this. Prefer Apple
frameworks and adapt the design to them rather than adding packages. `Core` and
`Gateway` also build on Linux, where CI tests them, so import
platform-specific modules behind `#if canImport`, as `APNs.swift` does for
`CryptoKit` and `FoundationNetworking`. Use Swift 6 language mode, Swift
Testing, and no code comments.

## Documentation

The Markdown files are as much a part of Lykta as the code. Update the README,
this file, `PRIVACY.md`, `docs/` and both skills in the same commit as the
change they describe, and fix stale text wherever you find it. When the app or
gateway changes what it stores or sends, update `PRIVACY.md` and tell the
maintainer, because the App Store privacy label must match.

## Commands

| Command | Use |
| --- | --- |
| `just test` | Release and deploy tool tests, Core and gateway tests, then `scripts/check-cli` with sh and PowerShell; CI runs them on Linux |
| `just ios` | Compile the app, its extensions and `LyktaRender`, without signing |
| `just gateway` | Run the gateway locally with `LYKTA_*` settings |
| `just image` | Build the gateway container |
| `just evals <options>` | Run fresh agents on `evals/tasks`; options go to `harbor run`, and [evals](docs/evals.md) explains endpoints, costs and results |
| `just render <inputs>` | Draw request bodies or bare layouts (files, directories, inline JSON or `-`) as PNGs and one `sheet.png` in `.local/renders`. `--only lock,expanded,small,circular` and `--dark` narrow it. It needs the logged-in Mac session, not SSH alone. `--xcode` is slower, the only way to draw `standby` and `smartstack`, and leaves the project open in Xcode, so close it there before removing the worktree. [What differs from a phone](docs/architecture.md#decisions) is in the record; check `accented` on a phone |
| `just screenshots` | Compose the App Store slides into `.local/screenshots`, reusing captures from `~/Library/Caches/lykta/captures` until what they show changes |

Device behavior, such as how a layout looks or whether a push arrives, needs a
run on an iPhone; compiling proves neither.

## Release

Tag the commit that a push to `main` ended on. Use an annotated
`MAJOR.MINOR.PATCH` higher than every previous version. A patch fixes existing
behavior, a minor adds compatible functionality and a major changes what an
installed phone, agent or self-hoster relies on. New layout features require
an `X.Y.0` tag matching their new rows in `Layout.introduced`.

Write the tag message as a Markdown list of user-visible changes since the
previous version, one short sentence each, without a heading or introduction.
It becomes the GitHub release notes, What to Test and What's New verbatim.

The [release workflow](.github/workflows/release.yml) owns the stages.
Read the [release decisions](docs/architecture.md#release) before changing them.

1. Validate the tag and feature table before granting credentials. Build the
   gateway and archive alongside CI on the tagged commit. Missing CI fails
   after two minutes, running CI after 35. Publish nothing until it passes.
2. Attach the gateway and its attestation before publishing the immutable
   prerelease. The VPS verifies both, backs up SQLite and keeps the previous
   binary for rollback. Require a successful gateway job and a public
   `/v1/version` at least as new as the tag before uploading the checked IPA.
3. If an upload started, wait for that build instead of uploading again.
   Select the exact uploaded build for both reviews. TestFlight success promotes the GitHub release, marked Latest
   only if still newest. Without external groups, skip beta review.
4. Submit for App Review with manual release. Never withdraw a version
   waiting for review, in review or awaiting release. After the older version
   ships, the maintainer's automation reruns `app-store`.

For a transient failure, rerun failed jobs in the original run only while
the tag is newest. Never move a tag. Ship a code fix as the next patch.

## VPS gateway and host watchdog

The VPS deployment places the production gateway and its dedicated tunnel on
`llm-router-hostup` as separate systemd services, accounts and credentials
from llm-router. The repository's `deploy/vps` owns installation and attested
release pull.
Its backup destination must preserve the 14-day deletion promise in `PRIVACY.md`;
the indefinitely locked service-state repository cannot do so. Never run another
gateway with these APNs keys, including a candidate or rollback copy. Fence and
drain the writer before moving its state, and copy newer state back before a
rollback to another host.

`~/configs/services/host-watchdog` owns the VPS watchdog and the independent
Mini and Linux heartbeats. It uses the local gateway to alert when a host goes
silent. A Lykta or VPS outage silences alerts; this is an accepted risk. APNs
keys, the tunnel credential, backup credentials and the watchdog's Lykta token
are untracked and have recovery sources outside the VPS.

The gateway holds shared admission from a request's first bytes through its
response and from a claim through its delivery, and the updater takes it
exclusively before every switch, stop or restart. Never unlink a lock file to
reopen admission. Give a container a stop grace period of 30 seconds.
