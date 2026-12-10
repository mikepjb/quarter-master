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

## Types and colors

Press `t` over a grid item to cycle `social → health → wealth → study → fun → void → social`.
New items default to `wealth`, except new grid actions inherit the recurring
block's type at their starting cell, if present.
An action takes priority over its underlying recurring block, including on
continuation cells. In the task list, `t` changes the selected task's type.
Types are saved, and scheduling a task preserves its type. Actions are bold
and type-colored; recurring blocks are always gray because they are only
pencilled in.

Below the grid, the selected item's `description (type)` appears on the left
(including on action continuation cells). Six colored percentages are aligned
on the right, in social/health/wealth/study/fun/void order, without labels. These are
rounded percentages of the full 24-hour day booked by actions; pencilled-in
blocks and unscheduled tasks do not count. Overlapping actions count once,
matching the grid's later-action priority. Long descriptions are truncated to
keep the footer on one row.

Press `l` to toggle the task list. Use the arrow keys for movement (`h`, `j`,
`k`, `w`, and `b` also work); `l` no longer moves right. Press `?` for help.

Override the type colors used for actions, tasks, and totals in `~/.qmrc`:

```ini
color_social = magenta
color_health = green
color_wealth = white
color_study = cyan
color_fun = bright_blue
color_void = red
```

Only the 16 terminal colors are accepted: `black`, `red`, `green`, `yellow`,
`blue`, `magenta`, `cyan`, `white`, and their `bright_` variants (for example,
`bright_cyan`). Actual shades follow your terminal palette.

## Potential Improvements

Suggested order:

1. Handle terminal resize/scroll: add a viewport that keeps selection visible
   and prevents grids taller than the terminal from scrolling on redraw.
2. Reduce `tui.zig` through cohesive rendering extraction, rather than splitting
   for line count.
3. Longer term view
    - we could have 'themes' for a given day/week/year
        - i.e year of exploring
        - i.e game dev week

