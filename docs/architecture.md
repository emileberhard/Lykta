# Architecture

## Goals and constraints

- An agent shows a native Live Activity with one HTTP request, in nearly any
  layout ActivityKit can display, without an app update per layout.
- An agent tells the user about a moment with one HTTP request, as a
  notification from a sender it names, with the picture, sound and image the
  agent chooses; nothing is bundled into the app.
- An agent keeps a native widget on the Home Screen with one HTTP request, in
  the same layout language, and keeps it current by sending data; it stays
  until the agent deletes it.
- An agent sees what it designed, in light and dark, before it sends it, with
  one command and without the phone.
- What an agent writes is the activity, widget or notification itself. Output tokens
  and tool calls are an agent's dominant cost and latency, so sending, timing
  and checking delivery take one command each, while the docs may be long.
- One person can self-host the gateway. Apple Push Notification service is the
  only external service; previews also need a Mac the operator runs.
- The codebase stays small: two Swift packages, Apple frameworks first, and
  third-party dependencies only from Apple's GitHub organization.

Non-goals for now: hosted multi-tenant service, platforms other than iPhone.

## Flow

```mermaid
sequenceDiagram
    participant Agent
    participant Gateway
    participant APNs
    participant Phone
    Phone->>Gateway: register, report push-to-start token
    Agent->>Gateway: lykta put: layout + data
    Gateway->>Gateway: validate, compress, persist
    Gateway->>APNs: create channel, push-to-start
    Gateway-->>Agent: status once APNs answered
    APNs->>Phone: start
    Agent->>Gateway: PUT data
    Gateway->>APNs: broadcast update
    Phone->>Gateway: report activity states
    Phone->>Gateway: button press or toggle
    Agent->>Gateway: GET actions after cursor
    Agent->>Gateway: POST media, PUT notification
    Gateway->>APNs: alert push with media IDs and a fetch token
    APNs->>Phone: notification extension
    Phone->>Gateway: fetch media, report with the fetch token
    Agent->>Gateway: PUT widget
    Gateway->>APNs: widgets push, at most one per interval
    APNs->>Phone: reload Lykta widgets
    Phone->>Gateway: fetch each placed widget with the widget credential
```

## Decisions

**Layouts are data rendered by native views.** The language is a tree of
SwiftUI primitives and modifiers decoded by `LyktaCore`. `Rendering` maps each
node to its SwiftUI view. The widget and the app both compile it, so the app
shows each live activity with the Lock Screen's views, text sizes and height
limit. Only the app target defines `LYKTA_APP`, which swaps
`ProgressView(timerInterval:)`, a bar the app would redraw every frame, for a
`TimelineView` that redraws it a thousand times over its interval; the widget
keeps the bar the system animates. Fixed templates would limit what agents can show, an extension cannot
run downloaded code, and images lose live timers and text quality. A new
primitive needs an app update; until then the phone shows the activity's title.

**Artwork is SVG drawn natively.** Agents write SVG fluently, so the `svg`
node takes ordinary markup instead of a new drawing vocabulary. `LyktaCore`
parses a bounded subset, without external references, scripts or CSS, into
paths, paints and text, so the gateway rejects what the phone cannot draw;
`Rendering` draws it with `Canvas`. HTML and JavaScript stay out because an
extension cannot run web content or downloaded code, and pushes cannot carry
images.

**One decoder validates and renders.** The gateway and the phone compile the
same `Layout` type, so a layout the gateway accepts renders on the phone, and
agents get errors with JSON paths when they send it. Budgets on bytes, nodes,
depth and modifiers keep rendering bounded.

**Parts shorten authored layouts without changing the wire.** A template's
root `parts` maps names to nodes, and `use` copies one into any node position.
Core expands parts before filling, without data, so placeholders and `each`
variables have copy-paste scope at the use site; use-site modifiers append to
the copied modifiers. Nested parts are allowed, cycles and unused body
definitions are refused, and expansion counts nodes as it copies, stopping at the layout
budget before an exponential graph can build its result. This reuses the
existing template filling and decoder rather than adding parameters or phone
features. Admission validates the authored template with errors mapped back to
parts, then stores only the expanded template. Data-only updates and taps refill
that stored template, so a 0.7.1 gateway can still read and update it after a
rollback; neither `parts` nor `use` needs a `Layout.introduced` row. The trade-off
is unchanged stored and push size: this saves agent output tokens, while
Deflate already compresses repeated nodes on the wire.

**Picker selection is one data value.** A repeated button writes its
stable ID. Template filling resolves `if.equals` against the same scoped
data for previews, press patches, updates and widgets. Two JSON scalars
compare without conversion. This preserves the existing `if.bool` feature
gate and avoids a new phone decoder or a flag per option. A gateway
rollback can deliver stored content but cannot refill an equality template
until it is replaced.

**Saved parts are snapshots in the template.** Each phone owns at most 64
named node templates in the gateway's `parts` table. Agent PUT, GET and DELETE
use the phone's agent token. Saving checks only that the value is a node within
the byte limit, because a template binds no data and picks no presentation;
the node budget, decoding and every path-bearing error stay at the use site,
where errors name the saved part as `parts/NAME`. Saving expands other saved
references, and activity and widget
admission expands body-first, then saved parts, once inside its transaction.
That prepared value feeds filling, validation, payload sizing and storage.
Only body definitions must be used. Data-only updates and taps use the stored
snapshot, so library edits never silently change existing content.

Core takes `SavedParts` (`[Name: JSONValue]`) by value and lists external
references without I/O: every `{"use": name}` object anywhere in the JSON,
so only `Parts` knows node positions and a stray match costs one missed key
lookup. Store reads only referenced nodes by the composite
primary key in one query, and skips it when there are none. Unknown-reference
failures additionally read just the library's names for the diagnostic; no
unreferenced node is loaded. Events `part.put` and `part.delete` contain the
name and fingerprint only. The additive STRICT table cascades with its phone,
so schema version 1 and rollback readers remain compatible. Copy-paste
snapshots reuse the existing expansion and template machinery instead of
introducing live dependencies or invalidation. Refreshing a saved outer part
or an existing layout requires explicitly sending it again.

**Avatars are 64 pt viewports drawn by the extension.** A notification's
`sender.avatar` is either an uploaded media id string or a node object. The
gateway expands saved parts inside admission, preserving authored origins,
then Core decodes the expanded
node with its existing date strategy and feature log, recording
`notification.avatar.node` at 0.17.0. Placeholders and `each` have no data and
are refused before decoding. A pure exhaustive walk over decoded nodes and
modifiers refuses interaction, interval progress, timers, relative dates and
environment conditions with their paths; fixed values remain available. This
keeps decoding shared and makes a new typed case demand a stillness decision.
Device rendering also excludes linear progress and `linearCapacity` gauges:
ImageRenderer produces placeholders for those UIKit-backed views. Circular
progress and the other gauge styles remain available.

The stored request uses `sender.drawing` for the expanded node and preserves
`sender.avatar` for media ids. Previous gateways ignore the new storage key,
so rollback can still send a notification without its drawing. Idempotency
compares expanded canonical requests; changing a referenced part conflicts,
and deleting it produces an unknown-part error. Neither changes queued content.
`notification.put` records `avatar: drawing` and `avatarFingerprint`, never the
node. Admission returns the packed drawing and requirement once. PUT measures
the same payload builder as delivery, which packs the stored snapshot without
decoding or validation, so a
rollback can still send nodes a newer writer accepted. The real APNs payload
is measured with its complete packed drawing; an
oversize error names the drawing and compressed bytes when its encoded payload
share, including Base92, exceeds the body and title shares.

`PackedNode` carries the frozen `~1` frame (eight-byte fingerprint, dictionary
Deflate, Base92). `CompactFrame` owns that framing for both activity content
and nodes; existing activity fingerprints, dictionaries and bytes do not
change. The notification envelope retains an invalid drawing for separate
bounded decoding, so it still delivers with initials. The extension prefers a
photo, then a drawing, then the independent Core Graphics initials. It draws
`AvatarView`, the shared 64 × 64 pt viewport with light color scheme, body
font and default Dynamic Type size, at scale 4 exactly once, with no measuring pass,
background lifting or render cache. The gallery retains a decoded node and
draws the same viewport directly on the
main actor, without a deadline or PNG round trip.
Art, padding, then background gives ordinary composition in that viewport.

A pending render has a two-second deadline; queued expired work is skipped
and late results are discarded. One lock owns the extension's completion
handler and best content, so system expiry and normal completion cannot both
deliver. Media, donation and report waits remain bounded. Drawings report the
old `image` avatar value; fallback reports `initials`. Only the report URL's
`avatarFailure` query carries `frame`, `inflate`, `decode`, `deadline` or
`render`, and only the received event stores known values; unknown values
are ignored without losing the report. Stored phone reports retain the 0.16
shape for rollback.

**Older phones get what they can draw.** The gateway deploys before each app
release, so it often runs a newer decoder than a phone. While decoding, `Core`
records every feature a layout uses (node kinds, keys, enum cases and value
forms such as a bare number) and looks each up by exact name in
`Layout.introduced`, the release that first drew it; the tests fail when the
skill uses a feature without a row. Every phone reports the newest row it was
compiled with, so self-built apps are judged by their decoder rather than their
marketing version; apps from before that report fall back to their version
string. The gateway gates the filled content of every PUT, including data-only
updates, and refuses with `app_update_required`, naming the feature, its JSON
path and both versions, so the agent can resend without it or ask the user to
update. A decoder version is learned only when the app runs, so the refusal asks
the user to update and open Lykta once. For anything the table still misses,
the phone reports whether it could read each content it observes, and the
activity's status shows that as `layoutReadable`; an update that arrives while
the app is not running goes unobserved until it next runs.

**The gallery bundles the skill's examples.** The Xcode project references the
skill's `examples` folder, so the app shows the same files the gateway serves,
drawn offline by `Rendering` before anything is sent. Fetching them from the
gateway would need a connection and a listing endpoint, and could show layouts
newer than the installed app draws. The Dynamic Island previews approximate the
system's regions and hold text to the sizes Xcode's previews draw: expanded
between large and xxxLarge like the Lock Screen, compact and minimal at large.
The Lock Screen card takes its content's height at the card's width up to 160
points and, as a phone does, centers taller content and cuts off its top and
bottom. The expanded island follows measurements of an iPhone and of Xcode's
previews, which place its regions as a phone does but not its height: regions
start 18 points inside the top and sides; `leading` and `trailing` stay beside
the camera while each is at most 120 points wide, or fits beside `center` with
default spacing, and otherwise move below `center`, or below the camera
without one; `center` starts below the camera and `bottom` under whichever
region ends lowest, with SwiftUI's default spacing. A side is too wide when
it takes more than that space if offered unlimited width, and two moved sides
share their row. The island takes its height from the regions' ideal sizes
plus an 18-point bottom margin, between 84 and 160 points, then offers the
regions below the camera the rest of it as a `VStack` would: flexible content
fills a short island, and past 160 points text with a `minimumScaleFactor`
shrinks and wrapping text loses lines before content more than 147 points
below the top is cut off. Timers ignore these limits in the app and follow its text size.
Only a phone shows the real presentation. Sending an example
is an ordinary PUT with the agent token to one activity named `example`, so
trying several updates one activity instead of spending the push-to-start
budget, and the gateway stays the only content authority.

**`just render` draws through a resident Mac app.** Xcode's previews build and
launch a preview host for every image, about eight seconds each, although a
layout is only data. The render engine is `LyktaRender`, a Mac Catalyst app
that compiles `Rendering` and the gallery's views in `iOS/Previews`, stays
running and draws each request in an iPhone's width, scale and default text
size, so one request of many inputs takes about a second. It runs sandboxed
without file access: `scripts/render` writes requests to its standard input and
reads one line of PNGs per request from its standard output, and the app orders
its window out so nothing appears on screen. It captures with `drawHierarchy`,
because ImageRenderer draws placeholders for UIKit-backed views such as linear
progress and switches. `scripts/render` keys the built app by the sources that
draw it and the Xcode version. For `just render`, a supervisor per checkout
owns the app's lifetime, so concurrent runs share one app: it draws one request
at a time, fails a request whose app exits or stalls and restarts it, and stops
after ten idle minutes, so worktrees leave nothing running.
A resident simulator drew within a point of Xcode, but Apple licenses the
simulator only for developing apps, while a Mac app may serve anyone, so the
gateway can render for agents with the same engine. Catalyst lays out an iPad
app at 77% and picks the system font's tracking for that smaller size, so text
runs up to 4% wider than on a phone and can wrap a line earlier, so text that
fits the render's width fits the phone's; line heights differ by up to a
point. The engine draws what the gallery draws, not
the system's containers, so StandBy and the Smart Stack, the lightened Lock
Screen tints and vibrant accessory widgets remain Xcode's, through `--xcode`.

**Agents preview through the gateway on the operator's Mac.** An agent that
cannot see its layout designs blind, and trying a draft on the phone spends
the push-to-start budget and needs the user to look. `lykta render` posts the
body a PUT would send to `POST /v1/render/{activities,widgets,notifications,parts}/{name}`,
which runs the PUT's own preparation in `Store`, saved parts, `now`, version
and size checks included, but stores and pushes nothing, so a preview that
draws is a PUT that the gateway accepts. SwiftUI does not run on the Linux gateway, so a
worker on a Mac, `scripts/render --worker` kept running by `deploy/mac-render`,
long-polls `GET /v1/render/jobs` with its own token, draws each job in light
and dark, and answers with one sheet and a warning for content taller than
the system shows. One worker polls serially per gateway. Only the newest
poll can claim a job. An older wait expires normally so overlapping workers
cannot wake each other in a loop. A restart leaves claimed jobs alone.
The worker is the only client of its checkout's renderer, so
it owns the app itself rather than going through a supervisor: it builds the
app and draws once before it claims a job, keeps it running for as long as it
runs, starts it again before a job when it has exited, and fails a job whose
app stalls for ten seconds, well inside the gateway's 25-second answer window,
then starts it again before the next one. A job therefore never waits for a
cold start after a quiet spell, and an idle worker costs about 70 MB and no CPU.
The app holds a user-initiated `ProcessInfo` activity, because App Nap otherwise
slows a hidden app's first draw after twenty idle minutes from 0.2 to 3.3 seconds. The worker reaches out, so the Mac
needs no inbound port, and the gateway's `RenderQueue` holds jobs and images
in memory only: at most 16 waiting, two per phone, each image for ten minutes
and only for the phone that asked. The worker follows the release its gateway
reports instead of being deployed by the release, so a release never waits
on the Mac and the renderer draws what its gateway admits; a gateway without a worker answers `render_unavailable`, and the
agent falls back to the phone. Rendering on the phone was the alternative; it
needs the app open and the user present. The engine draws the gallery's
views, so the phone stays the judge of the final look.

**Every started example asks to lock the phone.**
iOS keeps an app's own Live Activity out of the Dynamic Island and banners
while the app is in front, so starting an example seemed to do nothing. Once
ActivityKit reports the example active, `Model` shows `LockHint` over the app,
and going to the background or Not Now hides it. It shows after every start,
because showing it only until the app was first left made later starts look
broken again. The hint and the Start button wait for ActivityKit rather than
the PUT's answer, because the gateway accepting a start does not prove the
phone shows it, so the button's spinner lasts until the activity shows, for at
most 10 seconds.

**First launch introduces Lykta and waits for the agent's hello.** A new
install opens on `Onboarding`, not the home screen: what Lykta shows, a page
that explains notifications and asks for them when the user continues, as
Apple's guidance has a screen give the reason before the system alert, then
Connect, which copies the agent setup and waits until ActivityKit reports a
live activity other than the gallery's `example`. `lykta setup` starts such an
activity, a short hello that dismisses itself, so the agent's first command
proves the token, the gateway, APNs and the phone together, and the user sees
it arrive. The gate encourages without blocking: Set Up Later opens the home
screen. `Model` keeps two `UserDefaults` flags. `onboarded` is set on the first
launch of a release that has it, to whether an earlier release already ran,
read from `bundleVersion`, so existing installs skip the introduction.
`agentConnected` latches when the first agent activity appears and Reset
clears it; while it is set, Copy Agent Setup moves from the home screen's
filled button into its menu. Asking the gateway whether an agent ever wrote would
need a device API field, and the phone already observes the activity.

**The app shows each activity's times and ends it through the gateway.**
Each card on the home screen has a header with the activity's title, status
and last change, and a menu with Details, a sheet with its times and name, and
End Activity. The logo above shrinks and drops its line of text while a card
shows, so the cards start higher. The home screen reads ActivityKit as it
appears, so the logo does not change size on launch, and not in `Model.init`,
which a tap's background launch would wait for. The gateway returns the times in its answer to the device report
the app already sends, for the activities that report lists, so they cost no
request of their own and reach only the phone that shows them: `startedAt`,
`updatedAt`, which a start, an accepted change or a tap sets, and `endsAt`,
when the activity ended or will end: at the earlier of its `endAfter` and the
gateway's limit before iOS's, or after iOS's eight hours without one. Gateways
before 0.11.0 do not set `updatedAt`, so an activity one of them last changed
shows no change time, or after a rollback an earlier one, until it changes
again. An agent reading `GET /v1/activities` keeps the fields it had; no agent
needs these yet. End Activity sends `DELETE /v1/device/activities/{id}` with
the phone's secret, so it ends the activity the phone shows and never a newer
one an agent started under its name. The gateway ends it as with
`dismissAfter=0` and answers once that is committed, and the answer is the
gateway reporting the end, so the app removes the activity itself instead of
waiting for the end push, which may be late or fail, and its next report marks
the activity dismissed. The header shows Ending only while the request runs.
The app offers End only for an activity whose times the gateway sent, so with a
gateway before 0.11.0, which has neither the times nor the route, it offers
none.

**Push-to-start and broadcast channels.** The gateway starts an activity with
the phone's push-to-start token and updates it through a broadcast channel it
creates per activity, so the app never has to run to forward update tokens.
The cost is the Broadcast capability and channel cleanup: the gateway deletes a
channel five minutes after its activity ends and sweeps orphans at startup.

**Channels store no message, and a throttled update keeps trying.** The
gateway creates each channel with Apple's No Message Stored policy, so an
update reaches only the phones connected to APNs when it is sent, and a phone
that was offline keeps its old content until the next change. Most Recent
Message Stored would hand such a phone the newest content when it returns, and
0.20.6 created every channel with it. Apple gives a storing channel a much
lower publishing budget and publishes neither figure. Measured on 2026-11-12
in the development environment, at one update a second, a new storing channel
took ten updates and then one about every two minutes, and a new channel
without storage took thirty and the next one a minute after the first. Cards
such as a remote control or a print's progress had sent sixteen in ten minutes
without storage and never been throttled. 0.20.7 therefore went back to No
Message Stored; a channel 0.20.6 created keeps its policy and budget until its
activity ends.
When Apple answers 429, the gateway backs off, up to five minutes between
attempts, and keeps trying until Apple accepts the latest revision or the
activity's eight hours are over. It does the same when Apple is unreachable or
fails: giving up after five attempts, as it did through 0.24, took 30 seconds
and left a finished card on the phone, and the last update unsent, after any
longer outage. Only a refusal ends the attempts at once. Starts and channel
deletions still stop after five.

**Immediate updates are paced per activity.** Apple delivers a priority 10 push at once and counts it toward an
hourly budget it does not publish, which the app's
`NSSupportsLiveActivitiesFrequentUpdates` raises; a priority 5 push costs no
budget, and iOS may group, delay or drop it to save power. Until 0.20.7 only
alerts and ends went at 10. Twice in two weeks, on 2026-11-12 and 2026-11-17,
a phone in use on cellular kept a bus card several minutes old while Apple
accepted four and then six updates for it, among them unchanged content its
sender sent again every second minute, so sending the same content again at
priority 5 does not repair it. The gateway therefore sends an update at
priority 10 when it carries an alert or when the activity's last accepted
priority 10 update is at least `Store.immediateUpdateInterval` old, and at 5
otherwise. A card that changes once a minute goes entirely at 10, and a
burst, such as taps on a remote control, spends one such push per half minute
while the rest keep priority 5's best effort. The final paced update gets
one more opportunity at 10 when the interval opens. An immediate update
claimed before the first phone report also gets one after that report because
the phone may have joined the channel too late. The additive
`refresh_revision` and `refresh_from` columns bind this to the accepted
revision and its original stale date across restarts. A new revision,
staleness, expiry or end supersedes it. The refresh has no alert and uses
the same backoff. It costs a push even if the original reached the phone. `Store` decides when it claims the update and
records the time only when Apple accepts it, so an update Apple throttles
keeps its priority. Unmeasured: the size of the budget, and what iOS does
with priority 10 pushes beyond it.

When an agent's PUT changes content within `Store.tapAnswerWindow` of a tap,
the gateway also sends it at priority 10 if the last accepted priority-10
update is at least `Store.tapAnswerInterval` old, because the user is waiting
for that answer. The cost is up to one immediate push every three seconds
while the user keeps tapping, and its effect on the budget is unmeasured.
The tap's own fallback push follows the regular interval once its hold, described
with taps below, ends. Claiming a
push moves its alert and urgency aside, and a retry or restart puts them back
unless a newer PUT set its own. Its event records the priority, the
time since the previous request to that APNs origin and, on an update, the
reason for its priority.

On Linux, an unauthenticated request on the APNs push origin stayed fast at
60 and 100 seconds idle and paid a fresh connection's cost at 130 seconds.
While an activity is starting or live, delivery checks its APNs environment
every five seconds. An existing push-origin connection that has been idle
for at least 90 seconds gets a keyless GET with no device, channel or payload.
The probe and pushes share the same session.

A full PUT at a scheduled end retires the old activity in the same
transaction even if delivery has not run yet. Its name can then start a
new activity with its own channel and start alert. Data alone cannot
restart it.

**Each token finds its APNs environment.** A token works only in the
environment of the build that obtained it, and a phone can move between Xcode,
TestFlight and App Store builds while staying registered. iOS keeps an
existing push-to-start token across such an update, so one phone can hold a
development push-to-start token and a production notification token. The
gateway sends a token to the environment the phone registered with until
APNs answers `BadDeviceToken`; then, if it has a key for the other
environment, it records the token's hash as moved and sends it there from
then on.
A second `BadDeviceToken` clears the token. Apple advises against retrying
`BadDeviceToken`, so each token gets one move. Because the gateway records
which token moved, a replacement token starts over, even one an older gateway
stored after a rollback. An activity's updates go to the
environment its channel was created in, because channels never cross
environments, and a start whose token moved gets a new channel.

**The layout travels in the push.** `ContentState` carries the title and the
layout JSON, canonical with sorted keys and unescaped slashes, raw-deflated;
the phone decodes it once. A phone that reports layout version 0.8.0 or later
gets the compact form: `~1`, then a JSON-safe base-92 text without quotes,
slashes or backslashes, of the legacy fingerprint's eight bytes, big-endian,
followed by the layout deflated with the preset dictionary
`WireDictionary.v1`. The gateway stores the legacy form and encodes each push
for its phone, so the fingerprint in events stays the same for both forms, and
a compact layout that fails to inflate still reports `layoutReadable: false`
under its fingerprint. The 32 KiB dictionary was trained with zstd's COVER
algorithm on the canonical filled examples and layout.md's snippets at commit
53a182f; held out, it shrank the deflated layouts by 39%, and both usage
designs' content by 24% together with the denser text.
Released forms never change: a new dictionary or framing takes a new prefix,
and phones keep reading the old ones. Apple allows 4 KB twice:
for the APNs payload, and for the activity's attributes and content together.
Before accepting a start, update or tap, the gateway measures the push for the
activity's phase, the end push with the longest dismissal date, and the
attributes with the content, in the form the phone receives. Pushes are
measured as the previous release would send them, so a rollback can still
deliver and end everything it accepted; the attributes and content keep
Foundation's slash escaping, because iOS does not document how it counts them. The PUT response reports the larger push as
`payloadBytes`. A refusal names the limit that failed and estimates, with at
most 48 compressions in the phone's form, how many bytes the costliest JSON
paths take, counting identical copies together. Containers count
as well as long values, and a container whose cost one path inside it explains
gives way to that path. The estimates overlap, so the message says they do not
add up.

Release 0.8.0 admitted by the legacy form with escaped slashes, so 0.7.1 could
deliver all it accepted; from 0.9.0 admission measures each phone's form as
sent. After a rollback to 0.8.0, activities larger than its measure allows keep
delivering and can end, but updates and taps that keep them that large are
refused until 0.9.0 or later runs again. Only TestFlight and
development builds can downgrade a phone: pushes after its report use the
older form and its version's features, nothing is resent, and an activity it
can no longer read stays as it was until its next update or end, or until iOS
removes it. An activity admitted larger than the older form allows can no
longer update or end by push and stays until iOS removes it.

**Taps travel through the gateway.** Activity and widget intents post the tap
with the device secret. In one transaction the gateway verifies the control
is still shown, applies its toggle or its `set`, `add` and `now` effects from
the pre-tap data, admits the result, and logs the action with its affected
paths. A result the phone cannot draw or that exceeds its limits changes
nothing. Activity taps that change data return `ActionUpdate` with the
content, `timestamp`, `from`, `staleDate` and `relevanceScore`. Unchanged
activity taps, duplicate action IDs and widget taps return 204. That covers
steppers, resets and pause buttons without a scripting language or an agent,
and anything richer stays with agents.

The phone applies every readable answer to its live activity unless a newer
one overtakes it. It records
whether its prior fingerprint matches `from`. ActivityKit orders the
answers and pushes. On an iPhone 14 Plus running iOS 27.0.1, it rejected older
local writes and APNs pushes, including local writes 0.1 ms apart, and
accepted a local answer stamped a second ahead without waiting. Equal stamps
used the last write. A fresh activity also rejected stamps older than its
creation on the phone, even when its start arrived with an older stamp.

The gateway gives each answer the later of its arrival, the last claimed push
and the last answer, plus 1 ms. Update and end pushes wait for a whole-second
timestamp above both the last push and last answer. The fallback push can
therefore wait until the next second, with coalescing and the existing 250 ms
delivery wake-up bound. Start completion and the first report of the activity
advance the push fence too. Neither the claim nor even APNs acceptance
proves the phone has created it yet. This ordering still relies on the
gateway clock keeping up with the phone's creation clock.

A phone that applies every readable answer, Lykta 0.22.0 or later by its
reported app version, already shows a tap's result, so the gateway holds
that tap's own fallback push for `Store.tapAnswerHold` seconds, and each
further tap holds it again. A push that reaches the phone while iOS still
builds the answer costs one more build before anything is drawn. On an
iPhone 14 Plus running iOS 27.0.1, with the draw slowed to 405 ms, pushes
Apple accepted 37 and 187 ms after the update call drew after 681 and 697 ms,
while pushes accepted from 217 ms on, and all pushes at the unslowed 265 ms
draw, changed nothing. On an iPhone 17 Pro running iOS 27.2.1, a remote
control that drew in about 630 ms took 1,250 ms with a push accepted 174 ms
after the update call. Sent in the next second, the push arrived between 0.1
and 1.4 s after the answer, so it also met later taps: with taps 1.07 s
apart on the slowed test phone, 5 of 22 drew 110 to 250 ms late with only an
earlier tap's push near them. The hold is five seconds so that the push
falls after the pauses within one adjustment, such as the two to three
seconds between that iPhone 17 Pro's recorded taps, and not only after one
draw. An agent's PUT that changes the content or carries an alert ends the
hold, because the phone lacks that content. An older phone is never held,
because it can drop or ignore the answer and the push is then its only
result. The cost is that an answer iOS drops is repaired four to five
seconds after the tap instead of one, and that a waiting PUT which changes
no content waits as long for Apple's outcome. None of 222 answers in those
measurements was dropped. A tap that comes just as the hold ends can still
meet the push; skipping the push once the phone reports showing the content
would close that, and is not built.

| Phone | Gateway | Behavior |
| --- | --- | --- |
| 0.21.x | 0.22.0 | The phone still checks `from`. Its fallback push can wait until the next second. |
| 0.22.0 | 0.21.x | Answers between two pushes share a timestamp. Reordered answers can briefly show an older value, and the first answer on a fresh activity can be dropped. |
| 0.22.0 | Rolled back to 0.21.x | An old-style answer can have a stamp below the one already shown. The next newer push restores delivery. |

**A press shows its result at the touch.** The path above takes 0.7 to 1.1 s:
iOS starts the app's intent 170 to 290 ms after the touch, the gateway answers
in about 160 ms, and iOS then draws the update for 340 ms on an iPhone 14 Plus
and 630 ms on an iPhone 17 Pro. The one thing iOS changes without running any
app code is a `Toggle` with an intent, which switches between two archived
pictures. So every delivery to a phone on Lykta 0.23.0 or later carries the
results of the presses it offers. `Presses` in Core applies each button's
effects to the data, fills the template and compares the two layouts. A result
goes into the node it replaces as `pressed`, keyed by button name, beside the
activity's `revision`, so patches are ordinary nodes, compress against the
content they repeat and cost 50 to 250 bytes. On the phone each button becomes
an inert drawing under a clear `Toggle`, whose on state draws the patches over
the values they replace.

The comparison admits only results that cannot look wrong. A patch covers the
smallest node whose size and place the press keeps; the visible controls never
change ahead of the update, and results that need the gateway's clock, move
something or draw outside their frame wait for it. The Lock Screen needs an
opaque `background` that the press keeps for a patch to cover the old value,
and a button another control can lie over waits, because its `Toggle` would
take that control's presses. The gateway admits each result as it would admit
the press, and an answer carries at most 16 buttons and what fits the drawing
budget and, beside the content, both 4 KB limits, cheapest first. Unmarked
content stays what `Store` keeps, fingerprints and measures, so
a marked and a plain delivery of one revision share a fingerprint, and the end
push is plain. `warnings` in the answers to renders and to PUTs with a layout
name what waits and the change that fixes it, because the agent is the only one
who can.

Memory sets the drawing budget. iOS kills a widget extension that passes 30 MB,
and the whole activity then never appears. It draws the Lock Screen and the
island one after another, and both together peak no higher than one alone, so
`Presses.maximumCost` holds for each: 560 units of about 0.03 MB for the
presentation's own drawing and its press results together. Weights come from
an iPhone 14 Plus: 7 units for a button's result, 4 for a line of text, 12 for
a gauge and 18 for a chart, times the layers a patch draws. Layouts at the
budget peaked at 18 to 24 MB there, of which a plain one takes 8 to 10. Before
this budget twelve small charts with a button each were killed. Measure a node
again when its view changes.

The mechanism fits five behaviors filmed on iOS 27.3.1:

- iOS starts what a touched control draws at 40 % and brings it to full over
  about 350 ms. A patch with changed text therefore lays two covers in the
  colors behind it and up to two copies of the new value, which hide 87 % of
  the old value at once.
- A second press before the update switches the toggle back off. The new value
  therefore exists in both states and leaves 1.8 s after the switch; iOS
  ignores that delay for a view that only one state contains, and the number
  then jumped back to its old value between quick presses.
- A press without an update, because the gateway refused it or could not be
  reached, would keep the new value forever. The old value therefore returns
  over it after 1.8 s, near the 2 s at which iOS cuts an activity's animations.
- iOS animates the replaced node from its old value when the update arrives,
  under the vanished patch. The node takes the revision as its identity with
  an identity transition, so the update is unseen and nothing rolls or slides.
  Its neighbors without a `transition` of their own get the identity one too,
  because a node that gains or loses a patch would otherwise fade in.
- The toggle's identity includes the revision, so every update returns it to off.

A patch shows one press from the revision on screen. Repeated presses all
count at the gateway, and the update shows their sum; presses of different
buttons within one update can briefly show the later one's result alone.
The app applies the newest answer at once and further ones at most every
400 ms, because iOS starts the draw over for each update and five presses
250 ms apart otherwise showed nothing for 1.7 s. An intent whose answer a newer
one overtook reports `superseded`.

Alternatives were a counting stepper as a layout node, which solves one
control; a second Lock Screen per button, which passed the widget extension's
30 MB limit at three copies; computing results on the phone, which would move
templates and effects into the app and give content a second authority; and
guidance alone, which leaves the 0.7 s floor. Expensive to change later are the
`pressed` and `revision` keys, which installed phones read, and the promise
that agents may rely on results at the touch.

Taps share a one-day action log (up to 1,000 per phone). Agents long-poll
`GET /v1/actions` from a cursor. The cursor on an activity or widget PUT
represents the latest press reflected in its data. In the same transaction
as the write, the gateway keeps the current values at paths changed by
later actions when the path exists on both sides. The response returns the
merged data. An agent that does not follow presses reads the activity or
widget and sends `ifRevision`, which the gateway refuses with 409 if a tap
landed in between. The gateway checks that revision before merging the
data. Older action rows have no stored paths and keep nothing. The schema is additive
and released device wire forms stay readable.

A partial activity or widget PUT supplies `set` instead of `data` and
replaces existing dot paths only. Null is a value. Omit a key from a full
replacement to delete it. Reject overlapping writes including `now`, check
the revision first, then merge later taps exactly as for full data. A partial
write removing a protected path fails with a conflict. The same transaction
checks and admits the result for PUT and preview. No separate patch route
or second revision counter is needed.

The goal is to show any agent-authored control result at ActivityKit speed,
with the gateway as the content authority. A counter above the last push
alone failed the fresh-activity floor. Stamping all pushes into the future
would change every delivery and was unmeasured. Keeping paths is safe when an
agent is behind because it preserves existing values. Replaying later taps
over the agent's data would require an exact cursor and could invent a
value. Partial PUTs and skill guidance alone would leave whole-data
writers to coordinate the race themselves. The meaning of the cursor
becomes a long-term API contract once callers rely on it.

`Store` commits and `RenderQueue` state changes signal `Delivery` and waiting
HTTP requests directly, keeping a 250 ms fallback wait for time-based
eligibility, tap push coalescing and shutdown, so pushes, action long-polls,
waiting PUTs and previews wake immediately instead of polling fixed intervals.
An action wait starts its budget before authentication. After its initial
read it only reenters the store for a committed press before the deadline.
An empty timeout returns its original cursor even if SQLite is stalled, so
the next poll still reads a press that commits late.
The gateway never calls out, because webhooks would need every
agent to expose an endpoint and would let a layout make the gateway request
arbitrary URLs. Links open through the app's URL handler, so a layout can
reach any https or app URL without a gateway round trip. A notification's
`link` travels in its push and opens the same way when the user taps the
notification. iOS always brings Lykta forward first, so `Model.handoff`
replaces HomeView with a screen that matches the launch screen until the link
opens. UIKit hands over a tap before the scene becomes active, and a cold
launch reads it from the scene's connection options, so Lykta's first frame is
already that screen; iOS still animates in the snapshot Lykta left, which shows
its home when the user last left Lykta there. After the link opens the screen
stays while Lykta is in the background, so the next snapshot shows no home, and
the next activation without a tap shows home.

**Widget taps share the action log.** From 0.14.0, widget buttons and toggles
run an AppIntent in the app and send the device action with a widget UUID.
`Action.Target` requires exactly one activity or widget. `Store` owns the
transaction that checks the current controls, applies effects, admits the
result through the same path as PUT, increments the widget revision when the
data changed, and writes the action and `widget.action` event. A tap raises no
push generation: WidgetKit reloads a widget once its tap's intent returns, and
the intent returns after the gateway committed, while a push would spend the
phone's 20-minute push interval and hold the agent's answer to the tap behind
it. The app, which iOS launches in the background for the tap, reloads every
Lykta widget only when another place shows the same widget, because that
reload counts against every placed widget's budget while the tapped widget's
own reload is free. Taps require an unlocked phone, as Live Activity taps do.
Hidden controls and invalid results change nothing. Agents read names under exactly one of
`activity` or `widget` in the existing log and cursor. A separate widget log
would make agents coordinate two cursors for the same kind of interaction.

`Schema.migrate` rebuilds `actions` to make `activity_id` nullable and add
`widget_id REFERENCES widgets(id) ON DELETE CASCADE`, with a CHECK requiring
exactly one target. It copies every row with its `seq` and preserves the
AUTOINCREMENT high-water mark even when the highest rows were pruned. Schema
version stays 1: the old gateway's explicit activity insert, activity join,
retention and cursor statements still work; its activity join omits widget
taps. No other table references actions. Tests execute those old statements
against the rebuilt table, including migration after pruning every action.
This keeps rollback readable without a separate shadow log or compatibility
writer. A rolled-back gateway refuses a widget tap with 400, because its
decoder knows only `activity`, and the reload after the tap reverts the
control. Changing those old statements or adding a foreign key to actions
requires revisiting the rebuild and rollback contract.

**Notifications arrive as messages from their sender.** The gateway sends an
alert push at priority 10 with the sender's name as the title, the body,
`sound: "default"` when the agent asked for a sound, `mutable-content`,
`thread-id` from `sender.id`, and a `lykta` object with the notification's
UUID, the sender ID, a fetch token and the IDs of its avatar, sound and
image. The `LyktaNotifications` extension uses the sender's avatar or draws
the sender's initials on a circle colored by `sender.id`, because iOS shows
the app icon rather than initials for a sender without an image. It
builds an `INPerson` with an app-specific handle and no contact suggestion
and an incoming `INSendMessageIntent` whose conversation is the sender ID,
donates it, waits for the donation to succeed as Apple's guide does, and
passes the result of `updating(from:)` on unchanged, so iOS shows the avatar
and name with the app icon as a badge. The Communication
Notifications capability on the app is all this needs, with no extension
entitlement and no SiriKit. Whether Siri announces these notifications on
AirPods by default is unmeasured. If the donation or the intent fails, the
extension delivers the plain alert with its sound and image; if the extension runs out of time, iOS
delivers the original with the default sound. The push reads
correctly without the extension. The app asks for permission when the user
continues past the introduction's notifications page or taps Copy Agent Setup,
or taps Allow on the home screen for installs set up earlier, registers for remote notifications, and reports the authorization,
the banner style and the token in its device report, or the reason iOS gave
for refusing one, which the gateway passes on in its `notifications_not_set_up`
answer and the app shows on its home screen. A phone whose report
lacks them runs an app without notifications, also after going back from a
newer one, so the gateway forgets its settings and token and answers
`app_update_required`.

**A notification is one event for a day.** Its name follows the activity
name rules and stays reserved until `expires`, a day after it was accepted;
the push's `apns-expiration` and the fetch token end then too. Within that
day the same request returns the notification before any readiness or
quota check, so an agent retries a lost response by repeating it, and a
different request under the name is a conflict. Phones take 60 an hour, and
the refusal carries `Retry-After`. States are `queued`, `sent`, `received`,
`failed` and `unknown`. A send whose APNs outcome is uncertain, or that was in
flight when the gateway stopped, becomes `unknown` and is never sent again;
429 and 5xx answers guarantee no delivery and are retried with backoff until
expiry, and `Unregistered`, or `BadDeviceToken` in both environments, clears
the phone's notification token and fails what waited for it. The extension's report sets `received`
and wins over an APNs outcome that completes after it; the first report wins.
Notifications never coalesce, unlike activity updates.

**A fetch token per send.** Claiming a notification for a send creates a
random fetch token, stores its hash and hands the plaintext only to that push.
It authorizes only `POST /v1/device/notifications/{uuid}/report` for that
notification until it expires, so the extension never needs the device
secret, which would mean sharing the Keychain item with it. The extension
reports to its own gateway, follows no redirect, and waits at most three
seconds for the answer before handing the notification to iOS, since iOS may
stop the extension once it has. A retried send gets a new token.

**Media is a resource of its phone.** `POST /v1/media` takes a raw WAV, PNG
or JPEG of at most 4 MiB, the listener's limit on that route alone, and
returns an opaque ID scoped to the uploading phone; a repeated file returns
its existing ID. The gateway reads the bytes, not the `Content-Type`: WAV
must hold linear PCM shorter than 30 seconds, the longest sound iOS plays, and
images at most 4096 pixels on a side. One format per kind keeps the validator
small and Linux-portable; agents convert with a single command. `Store` keeps
media as SQLite blobs, so backups, restores and rollbacks stay as they were,
and removes a file a day after its last upload or reference, which outlasts
any notification that names it, within 32 MiB per phone. A notification's
media references are checked, kind included, before it is queued. The fetch
token also authorizes `GET /v1/device/notifications/{uuid}/media/{id}` for
the media its notification names. Base64 or multipart notification bodies
were rejected because they put binary data in every request and lose reuse.

**The extension owns the phone's media cache.** It downloads what it lacks
within 20 seconds, all at once, and moves each file into place: sounds into
`Library/Sounds` in the app group's container, the only place outside the
bundle where `UNNotificationSound` finds a downloaded sound, avatars decoded
by ImageIO to 256 pixels into the group's caches, and the image into a
temporary file that becomes the notification's attachment. An extension
signed without the app group stops at its first notification rather than
dropping sounds and avatars unseen. One cache owner
in the extension process places every file and leases the ones each
notification needs until it is handed to iOS, so overlapping notifications
never evict each other's, and keeps sounds and avatars within 64 files and
64 MiB by removing the least recently used first. A download that finishes
after the deadline places nothing and removes what it staged. A file it cannot fetch leaves the default sound or the initials, and
the report says which. While the phone is unlocked, a Temporary banner stops a
sound when it slides away after about nine seconds; only the user can choose
Persistent banners, so the skill keeps sounds under eight seconds unless the
phone reports them. Live Activity pushes run no extension, so their alerts
keep the default sound.

**The extension prepares synchronously.** iOS calls the extension with a
content handler that is not `Sendable`, so Swift 6 cannot move it into a task
without silencing isolation, which Lykta does not do. The extension waits for
its downloads, its donation and its report with semaphores on the thread
iOS called it on; every wait is bounded, 20 seconds for media and 3 each for
the donation and the report, within the 30 iOS allows.

**A widget is a place, not an episode.** `/v1/widgets/{name}` sits beside
activities and notifications because its lifecycle differs: no alert, no end
and no 4 KB limit, and it stays until an agent deletes it. A layout names
widget families, such as `systemSmall`, instead of Live Activity
presentations; everything below the root is the same grammar, and one
`Presentation` table in `Core` decides where links and controls work. Each
widget has a UUID beside its name; a PUT after a DELETE creates a new id, so
a place that showed the old widget shows it as removed instead of silently
following a different widget. One widget kind, `Lykta`, is compiled into the
app, and the user picks an agent's widget for each place through its
`WidgetSelection` configuration intent, whose entity id is the widget's UUID.
A kind per agent widget would need an app update; placements that follow the
newest widget would let one new widget replace several places. The entity
query offers no default for the same reason: a new place asks the user to
choose, so creating a widget never changes what an existing place shows.

**A widget push only invalidates.** WidgetKit gives an install one widget push
token, and a push carries no content and reloads every Lykta widget. The
gateway therefore keeps a generation per phone: a change raises it only when a
place shows the changed widget or the phone has not yet reported its places,
and the delivery loop sends one push per phone when the generation is ahead of
the pushed one, at most once per `Store.widgetPushInterval`, 20 minutes. That
interval is Lykta's own throttle: WidgetKit's reload budget is dynamic and
Apple's to apply. A push with an unknown outcome counts against the interval
like an accepted one, because Apple may have taken it, and is retried once the
interval passes; it carries no content, so retrying it is safe. So does a push
a restart interrupted, and one whose token a report replaced while it was in
flight, because either may have reached Apple. Placing a
widget pushes nothing, because WidgetKit loads a new place itself, and a widget
changed while no place showed it has no generation, so its status stays
`pending` without `nextPush` until that load. Status derives `delivery` from
these rows instead of storing it.

**The widget extension fetches with a widget credential.** On a reload the
timeline provider asks `GET /v1/device/widgets/{id}` with the family, the
revision it holds and its layout version; the answer is the whole filled
widget, 204 when the revision is current, 410 `widget_deleted`, or the title
with the version it `requires`. The widget credential, created by the app with
the device secret and kept in the keychain under the app group, can only read
this phone's widgets and send their report, so the extension never holds the
device secret. Every fetch records its place, and its revision when the
answer is content the phone can draw in that size, which is the receipt agents
see as `fetched`. A phone's layout version is the one its latest report or fetch
states, so admission and status follow a downgrade: an agent's next change is
refused with `app_update_required`, and status shows `failed` while the phone
cannot draw the current revision. Only the provider, the entity query and the
push handler call the gateway, each within a 10-second deadline; views never
fetch. The client races each request against its deadline, because a URL
request's timeout restarts whenever data arrives.

**One owner caches widget answers.** `WidgetCache` keeps the last answer per
widget in the app group, under a file lock, so concurrent reloads cannot
overwrite a newer revision with an older one. A 410 leaves a fence no later
answer can lift, and a 401 empties the cache; a transient failure or a gateway older than widgets draws the cached content as
stale and retries in 15 minutes, then hourly. A timeline asks for its reload
at the stale time or after three hours, whichever comes first, and iOS decides
when it happens. The app reloads every timeline whenever it becomes active,
which WidgetKit leaves out of the budget. A fetch names the cached revision only when that content
decodes, so an updated app replaces a cached `requires` answer. The cache
belongs to one widget credential, kept as its hash: an answer is recorded only
while the credential that fetched it is still the keychain's, and a cache
written for another credential counts as empty. A 401 does not fence the
credential, because a proxy in front of a self-hosted gateway can answer one
too; the next reload asks again. Reset deletes the credential and then the
cache, so nothing from before a Reset shows after it. A cache file that no
longer decodes, such as after a downgrade, counts as empty, and a failed write
loses only what the next fetch restores, because the gateway can rebuild the
cache. When the cache cannot be
locked or read, the provider still draws the gateway's answer, uncached, if
the credential that fetched it is still current. Gallery previews
draw cached content and never fetch, because a preview is not a place. The
cache keeps the 64 widgets used most recently.

**Places are reported, then proved by fetches.** The extension's push handler
sends the push token and the places WidgetKit reports; the app sends the same
report from `WidgetCenter.currentPushInfo` and `currentConfigurations()` each
time it becomes active, one at a time, which recovers a report the extension
could not send. Each report carries a `sequence` that the app and the
extension take from one counter in the app group, under the cache's file lock:
the larger of the last one plus one and the time in milliseconds. Each takes
its sequence before it reads the token and places it reports, so sequences
follow the order of what was observed, and a counter that cannot be read fails
the report instead of starting again below the gateway's fence. The gateway
ignores a report no newer than the last it applied, so a delayed one cannot
restore an old token or old places. The fence never expires, because only the
phone orders its reports. A reinstall erases the counter, so a phone whose
clock once ran ahead has its reports ignored until real time passes the last
one the gateway applied; resetting the fence on a new install instead would let
a delayed report from before an update restore stale places.

**Agents send with a script the gateway serves.** The skill's `scripts`
folder holds `lykta`, for POSIX sh with curl, and `lykta.ps1`, its twin for
PowerShell 5.1 and later, with the same commands, output and exit codes. Each
command is one request, or one per file, so an agent writes a path and its JSON
instead of HTTP code, and the token once at setup instead of in every request.
A compiled binary would need one build per platform in every release and in
every self-hosted image, or a download from GitHub, for no gain an agent
notices: sh and curl start in about 8 ms, against hundreds of milliseconds of
network and APNs and seconds of model time per call. The scripts stay readable
before they run and come from the same commit as the gateway that serves them.
The sh client takes curl's status from `-w` and keeps each body in a file in
its private temporary directory. Splitting the status off a response-sized
shell variable took quadratic time in bash 3.2 and dash, over a minute of CPU
for a 1 MB answer. The file also keeps the body's trailing newlines and lets a
PUT body be sent again after a refused connection. PowerShell streams media
and downloads rather than copying them into arrays.
Setup saves the URL and token in `~/.config/lykta` (`XDG_CONFIG_HOME` when
set), the token readable only by the user through mode 600, or on Windows an
access list for the user alone, and `LYKTA_URL` and `LYKTA_TOKEN`
take precedence. Setup then starts `scripts/hello.json`, a Live Activity
named `hello` that ends after five minutes, which proves the token, the
gateway, APNs and the phone together, and which the app's introduction waits
for. Setup prints the gateway's answer to the hello, or why it could not be
sent, and a hello that fails never fails setup, because Live Activities may be off on a phone that still takes notifications
and widgets. The references and examples are not cached: an agent reads
them once per task with `lykta docs`, and a cache would only save input. curl takes the token as an argument, so other
users of the same computer could see it while a request runs, as with the
curl commands the skill showed before; PowerShell keeps it in the process.
Only a refused connection is retried, for up to eight seconds while a gateway
restarts, because only it proves the request was never sent; after any other
failure of a PUT, `lykta` tells the agent to read the result before sending
again. On Windows, setup installs `lykta.cmd` in `~\.local\bin`, which runs the
script with the execution policy bypassed, because Windows blocks scripts by
default. cmd parses its arguments again, so in PowerShell an argument holding
`&` needs double quotes inside single quotes, as tested on Windows PowerShell
5.1; calling `powershell -File` directly would avoid cmd but cost some twenty
output tokens on every call.

**Agents install the skill, and `lykta` keeps it current.** Setup installs
`lykta` at `~/.local/bin/lykta`, or `~/.local/share/lykta/lykta.ps1` with
`lykta.cmd` on Windows, and asks the agent to run `lykta install DIR` with the
folder its harness reads personal skills from, such as `~/.claude/skills` or
`~/.agents/skills`. The agent knows its harness, so `lykta` has no per-client
code; `npx skills` and `gh skill` would need Node or gh, which no system ships.
An installed copy is SKILL.md alone, because agents read the references and
examples live, so every write is one file and one rename. Each file `lykta`
writes ends with a `lykta-skill` line naming the digest it came from. The line
marks the file as `lykta`'s, so `install` refuses a symlink or a folder
something else made, and it changes in the same rename as the content, so
concurrent `lykta` processes need no lock and a copy from an older gateway is
replaced on a later call. Every gateway answer carries `lykta-skill`, a SHA-256
over the skill's files. After a successful command has printed its result,
`lykta` compares the header with its own file and the copies recorded in
`~/.config/lykta/skills` and downloads those that differ, ten seconds at most
per file, without changing the command's exit status. Only answers from the
gateway setup saved count, so `LYKTA_URL` pointing at a test gateway writes
nothing. A gateway rollback rolls the copies back too; a gateway older than
0.15.0 sends no digest and leaves them as they are, and setup with a newer
`lykta` fails there with a pointer to the app's setup, which downloads that
gateway's own `lykta`. The registry is only appended to, so two installs at
once may record a folder twice, which only repeats a check, and a recorded
folder that is gone or no longer `lykta`'s is skipped. Each write stages in
the folder above its target, so an install interrupted before its SKILL.md
arrived leaves an empty folder, which the next `install` reuses, and `lykta`
deletes no file it did not just create.

**A PUT can wait for Apple.** `wait` on `PUT /v1/activities/{name}` and
`PUT /v1/notifications/{name}`, 0 to 25 seconds like `GET /v1/actions`, holds
the answer until the delivery loop has pushed that revision, the activity has
ended or a retry is scheduled, and `lykta put` sends 10. The answer then says
what Apple did, so agents no longer read the status after a PUT. `delivery`
describes the current revision: an update that has not been pushed reads
`pending`, not the previous revision's `accepted`. `now` sets data paths to the
gateway's clock plus an offset, as a button's `now` does but creating missing
paths, so agents need no clock or script to time an activity.

**One actor owns durable state.** `Store` owns the SQLite database; every
mutation is one transaction. Delivery claims jobs from rows, so a restart
resumes pending work. A start whose outcome is unknown becomes a live activity
with delivery `unknown` rather than being sent twice. An in-memory queue would
lose work on restart; an external queue would add infrastructure.

**Apple networking.** SwiftNIO serves HTTP/1.1 behind the operator's TLS proxy
on macOS and Linux. APNs requests use `URLSession`. On Linux it runs on
libcurl through FoundationNetworking, which negotiates the HTTP/2 that APNs
requires; the container image ships that libcurl.

**Two packages and a plain Xcode project.** `Core` has no dependencies and is
the only package the app links; `Gateway` adds SwiftNIO, swift-certificates
for App Attest and, on Linux, swift-crypto. The app's project in `iOS` uses Xcode's JSON project format directly
instead of a generator.

### Release

**Release admission owns credential access.** The public tag workflow rejects
invalid, lightweight, empty-note, older and off-main tags before a credentialed
job starts, then reuses CI on that exact commit. Building inside the same job
before its admission check would expose the later credentials to the earlier
code. CI and releases use one `.xcode-version` pin and locked package inputs.

**CI runs each check once per set of files.** A job that passes publishes a
record named by the hash of every file it reads. A later run skips the job
only when a run of this repository, never of a fork, holds that record and its
job succeeded. In the week of 2026-12-20, 24 of 34 successful app builds
repeated one that had passed, mostly the merge of a checked pull request, and
each waited for one of the account's five Macs. The files include `ci.yml`,
which pins the container, and `.xcode-version`. A newer push to a pull request
cancels its older run; pushes to `main` always finish.

**One exact upload per release job.** The `numbers` job reserves max+1 across
processed builds and pending uploads once per run. The serialized TestFlight
job injects a number at or above it into every bundle and disables export
renumbering. Later jobs select that exact number. A first attempt always
uploads, because App Store Connect can hold older builds of the same version
(it treats 1.0 and 1.0.0 as one version). GitHub's attempt history fences any
earlier attempt that started the separate upload step: reuse its build at or
above the reservation and skip archiving, signing and uploading, or wait up to
15 minutes for Apple's list to show it, then fail rather than upload again. A lost upload acknowledgement must not create a duplicate;
a failed entitlement check has not started the upload. The export before it
runs once more only when Apple's signing service drops the connection. The selector's command
substitution propagates a failure before any build-number output is written.
The exported app and extensions must all carry the tag and build number and
retain the claims in `iOS/Config/entitlements.json`, including production push
where applicable.

**The public gateway must be ready before upload.** The gateway job posts
`lykta-gateway/<version>` as pending on the admitted commit, publishes the
binary and attestation, waits for public health and records its result.
The VPS verifies the tagged workflow identity and digest before installing.
Its updater looks at the public tags every three minutes. A release tag appears
minutes before its binary, so the updater then checks for that binary every ten
seconds, with `update.lock` free, and installs it once it is published.
GitHub's anonymous release list showed new releases minutes late.
TestFlight waits for the gateway job to succeed, then checks the public
version again. While the public version is missing or too old,
`scripts/wait-for-gateway` fails immediately on a failed deploy, allows a
minute for a missing or completed result and up to 30 minutes for a pending
deploy.
The VPS retains the previous binary and backs up SQLite before a deploy; it
never restores old state over writes the new gateway accepted.

**Nested frameworks are signed before app bundles.** Sign embedded frameworks
deepest first before sealing app bundles, including code inside extensions.
Xcode's cloud export replaces those ad-hoc signatures; the export check requires
an Apple Distribution authority on each framework as well as the bundles'
entitlements. Checking only entitlements can miss an invalid framework signature.

**App Store preparation owns only its screenshots.** Upload reservations are
recorded before transfer, workers finish before cleanup, and cleanup touches
only the release's unplaced reservations and displaced images. A whole-library
sweep could delete another release's work.

**The App Store slides are drawn, not photographed.** `just screenshots`
composes five opaque 1206 × 2622 slides, the size App Store Connect requires
for the 6.3-inch iPhone. The script copies `iOS/AppStore/cards` into the
capture. In capture mode, which `LYKTA_CAPTURE` turns on in Debug builds, the
app renders each card's Lock Screen view, each widget family and each
notification avatar as PNGs, in US English with the clock at 9:41, and exits.
`iOS/AppStore/compose.swift` holds each slide's request and reply and draws its
own wallpaper, because the release's fresh simulator never draws one and
Apple's must not be committed to this public repository. Its rings are
measured on these captures, so measure them again when a ringed card or
`Rendering` moves what they frame. An empty `ImageRenderer` result comes out
transparent or as the previous slide's pixels, so the composer stops on a
slide with either instead of writing it. Look at the slides after a change to
`Rendering`, the cards or the composer, because the release uploads them.

**A version in App Review keeps its place.** Each release submits its App
Store version for review with manual release after approval. While an older
version waits for or is in App Review, or waits for release, the newer tag
still ships its gateway, TestFlight build and GitHub release, and its
`app-store` job succeeds with a notice; the maintainer's
`app-store-release` automation reruns that job once the older version is
released. Withdrawing the older version instead would restart Apple's review,
which a burst of releases repeated until the last one was reviewed, and App
Store Connect creates no new version until the current one is ready for
distribution, so the newer version cannot wait as a draft. An unsent review
submission still gives way to the newer tag, and only that version's own item
is removed from it. App Review locks screenshots once a version is ready for
review, so a rerun resumes a draft that already carries its tag and build
instead of preparing it again.

### Gateway operations

**The gateway admits work under shared leases.** The VPS updater and host
maintenance serialize on `update.lock`. A separate waiting lock lets empty
action and renderer polls finish while requests are still welcome. The
exclusive admission lock is the idle check and the fence in one operation.
A timeout leaves admission open. A crashed owner drops its locks, and
journal recovery fences again before switching. Health runs with admission
open, so a failed candidate must be fenced again before rollback.

With `LYKTA_ADMISSION_FILE` configured, the listener takes a shared lease
on the first bytes. It feeds the last byte of each read separately to the
HTTP decoder so a pipelined header fragment following a complete request
keeps the lease. Count message ends before pipelining can buffer them.
Release after the last ordered response write completes, or after the
disconnected request handler exits. Idle keep-alive connections hold
nothing. Delivery shares a lease with every job claimed in the batch
through the store's finish transaction, including during shutdown. This
requires a local filesystem with cooperating locks. Counting only complete
bodies or waiting longer after a stop would still race new arrivals.

On SIGTERM the gateway stops claiming pushes and starts no further request for
a claimed one. It finishes the requests in flight within APNs' 15-second
timeout while still accepting API requests, then closes its listener after at
most five more seconds, so a supervisor must allow 30 seconds.

**Credentials.** Each phone gets a device secret and an agent token, both 256
random bits stored as SHA-256 hashes. Registration needs proof, so a script
cannot use up the device limit. The app attests a new App Attest key over a
challenge the gateway signed less than five minutes earlier, and the gateway
checks the certificate chain against Apple's App Attest root, the challenge,
the key and the App ID built from its Team ID and bundle ID; each key registers
once. Simulators cannot attest, so an operator can instead create a one-time
invite valid for an hour with `lykta-gateway invite`. Someone with a real phone
and the genuine app can still register again by reinstalling, which the device
limit bounds.

**Observability.** Every fact needed to debug a phone lands in the gateway's
`events` table, so nobody needs the phone or its logs.

- `Store` writes the gateway's events in the same transaction as the change
  they describe: puts, ends, syncs, failed requests, and each APNs attempt with
  the gateway's request ID, Apple's `apns-unique-id` for the Push Notifications
  Console delivery log, the outcome and the latency.
- The app records launches, scene phases, push-to-start and notification
  tokens, Live Activity and notification authorization, the banner style,
  each activity it observes with the content fingerprint it received, and
  MetricKit's crash, hang and daily metric reports. A bounded file queue holds
  them until a batch upload, so events from background wakes and offline
  periods arrive later. The Live Activity makes no network requests, so the
  app observes rendered content through ActivityKit instead.
- Widgets add `widget.put`, `widget.delete`, `widget.credential`,
  `widget.placed`, `widget.action`, `push.widgets` and `widget.fetch`, the receipt of each
  place's load, with ids, revisions, generations and families.
- Agents read their phone's events through `GET /v1/events`; operators read
  every phone with `lykta-gateway events`.
- Notifications add `media.put`, `notification.put`, `push.notification`,
  `notification.media` for each file the extension fetched,
  `notification.received` from the extension's report, and
  `notification.unknown` and `notification.expired`; `device.sync` records the
  phone's notification authorization, banner style and token fingerprint.
- Events hold IDs, states, fingerprints and errors, never tokens, activity
  or notification content, or media. They are kept at most 14 days, with an
  8 MiB JSON-detail budget per phone; row metadata and indexes take additional space.

## Expensive to change

- Notification `drawing` payload key, its `PackedNode` frame, and the stored
  `sender.drawing` and media-only `sender.avatar` keys. The old report shape
  and the diagnostic `avatarFailure` query must remain rollback-readable. A
  stored request never holds both `sender.avatar` and `sender.drawing`: older
  gateways refuse a row with both keys.

- The `ContentState` encoding and the `LyktaActivity` type name, which
  installed apps and pushes depend on.
- The delivered `pressed` and `revision` keys, which installed apps read and
  agents cannot write.
- The meaning of existing layout keys, which agents' saved layouts rely on.
  Adding keys is cheap.
- Released rows of `Layout.introduced`, which gate every phone that reported
  them, and the `layoutVersion` field and activity observations (with
  `layoutReadable` and the content fingerprint) that phones send.
- `GET /v1/version`, which the release workflow waits on before uploading an
  app build.
- The device API in `DeviceAPI.swift`, shared by installed apps and gateways,
  including the action report and the `ActionUpdate` answer.
- The `GET /v1/actions` cursor and record format, which agents poll.
- The `lykta` commands, their output and exit codes and the setup in
  `~/.config/lykta`, which installed copies, agents' instructions and their
  saved scripts use, and the `wait` and `now` request fields. The installed
  `lykta` paths, the `lykta-skill` header and the line that ends each file
  `lykta` installs, which installed copies of `lykta` compare.
- The `/v1/parts` routes, the `{"parts":{…}}` listing, the 64-part limit
  with `too_many_parts`, and the snapshot rule, which agents' saved scripts
  and layouts rely on.
- The `/v1/notifications` and `/v1/media` contracts, their states, lifetimes,
  limits and error codes, the `lykta` payload object with its media IDs, and
  the report and media routes, which installed extensions use, and the
  notification fields of the device report.
- The app group `group.<bundle ID>` and its `Library/Sounds`, which installed
  extensions write and self-hosters configure.
- The widget kind `Lykta` and the `WidgetSelection` entity id, the widget's
  UUID, which placed widgets store; the `/v1/widgets` fields and delivery
  states, the widget presentation keys, and the device widget routes with
  their answers and codes, which installed extensions call.
- `sender.id` and what derives from it: Notification Center threads, Focus's
  allowed people and Siri's suggestions key on the handle and conversation.
