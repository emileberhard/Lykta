# Widgets

A widget is a place on the user's Home Screen or Lock Screen that is always
there, such as today's steps, a balance or a server's health. Its layout uses the same nodes,
modifiers and parts as a Live Activity; only the root keys differ, as the
[layout reference](layout.md#presentations) shows. Read that reference and the
example before designing your first widget:

```sh
lykta docs references/layout.md
lykta docs examples/widgets/steps-widget.json
```

## Send

`lykta put widgets/{name}` creates the widget when the phone has none with that
name, and updates it otherwise. Names follow the rules for activities.

| Field | Meaning |
| --- | --- |
| `title` | Required to create; up to 120 characters. The user picks the widget by this title, and the phone shows it when it cannot draw the layout. |
| `layout` | Required to create: at least one family, such as `systemSmall`, and optionally `background` and `link`. |
| `data` | Values for `{{path}}` placeholders. Replaces the previous data. |
| `set` | Replace existing data paths, e.g. `{"stats.total": 4}`. Omit `data`. Paths cannot overlap each other or `now`. Null sets a value. To remove keys send the whole `data` object. |
| `now` | `{"path": seconds}` sets each path to the gateway's time plus the seconds, as for activities. |
| `staleAfter` | Seconds after a change until the widget draws as out of date: Home Screen sizes add a clock badge, and `{"if": "stale"}` holds, which is the only sign in the Lock Screen sizes. |
| `ifRevision` | Apply the PUT only if the widget is still at this `revision`; otherwise fail with `conflict`. |
| `cursor` | Newest action sequence your data accounts for, 0 or greater. The gateway keeps its values for paths changed by later taps. |

A widget has no `alert`, `endAfter` or `relevance`; it stays until you delete
it. A phone holds at most 32 widgets. Updates normally send only `data`.

```sh
lykta put widgets/steps steps.json
lykta put widgets/steps <<'EOF'
{"data": {"steps": "8,120", "goal": "10,000", "fraction": 0.81}}
EOF
```

After creating a widget, give the user its exact title and a size it supports.
It appears only after they add Lykta and choose that title under **Widget**.

- On the Home Screen, touch and hold an empty area, then choose Edit → Add
  Widget → Lykta. Once placed, touch and hold the widget and tap Edit Widget.
- On the Lock Screen, touch and hold, choose Customize → Lock Screen and
  add Lykta. Tap the widget while still customizing.
- On a Mac showing iPhone widgets, right-click the Lykta widget and choose
  Edit Lykta. If clicking it asks for unavailable iPhone Mirroring, open
  the app on the phone. The widget can still display on the Mac.

`placed` lists the sizes in use.

## How updates arrive

The gateway tells the phone that its widgets changed with a push, at most once
every 20 minutes, and iOS then reloads every Lykta widget when its budget
allows. Updates in between collapse into the latest data. Each widget also
asks iOS to reload it at its stale time, or after three hours at the latest,
and iOS decides when it does. Opening the Lykta app reloads every Lykta widget
at once, so a user who wants a change now can open it. A widget therefore
suits values that change over hours; for something that changes
from minute to minute, use a Live Activity. Timers and relative `date` nodes
keep counting on the phone between reloads, so send a deadline once instead
of a countdown.

`lykta put` waits up to 10 seconds for a place to load the change, returning
early when the outcome is known, and prints the widget's status:

| Field | Values |
| --- | --- |
| `delivery` | `notPlaced` (no place shows it; it loads when the user adds it), `pending` (the push goes out at `nextPush`, or, without one, the phone loads the change when it next reloads), `accepted` (Apple took the push; the phone reloads when iOS allows), `fetched` (a place on the phone loaded this revision and can draw it), `failed` (see `error`, such as a Lykta app too old to draw the widget) |
| `placed` | The sizes that show the widget |
| `fetched` | `{"revision", "at"}` of the newest revision a place loaded |
| `revision`, `id`, `createdAt`, `updatedAt` | As for activities |

`pending` is normal: it means your change waits for the next push window, not
that something failed. Don't send it again. An `accepted` that never becomes
`fetched` usually means the phone was offline and missed the push; the widget
asks iOS to load it again within a few hours, and iOS decides when.

## Design

Design each family you send for its size, and leave out the ones the subject
does not suit. Each family is a separate root in the layout; share nodes
between them with `parts`.

| Family | Size on large iPhones (smaller) | Suits |
| --- | --- | --- |
| `systemSmall` | 170 × 170 (155 × 155) | The one value that matters, large, with a short label |
| `systemMedium` | 364 × 170 (329 × 155) | That value with context beside it, such as a chart of the week or a short list |
| `systemLarge` | 364 × 382 (329 × 345) | A dashboard: the value, a chart and a few rows |
| `accessoryCircular` | 76 × 76 (68 × 68) | A gauge or a symbol with a number of up to four characters |
| `accessoryRectangular` | 172 × 76 (153 × 68) | A headline with two short lines or a small chart |
| `accessoryInline` | One line, about 20 characters | A symbol and a short phrase |

The preview clips Lock Screen widgets to the smaller sizes above, with a
circle for circular widgets and 225 × 26 for inline. It warns when the
content needs more space before clipping. Check the corners and leave room
for margins, text changes and the phone’s locale even without a warning.

The system adds margins of about 16 points around the Home Screen families, so
their roots need no padding. People read widgets from across the room: keep
text short and large, and leave detail to a tap through `link`.

The Home Screen background, a paint or a node, carries the subject's identity.
The system removes it in StandBy and replaces it with glass or a tint when the
user tints the Home Screen, so the content must stay readable without it:

- Under `{"if": "showsBackground"}`, choose the colors for your background;
  in the `else`, use `primary` and `secondary`.
- When `accented` holds, the system draws the widget in one tint and tells
  parts apart only by opacity, so the layout must not rely on color.

The Lock Screen families are always `vibrant`: the system ignores their colors
and draws them in shades of one color over the wallpaper, without a
background. Home Screen sizes can be `vibrant` too, such as on the iPad Lock
Screen. Use weight, size and opacity to separate parts. A gauge or
`{"accessoryBackground": true}`, first in a `zstack`, gives a circular or
rectangular widget the system's own backdrop. `accessoryInline` draws one line
of text after an optional symbol, so put the value first. A Lock Screen widget
shows no badge when its content goes out of date, so use `{"if": "stale"}` in
those sizes when an old value would mislead.

Widgets show on the Lock Screen, in StandBy, on a Mac that shows iPhone
widgets and on Apple HomeView, where anyone nearby can read them. Leave
private details out, or mark the nodes that hold them
`{"privacySensitive": true}`, which the system hides when it hides private
data, such as on the Lock Screen while the phone is locked.

Put the destination for a tap outside the controls in `layout.link`. A
`link` node can open a different URL for part of a Home Screen widget or
`accessoryRectangular`. Buttons and toggles keep their own actions.

For example, if the user has a shortcut named “Show Route” and wants a tap
to run it, use its exact name, URL-encoded.

```json
{"title":"Commute","layout":{"systemSmall":"Train at 08:15","link":"shortcuts://run-shortcut?name=Show%20Route"}}
```

`lykta render widgets/{name}` draws every family the body has, as the main
skill's [Preview](../SKILL.md#preview) describes. It draws the Lock Screen
sizes in their colors and the Home Screen sizes with their background, so
check `vibrant` and `accented` on the phone.

The [steps example](../examples/widgets/steps-widget.json) shows every family,
with the week's chart in the medium and large ones, and renders them all in the
app's examples.

## Taps

From Lykta 0.14.0, `button` and `toggle` work in every family except
`accessoryInline`, and never in the background. Their [layout rules](controls.md)
are the same as for Live Activities: a toggle sets its data boolean, and a
button applies `set`, `add` and `now` using the data from before the tap.
The gateway commits the change and its action log together and raises the
revision when the data changed, and the phone reloads the tapped widget right
after the tap. A tap sends no push, so your answer to a press, a PUT, goes out
at once unless a push went out in the last 20 minutes; `nextPush` says when. A
tap on a locked phone asks the user to unlock it first. A tap on a control
your latest PUT removed, or one whose result cannot fill or fit the layout or
needs a newer app, changes nothing and never appears in `actions`.

Read taps with `lykta get 'actions?after=0'`. Widget and activity taps share
one cursor; a widget record names `widget` instead of `activity`:

```json
{"seq": 41, "widget": "water", "button": "drink", "at": "2026-10-27T08:00:00Z"}
```

The [water example](../examples/widgets/water-widget.json) has a button and a
toggle that work without an agent. When you rewrite a widget's data, send
`cursor` as for activities, or read `widgets/{name}` first and send
`ifRevision`, so your update cannot overwrite a tap.

## Read, list and delete

`lykta get widgets` lists the phone's widgets with their status, and
`lykta get widgets/{name}` adds the stored `layout` and `data`.
`lykta delete widgets/{name}` deletes a widget: every place that showed it
shows it as removed, and a later PUT with the same name creates a new widget
the user has to choose again. Update a widget rather than deleting and
recreating it.

## Errors and debugging

Errors are those of activities, plus `too_many_widgets` when the phone already
holds 32. `app_update_required` names the feature the phone's Lykta app is too
old to draw.

`lykta get events` shows `widget.put`, `widget.delete`, `widget.placed` (a size
added or removed on the phone), `push.widgets` with Apple's outcome and
`widget.fetch` (a place loaded a revision), and `widget.action` for taps. A
`push.widgets` without a later `widget.fetch` means iOS has not reloaded yet,
which it does when its budget allows.
