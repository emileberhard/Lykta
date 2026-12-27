---
name: lykta
description: Reach the user's iPhone through their Lykta gateway, with Live Activities on the Lock Screen and Dynamic Island, widgets on the Home Screen and notifications. Use for countdowns, progress, builds, deliveries, checklists and questions answered with a tap, for status that should always be on the Home Screen, and to tell the user the moment something happens, such as a finished job or a failure.
---

# Lykta

Lykta reaches the user's iPhone in three forms: a Live Activity, which stays on
the Lock Screen and in the Dynamic Island and changes while something goes on,
a widget, which is always on the Home Screen, and a notification, which tells
the user about one moment. You send JSON to
the user's gateway; the gateway validates it and pushes it to the phone. The
Lykta app does not need to be open.

## The lykta command

Send everything with `lykta`, a small command the gateway serves with this
skill: `lykta` for sh with curl, `lykta.ps1` for PowerShell. The setup the
user copied from the Lykta app installs it as `~/.local/bin/lykta`, or
`~\.local\bin\lykta.cmd` on Windows, saves the gateway and token, starts a
Live Activity named `hello` that ends after five minutes, so the user sees the
phone answer, and says how to run it; when `lykta` is not on the PATH, run it
by that path. `lykta` keeps
itself and each copy of this skill that `lykta install` made in step with the
gateway. Such a copy is this file alone, and `lykta docs` prints the rest.
Without that setup, a copy of this skill with its `scripts` folder runs
`scripts/lykta`, which uses `LYKTA_URL` and `LYKTA_TOKEN` when they are set, or
first `scripts/lykta setup URL TOKEN` with the user's gateway and token.

| Command | Does |
| --- | --- |
| `lykta put PATH [FILE]` | Sends the JSON in FILE, or on stdin, to `PUT /v1/PATH` and prints the result, once Apple has answered when it sends a push |
| `lykta render PATH [FILE]` | Draws what `lykta put PATH` would show, without sending it, into `NAME.render.png` beside FILE, or `lykta.render.png`, and prints its path |
| `lykta get PATH` | `GET /v1/PATH` |
| `lykta delete PATH` | `DELETE /v1/PATH` |
| `lykta media FILE` | Uploads an image or sound and prints its id |
| `lykta docs FILE...` | Prints files of this skill |
| `lykta install DIR` | Installs this skill as `DIR/lykta`, for the folder an agent reads personal skills from |

It prints the gateway's JSON. When the gateway refuses a request, `lykta`
exits with 1 and prints the error, whose message names what to fix; 2 means a
usage or setup mistake, and 3 that the gateway was unreachable or failed, with
a message that says whether to retry or, because a PUT may have been applied,
to read the result first. Write a body with a layout to a file, in the same
command as the `lykta put` that sends it, so a refused body takes a small edit
instead of a rewrite; a quoted heredoc keeps the JSON free of escaping, and
short updates can go to `lykta put` in one directly. Quote paths that hold `?`
or `&`. In PowerShell, pass the body as
a UTF-8 file, because Windows PowerShell pipes only ASCII to other programs,
and quote an argument that holds `&` twice, as `'"actions?after=40&wait=25"'`,
because `lykta` passes it on through cmd. Without a shell, send the same
requests over HTTP with the token as `Authorization: Bearer <token>`, `wait=10`
in each PUT's query, and media as the body of `POST /v1/media`.

## Preview

`lykta render` shows you a design before the user sees it. Give it the PATH
and body of the `lykta put` you are about to send. The gateway checks the body
exactly as the PUT would, sends nothing, and draws every presentation the body
has into one image, a light row above a dark one: the Lock Screen, expanded,
compact and minimal for an activity, every family for a widget, the banner and
the avatar for a notification, and the Lock Screen for `parts/NAME`. A body
with only `data` draws the current layout with that data.

```sh
lykta render activities/deploy deploy.json
```

```json
{"image": "deploy.render.png", "warnings": []}
```

Look at the image, fix what you see and render again, then send the PUT. A
warning names a presentation too tall for the phone, such as a Lock Screen
taller than 160 points, which the phone shrinks or cuts off as the image
shows, or one that draws nothing, or buttons whose
[results wait](#buttons-and-toggles) and how to show them at the touch.
Lock Screen widget previews use small iPhone slots and warn about overflow.
Check the edges of circles and the lower corners of the expanded island.
The Mac uses its own locale and draws exact background tints. The phone can
lighten them. Text can run up to 4 % wider on the Mac and its lines differ
in height by up to a point.
Renders never reach the phone or spend its start budget. They are drawn on a
Mac the gateway's operator runs, so a render takes a few seconds.
`render_unavailable` means that renderer is missing or busy, and its message
says whether to render again or to send the PUT and look at the phone, or ask
the user to. `render_failed` says what the renderer could not draw.

## Saved parts

Save a reusable node or template with `lykta put parts/NAME FILE`, list this
phone's library with `lykta get parts`, and remove one with
`lykta delete parts/NAME`. Use `{"use":"NAME"}` in any activity, widget or
notification-avatar node position, even without root `parts`. Saving copies the parts it uses, and so
does sending a layout: replacing or deleting a saved part changes neither copy
until you send it again. The
[layout reference](references/layout.md#parts) has the details.

## Choose the form

Pick the form from what the user asked for:

- **Notification** for "tell me when": one moment, such as a finished job, a
  failure or an answer that arrived. Read the
  [notifications reference](references/notifications.md) with
  `lykta docs references/notifications.md`; a notification needs nothing else
  from this file.
- **Live Activity** for "keep me posted": something ongoing worth a glance,
  such as a countdown, progress, a delivery or a checklist. The rest of this
  file covers activities.
- **Widget** for "always show me": a value with no end that changes over
  hours, such as today's steps, a balance or a server's health, on the Home
  Screen or the Lock Screen. Read the
  [widgets reference](references/widgets.md) with
  `lykta docs references/widgets.md`; it builds on the layout reference.
- **An activity's `alert`** when an activity about the subject is already
  showing and a moment in it needs attention, such as a failed step of a
  deploy it tracks. Update the activity rather than sending a notification
  beside it.

## Live Activities

A layout nests native views, such as text, SF Symbols, live timers, progress,
charts, buttons and toggles, the way SwiftUI code would. For icons, diagrams
and artwork, embed ordinary SVG markup in an `svg` node; the phone draws it as
sharp vector graphics, and `{{placeholders}}` inside it update with the data.

## Design

People read a Live Activity in a glance, on a phone others may see. Show the
one value they are waiting for, large and live, and leave detail and private
content to a tap.

Take the look from the subject, as its own app would: its colors (a transit
line's color, a brand's hex), its objects as SF Symbols or SVG drawings, and
its tone in `fontDesign`, such as `rounded` for a pet or `monospaced` for a
server. The Dynamic Island is always black, so a bold color carried through
its symbols, values and `keyline` is what makes the activity recognizable
there. On the Lock Screen, a `background` in the subject's colors carries the
same identity; without one the card is light or dark with the system
appearance, so use `primary` and `secondary` text and colors that read on
both. Spend boldness in one place, such as one drawing or one large number,
and keep the rest quiet. Let color follow the state, such as green once a
build passes, and let changing numbers count with `contentTransition`.

Each presentation has a job:

- **Lock Screen**: the live value first, then its context, in a layout made
  for this subject rather than a notification's icon, title and body. Add
  controls only for what people do to the activity itself, and keep them few.
  Let the height follow what there is to show, such as one line while a
  driver is found and more once one is on the way.
- **Compact**: one piece of information split around the camera, such as what
  it is leading and the live value trailing, in consistent color and type,
  both sides about as wide and snug against the camera. Round the value or
  shorten its unit before letting one side grow.
- **Minimal**: the live value or progress, such as a ring, a number or a tiny
  chart. It is often the only sign of the activity, so a logo alone says
  nothing. It is about 36 points wide, so a full timer such as `25:00`
  shrinks past reading; keep text to about three characters.
- **Expanded**: the compact view grown, keeping its placement: content hugs
  the camera from leading and trailing and wraps below it, with no empty band
  at the top. Make it clearly short or clearly tall, not in between.

Unless the request asks for them, avoid these defaults, which make an
activity look generated:

- emoji as icons; they ignore the layout's colors and read as stickers
- centered text above left-aligned rows, or a large centered number beside a
  left-aligned header
- an expanded view that copies the Lock Screen or leaves leading and trailing
  empty
- a minimal that repeats the compact icon
- a progress track too dark to see on black
- supporting text as heavy and bright as the main value instead of `secondary`
- one example's structure with the new content swapped in

Before designing your first layout, read the
[layout](references/layout.md) and [controls](references/controls.md)
references and every [example](#examples) at
once, with these commands. Each prints about as much as one tool result
shows, so run them as separate calls, in parallel where your harness allows; a
script that runs several in one call gets cut off.

```sh
lykta docs references/layout.md
lykta docs references/controls.md examples/living-room.json examples/shopping-list.json examples/agent-question.json
lykta docs examples/recipe-steps.json examples/puppy-potty.json examples/pr-inbox.json
lykta docs examples/jira-release.json examples/ai-usage.json examples/orion-return.json
lykta docs examples/homelab.json examples/movie-night.json examples/printer.json
lykta docs examples/solar-eclipse.json examples/app-review.json
```

Together they show the range: drawn scenery, charts,
gauges, rows, chat bubbles and controls, each in its own palette. They are
still a small slice of what the nodes and SVG can do, one answer each to one
subject, so treat them as a vocabulary of techniques rather than templates:
combine them, go beyond them, and let your own subject decide the design.
[Fitting](references/layout.md#fitting) gives margins and sizes. Before
sending, [render](#preview) it and look at the image as a strong designer
would: does it look good, and what would you change to make it better? Make
that change and render again for as long as each round still improves the
design. Then check every presentation: does each show something live, do
related elements share a leading edge, does text clear every drawing, is the
render free of warnings, and would it be recognizable without its title?

## Start or update

`lykta put activities/{name}` with a JSON body starts the activity when no
live activity has that name, and updates it otherwise. A name is 1 to 64 characters
from `a-z`, `0-9`, `-`, `_` and `.`.

| Field | Meaning |
| --- | --- |
| `title` | Required to start; up to 120 characters. Used for alerts and when the phone cannot render the layout. |
| `layout` | Required to start. See [the layout reference](references/layout.md). |
| `data` | Values for `{{path}}` placeholders in the layout. Replaces the previous data. |
| `set` | Replace existing data paths, e.g. `{"stats.total": 4}`. Omit `data`. Paths cannot overlap each other or `now`. Null sets a value. To remove keys send the whole `data` object. |
| `now` | `{"path": seconds}` sets each data path to the time the gateway receives the PUT, in Unix seconds, plus the seconds, such as `{"started": 0, "ends": 1500}` for a timer that ends in 25 minutes. Missing paths are created. |
| `alert` | `{"title", "body", "sound": true}` lights up the screen and expands the Dynamic Island. Only `body` is required; up to 200 characters. Use it for moments that need attention. |
| `staleAfter` | Seconds until the phone marks the activity as out of date. Each PUT renews it. |
| `endAfter` | Seconds, up to 28800, until the gateway ends the activity and removes it from the Lock Screen, at the latest 7 hours 59 minutes after the activity started. A PUT that includes it moves the deadline; one without it keeps the deadline. Set it whenever you know when the activity is over, because you may not be running then. |
| `relevance` | 0 to 100. Give an imminent deadline a higher score than a background task. This ranks Lykta activities on the Lock Screen and in the Dynamic Island. iOS controls grouping and placement alongside other apps. |
| `ifRevision` | Apply the PUT only if the activity is still at this `revision`; otherwise fail with `conflict`. |
| `cursor` | Newest action sequence your data accounts for, 0 or greater. The gateway keeps its values for paths changed by later taps. |

iOS budgets how many activities an app may start by push. Once the budget is
spent it silently drops new starts for a while, so keep one name per purpose and
update it; never end and restart an activity to refresh it.

A PUT shows the activity right away, and Lykta cannot start one later by
itself. To show something at a later time, have a scheduler that outlives your
session send the PUT then, such as your harness's scheduled tasks or one the
user already uses, and tell the user what you set up. If you know of none, say
so and ask the user how to schedule it instead of leaving a process running. A
reminder that only needs to alert the user at a time belongs in their reminders
or calendar app.

Write bodies as compact single-line JSON, and repeat similar rows with `each`
over a data list instead of copying nodes; both cut the tokens you write.
Reuse identical nodes across presentations with root `parts` and `{"use":"name"}`.

`lykta put` waits up to 10 seconds for Apple's answer and prints the
activity's [status](#status) and `data`, so it needs no read afterwards:
`delivery` is `accepted`, or says what happened. It also prints
`payloadBytes`, the push size Lykta checks against APNs' 4096-byte limit; iOS
also caps the name plus content at 4096 bytes, which a long name can make the
tighter limit.

Updates normally send only `data`; the title and layout keep their last values.
Timers and timer-driven progress run on the phone, so send them once instead of
updating every second. The phone shows at most one update per second per
activity; faster PUTs collapse into the latest state.

```sh
lykta put activities/deploy deploy.json

lykta put activities/deploy <<'EOF'
{"data": {"service": "api", "step": "Done", "done": 5, "total": 5, "progress": 1, "started": 1793000000}}
EOF
```

## Buttons and toggles

When a tap should open a source, use the item's HTTPS permalink from the
source app. For an app-specific URL, copy the app's link or use its
documented format. Put the URL in `layout.link` on
widgets and activities, or top-level `link` on notifications.

Layouts can hold [links, buttons and toggles](references/controls.md). A
toggle changes a boolean in the activity's or widget's data on the gateway and
redraws the activity or reloads the widget, so a checklist works while no agent
runs. A button can change the data the same way with `set`, `add` and `now`, so
steppers, resets and pause buttons work on their own. Agents read every press
and toggle with `lykta get actions`:

```sh
lykta get actions
lykta get 'actions?after=40&wait=25'
```

```json
{"actions": [{"seq": 41, "activity": "deploy", "button": "retry", "at": "2026-10-21T18:02:11Z"}], "cursor": 41}
```

Each record names exactly one of `activity` or `widget`, by its name. Widget
controls need Lykta 0.14.0; see [widget taps](references/widgets.md#taps).

Without `after`, only actions that arrive during the request count, and the
`cursor` marks where to continue. `wait` (0 to 25 seconds) holds the request
open until an action arrives, so loop on it with the returned cursor to answer
presses within a second. Toggle changes appear as
`{"toggle": "items.0.done", "isOn": true}`. Actions are kept for a day.

Widget buttons wait for a reload. In a Live Activity the phone can show a
button's `set` and `add` results at the touch when the changed values keep
their size and place. Changes using `now` or `since` wait for the gateway.
Give buttons visible feedback even when an agent does the work. Mark the
pressed option or show "Starting…", then correct it with a PUT if the work
fails. For instant feedback in an activity, give changing values a fixed
`frame`, keep the same controls on screen and set
an opaque `background`; [fast presses](references/controls.md#fast-presses) has
the rules. `lykta render` and a PUT with a layout list in `warnings` every
button whose result waits and what to change. Fix those before you finish,
unless the wait is intended, such as for a control that disappears. For a
change that waits, `{"contentTransition": "identity"}` on its text and
`{"animation": {"value": "{{level}}", "curve": "linear", "duration": 0.05}}`
on its colors and bars save most of another second of animation.

Such a press has already changed the data when it reaches you, so read the
activity or widget for the result instead of applying the press again. A
press counts for the button with that name that the activity or widget shows
when the press arrives, so name buttons for what they do, such as
`approve-deploy-42` rather than `yes`.

The user can tap again while you work. With `cursor`, a `set` that would
remove a path changed by a later tap fails with 409. Read again before replacing
that path. When you send `data` or `set` after reading
presses, add `"cursor"` with the `seq` of the newest press your values
account for, such as `"cursor": 41`. For every path a later press changed,
the gateway then keeps its own value instead of yours, and the PUT prints the
data it stored. Without `cursor`, your data replaces everything, including
what the user tapped after you read it. An agent that does not follow presses
reads the activity or widget first and sends the `revision` it read as
`ifRevision`; on `conflict`, read again and redo the change.

## End

`lykta delete activities/{name}` ends the activity with its last content. The
system keeps it on the Lock Screen for up to four hours;
`lykta delete 'activities/{name}?dismissAfter=seconds'` (0 to 14400) removes it
sooner.

iOS ends an activity eight hours after it starts and keeps it on the Lock
Screen for up to four more, beside any new activity with its name. Status with
no end, such as a dashboard, belongs in a [widget](references/widgets.md). To
keep it in an activity anyway, send `endAfter`, `title` and `layout` with every
update: the gateway then removes the activity before the limit, and your next
PUT starts a fresh one. Every start includes an alert, even when you omit
`alert`. For quiet overnight status, use a widget with separate milestone
notifications.

The user can also end an activity in the Lykta app. It then ends as with
`dismissAfter=0`, and the phone records `app.endActivity` in the events.

## Status

`lykta get activities/{name}` returns the newest activity with that name,
including its current `data` and `revision`, and `lykta get activities` lists
recent ones:

| Field | Values |
| --- | --- |
| `state` | `starting`, `live`, `ending`, `ended` |
| `delivery` | For the current revision: `pending`, `accepted` (Apple accepted the push), `throttled`, `unknown`, `failed` |
| `device` | What the phone last reported: `pending`, `active`, `stale`, `ended`, `dismissed`, `unknown`, or `null` before its first report |
| `error` | Why delivery failed or the activity ended, or `null` |
| `layoutReadable` | Whether the phone could draw the current content, or `null` before it reports. `false` means it shows only the title |

Accepted means Apple took the push. Only the phone can confirm what it
displayed. After a burst the gateway can send its last update again at
priority 10, without repeating an alert or moving the stale date.

## Debug

When an activity does not appear or update, read `lykta get events` before
retrying. It returns this phone's newest events, oldest first, from both sides:

- The gateway: `activity.put` and `widget.put` with the `cursor` and the
  paths `kept` from later presses, `actions.read` when an agent reads
  presses, `push.start`, `push.update` and `push.end` with Apple's outcome,
  `pushID`, `ms`, `priority` and `idleMs`, the time since the gateway last
  used its connection to Apple, `device.sync`, `request.failed`.
- The phone: `activity.observed`, `activity.content` with `source`, `tap`
  when a tap's answer drew it and `push` otherwise, `activity.state`,
  `app.error`, `app.authorization`, `metrickit.diagnostic`.
- For links, `app.openLink` reports whether iOS opened the URL (`opened`)
  and the notification ID when applicable. It omits the URL. A successful
  open does not confirm which screen the destination app showed.
- A tap: `activity.action` from the phone and from the gateway and the
  phone's `activity.tapUpdate` share an `action` id. Together they time it:
  the app's age when the tap ran (`processAgeMs`), the request (`requestMs`,
  with `dnsMs`, `connectMs`, `tlsMs` and `reusedConnection`), the gateway's
  handling (`ms`) and the update call (`updateMs`). A `tapUpdate` whose
  content never appears with `source: tap` was dropped by iOS.

A `fingerprint` that matches between `push.*` and `activity.content` proves the
phone received that exact content. An accepted `push.start` followed by
`activity.unseen` means iOS dropped the start, usually because the start budget
is spent; wait instead of retrying. An `app.authorization` with
`activitiesEnabled: false` means the user turned Live Activities off. Pass
`events?after=<seq>` to read only newer events and `limit` (1 to 1000, default 200).
An `after` newer than the gateway's newest event fails with `invalid_request`;
read once without it to start again.

## Errors

Errors are JSON, and the message names the JSON path to fix:
`{"error": "invalid_layout", "message": "lockScreen.hstack[1].colour: unknown key; expected alignment, hstack, modifiers, spacing"}`.

- `payload_too_large`: the push, or the activity's name and content together,
  would exceed Apple's 4 KB limit. The message says which, and estimates how
  many compressed bytes the costliest JSON paths take; simplify those or
  shorten text.
- `device_not_ready`: the user has to open the Lykta app once.
- `too_many_activities`: end an activity first.
- `conflict`: the activity changed since the `ifRevision` you sent, or a tapped
  control no longer exists.
- `app_update_required`: the user's Lykta app is older than a feature in the
  layout, named in the message with its path. Resend without it, or ask the
  user to update Lykta and open it once.

Repeating a PUT is safe, but a repeated `alert` lights up the phone again.

## Examples

Each example is a complete PUT body, such as `examples/homelab.json`, which
`lykta docs` prints. Read all of them before designing your first layout, as
[Design](#design) says. Their times are Unix seconds around 1793000000; set
real ones with `now` rather than computing them.

| Example | Shows |
| --- | --- |
| [agent-question](examples/agent-question.json) | An agent's question in a chat bubble; a reply button records the answer and shows it as the user's reply |
| [ai-usage](examples/ai-usage.json) | Weekly Claude and Codex limits and a monthly Copilot budget as rings around each brand's mark, amber once one runs low |
| [app-review](examples/app-review.json) | App Store review stages for a build, on a card colored by the review state |
| [homelab](examples/homelab.json) | A server dashboard of a CPU chart and gauges, each linking to Grafana, that flags a missed heartbeat |
| [jira-release](examples/jira-release.json) | A release's issues as a donut chart, light theme, a link per blocker |
| [living-room](examples/living-room.json) | A lamp's dimmer and scene picker whose buttons all answer at the touch, because every value they change keeps its place |
| [movie-night](examples/movie-night.json) | A film timer between drawn curtains that pauses, takes a break with the lights up and resumes where it stopped |
| [orion-return](examples/orion-return.json) | Artemis II's figure-eight path around the Moon and home, drawn in SVG with Orion placed by progress |
| [pr-inbox](examples/pr-inbox.json) | Pull requests as rows from a list that slide in and out, each opening GitHub |
| [printer](examples/printer.json) | A drawn printer whose print grows in the filament's color, with a camera check and pause and resume buttons that move the finish time |
| [puppy-potty](examples/puppy-potty.json) | Time since the last trip outside around a drawn puppy; a button restarts the clock and counts the trip, with an Apple Watch view |
| [recipe-steps](examples/recipe-steps.json) | Cookbook steps looked up by number that change at the touch of Next and Back, with a ring timer each timed step starts and stops |
| [shopping-list](examples/shopping-list.json) | A checklist grouped by aisle that works without an agent and follows light and dark mode |
| [solar-eclipse](examples/solar-eclipse.json) | A countdown to totality over the eclipse's phases, drawn in SVG with a glowing corona |
