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
- (planned) you should also be able to use `qm add get milk` to create new tasks
  without opening the TUI.
- (planned) we also want to compile this project to WASM and provide a simple
  interface to potentially use Quarter Master in a PWA/mobile web app.

## Potential Improvements

- Drawing functions could be functional, build and return a string.
    - Makes it easier to test the draw functions given a particular state.
- Day of the week for blocks so i.e mon/fri is family not travel.
    - also day of the week on the top row i.e Tue dd-mm-yyyy
- React on terminal window resize/scroll.
- (vim enhancement) auto-grep for TODOs keybinding, fail over 12? dirty dozen
  error lol
- gg + G and positional arguments for both creation of actions/schedules AND
  movement within the grid.
- Ability to move task => action
- task/action or input in general has no visual feedback yet, need an ex style
  bottom row most likely
- need to extract ascii term codes to term.zig and clear up TODOs
- tasks.. should have ids too lol
- all ids should be uuids most likely so we don't have to track existing ids.
- input is large enough in tui.zig probably needs a tui/input.zig kinda
  extraction.
- General Zig improvement, need to figure out how to extract "standard" building
  blocks like id generation/time etc, is "stdx" the way? what other options do
  we have and hopefully there are some that are also applicable to other
  languages like javascript/golang. utils is not the answer! hopefully!
- 'u' for undo and 'C-r' for redo lol going full vim here.
- TUI is 650 lines of this codebase!
- numerical prefix for movement i.e 10j or 5<left> etc
- better drawing of the grid, still get the ocassional flash
