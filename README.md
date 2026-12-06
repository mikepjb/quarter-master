# Quarter Master

The application to manage time, based on breaking down hours into 4 chunks or
quarters.

## How to get started

Quarter master work primarily as a TUI or CLI on the terminal, you can build it
with:

```bash
./zig/download.sh # to get your own Zig 0.17.1 executable
zig build # where it will compile to ./zig-out/bin/qm

# From there you can copy it to somewhere on your path.
```

## How this application works

- Config is loaded first
- State is loaded second
- In TUI mode (the default with `qm`):
    - We render the initial UI
    - Wait for input
    - Highlight the current hour in yellow on today's grid, refreshed on input
      (dates and hours currently use UTC).
    - Truncate grid labels to fit their cells.
- (planned) you should also be able to use `qm add get milk` to create new tasks
  without opening the TUI.
- (planned) we also want to compile this project to WASM and provide a simple
  interface to potentially use Quarter Master in a PWA/mobile web app.

## Potential Improvements

Suggested order:

1. Add `u` for undo and `Ctrl-r` for redo: centralize reversible schedule edits
   with bounded history; this is the largest application-logic change.
2. Handle terminal resize/scroll: add a viewport that keeps selection visible
   and prevents grids taller than the terminal from scrolling on redraw.
3. Extract UUID generation when useful; reduce `tui.zig` through these changes
   and cohesive rendering extraction, rather than splitting for line count.

## Post improvements

- explore whether we can send the schedule/actions etc to an android app (that
  we create) that is a simpler read-only view via something like bluetooth.
