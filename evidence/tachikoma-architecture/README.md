# Terminal architecture audit

Reviewed [Architecture](https://kahliburke.github.io/Tachikoma.jl/dev/architecture), [Input & Events](https://kahliburke.github.io/Tachikoma.jl/dev/events) and the installed Tachikoma 2.8.1 implementation.

- [`input.jl`](../../src/plugins/Terminal/input.jl) owns the terminal input lifecycle and the few compatibility shims Tachikoma cannot express as `KeyEvent`s. `TextArea` owns ordinary editing; `ScrollPane` owns wheel, scrollbar and paging. The app owns the distinction between a click and a transcript drag. Mouse routing uses the last painted pane, and changing panes or mouse modes ends its scrollbar drag.
- [`terminal.jl`](../../src/plugins/Terminal/terminal.jl) applies background notices through `update!`. A bounded `pre_render!` drain preserves FIFO order across provider, voice and display notices without letting a busy producer delay paint indefinitely. Tachikoma's `TaskQueue` drains to empty. Default framework bindings stay off so they do not intercept Julia Forever's editor and voice shortcuts.
- [`display.jl`](../../src/plugins/Terminal/display.jl) prepares wrapped spans for the active transcript and lets `ScrollPane` paint them. Steady redraws reuse those rows; streaming rewraps only the live tail. Figures and running clocks are drawn only when visible. The pane no longer holds a callback that captures a `Frame`.

## Performance

Apple M1 Max, Julia 1.14.0-beta2, Tachikoma 2.8.1. Compared `0f65faa` with this change: 100 warmed `view` passes at 120×36, with 300 expanded tool turns, Markdown links and wrapped results. Streaming adds a text delta before each timed paint. Times exclude terminal diff/IO and notice processing.

| View | p95 before | p95 after | Median allocated bytes before → after |
|---|---:|---:|---:|
| Unchanged transcript | 37.83 ms | 0.056 ms | 49,191,344 → 83,904 |
| Streaming tail | 37.07 ms | 0.071 ms | 49,212,432 → 105,264 |

The full Tachikoma loop drew 300 frames in 5.00 s with the 300-turn fixture after warmup. The last three seconds of the live PTY capture averaged 60.0 fps (p95 frame interval 18.2 ms).

**Remaining hotspots:** A cold rewrap of the 300-turn expanded transcript still took ~34 ms and 47 MiB. Resizing, expanding cards or applying a new commit can invalidate the layout. `refreshterminal` also reprojects the committed history and usage on commit. On warmed frames, the largest sampled allocation source was Tachikoma's glyph handling in `set_string!`. Agent-supplied panel or figure callbacks still run synchronously in `view`.

## Live verification

Ran the source in a private 112×17 PTY using the ChatGPT subscription on `gpt-6-luna` at `max`. The Julia tool computed `sum(abs2, 1:12) == 650` and the turn completed. Verified Kitty Option+Left and Shift+Enter, Ctrl+Enter not submitting, inert multiline paste, Tab completion, repeated legacy F2 toggles, and F1 ignoring a Kitty key repeat. While scrolling the live transcript, dragging over a tool group selected text without opening it; clicking expanded the group and its call. Opening help during a scrollbar drag released it. Ctrl+X emitted the selected text via OSC 52, and clicking a Markdown link called a private stub opener rather than switching to a browser. On exit the app restored its terminal modes.

[Recording](live.tach) · [Drag selection](selection.png) · [Expanded tool result](tool-details.png)
