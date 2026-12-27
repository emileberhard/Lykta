# Controls: links, buttons and toggles

Live Activities take controls only in `lockScreen` and `expanded`. Widgets
take buttons and toggles in `systemSmall`, `systemMedium`, `systemLarge`,
`accessoryCircular` and `accessoryRectangular`, from Lykta 0.14.0. They take
links in the Home Screen families and `accessoryRectangular`. `accessoryInline`
and the background take no controls, and a label cannot contain another
control. Buttons and toggles work once the phone is unlocked.

- A `link` opens its URL, like the presentation-wide `link`.
- A `button` press is delivered to agents through `GET /v1/actions` with the
  button's name, which is 1 to 64 characters from `a-z`, `0-9`, `-`, `_` and
  `.`. Unless the button changes the data itself, nothing on the phone changes
  until an agent responds with an update.
- A `toggle` names a boolean in the data instead of holding a state. A tap
  flips that value on the gateway, which redraws the activity or reloads the widget and also
  reports the change through `GET /v1/actions`. A checklist therefore works
  without any agent listening. Inside `each`, `"toggle": "item.done"` names the
  current entry.

A button changes the data on the gateway, which redraws the activity or reloads the widget,
so it works while no agent runs:

| Key | Change |
| --- | --- |
| `set` | `{"path": value}` sets each path to the value. Values fill from the data like the rest of the layout, so `"set": {"answer": "{{choice.label}}"}` copies a label. |
| `add` | `{"path": number}` adds the number to the number at the path. `{"path": {"since": "date.path"}}` adds the seconds since the date at that path, which moves a paused timer's start and end past the pause. |
| `now` | `{"path": seconds}` sets the path to the time the gateway receives the press, in Unix seconds, plus the seconds. |

Paths name values the data already holds, take `each` names and brackets like
placeholders, and each value changes once per button. Every change reads the
data as it was before the press. A press whose result the layout cannot show,
such as Next past the last step, changes nothing. Buttons that share a name
must change the data alike. A press counts only for a control the data shows,
so a button in the branch of an `if` on data that is not taken does nothing,
and a second tap on Pause after the activity paused is ignored.

```json
{
  "hstack": [
    {"button": "back", "label": {"symbol": "chevron.left"}, "add": {"index": -1}},
    {"text": "{{steps[index].name}}"},
    {"button": "next", "label": {"symbol": "chevron.right"}, "add": {"index": 1}}
  ]
}
```

A timer that pauses and resumes keeps `pausedAt` null while it runs:

```json
{
  "hstack": [
    {"timer": ["{{start}}", "{{end}}"], "pausedAt": "{{pausedAt}}", "modifiers": [{"frame": {"width": 56}}]},
    {
      "if": "{{paused}}",
      "then": {"button": "resume", "label": {"symbol": "play.fill"}, "set": {"paused": false, "pausedAt": null},
               "add": {"start": {"since": "pausedAt"}, "end": {"since": "pausedAt"}}},
      "else": {"button": "pause", "label": {"symbol": "pause.fill"}, "set": {"paused": true}, "now": {"pausedAt": 0}}
    }
  ]
}
```

```json
{
  "vstack": [
    {"each": "items", "as": "item", "do": {
      "toggle": "item.done", "style": "checkbox",
      "label": {"if": "{{item.done}}", "then": {"text": "{{item.name}}", "modifiers": [{"strikethrough": true}]}, "else": "{{item.name}}"}
    }},
    {"button": "restock", "label": "Add more", "style": "bordered"}
  ],
  "alignment": "leading"
}
```

## Fast presses

In a Live Activity, an update takes about a second. The phone draws the result
of a button's `set` and `add` at the touch, from Lykta 0.23.0, and takes the
old value back after two seconds if the gateway refuses the press or cannot
be reached. It needs a layout that holds still:

- Give one line of text a press changes a `frame` with a `width` and
  `lineLimit` 1, and anything else that could change size a `frame` with a
  `width` and `height`. Bars, gauges, shapes and colors keep their place.
- Set an opaque layout `background` that presses leave alone. It covers the
  old Lock Screen value.
- Keep the same controls. Mark a picked option with colors from the data, as
  [living-room](../examples/living-room.json) does, instead of swapping it
  with `if`. In an `each` picker use `"button": "{{item.id}}"` and
  `"set": {"selected": "{{item.id}}"}`. Keep that button and put
  `"if": {"equals": ["{{item.id}}", "{{selected}}"]}` in its fixed-size
  label. Use unique, stable button names so reordering keeps the selection.
  For on and off, use one button that swaps two opposite values, as
  below, or a `toggle`, whose own switch answers at the touch while everything
  else it changes waits.
- Place controls side by side. A button that a `zstack`, `overlay`, `offset`,
  `scale` or negative spacing could put under another control waits.
- Keep changing values out of large `zstack` and `viewThatFits` nodes, use few
  charts and gauges beside many buttons, and put a `clip` around `shadow`,
  `offset`, `rotation`, `scale` and `blur`.
- Show the result in the control's own Dynamic Island region; other regions,
  and results of `now` and `since`, wait for the update. A warning names
  the other region when an otherwise ready patch would cross that boundary.

A value drawn ahead switches without its `contentTransition`. `lykta render`
and a PUT with a `layout` list in `warnings` the buttons whose results wait
and what to change. This stepper, its bar and its mute button, with
`"muted": false, "audible": true` in the data, answer at the touch:

```json
{
  "hstack": [
    {"button": "down", "label": {"symbol": "minus"}, "add": {"index": -1}},
    {"text": "{{index}}", "modifiers": [{"lineLimit": 1}, {"frame": {"width": 48}}]},
    {"button": "up", "label": {"symbol": "plus"}, "add": {"index": 1}},
    {"gauge": "{{index}}", "max": 10, "style": "linearCapacity"},
    {
      "button": "mute", "style": "plain",
      "set": {"muted": "{{audible}}", "audible": "{{muted}}"},
      "label": {
        "if": "{{muted}}", "then": {"symbol": "speaker.slash.fill"}, "else": {"symbol": "speaker.wave.2.fill"},
        "modifiers": [{"frame": {"width": 44, "height": 40}}]
      }
    }
  ]
}
```
