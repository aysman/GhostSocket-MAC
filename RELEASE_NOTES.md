## What's New

### MultiExec
- **Sessions across tabs & groups:** Moved `MultiExecGridView` to a single top-level view in `ContentView` while MultiExec is active, fixing blank/black terminals when combining sessions from different tabs or groups.
- **No duplicate input:** Switched `MultiExecKeyBroadcaster` from `keyDown(with:)` to direct raw-byte delivery via `process.send(data:)` using `TerminalHostCache`, preventing characters from repeating in the active pane.
- **Clipboard broadcast (`Cmd+V`):** Added pasteboard broadcasting with `\r\n` / `\n` → `\r` line-ending normalization and guarded other `Cmd+...` shortcuts from leaking characters to sibling panes.
- **Graphical layout picker & slot assignment:** Added visual layout options matched to the number of selected sessions (2: `1×2`, `2×1`; 3: `2+1`, `1+2`, `1|2`, `2|1`; 4: `2×2`, `1×4`, `4×1`) plus **Slot assignment** pickers to place or swap any session into any pane.
- **Layout & redraw fix:** Added `syncNow()` in `SessionHostView.layout()` and deferred `term.frame = host.bounds` after SwiftUI reparenting so live terminals always render with the right dimensions.

### Toolbar & UI
- **Cleaner terminal view:** Removed the persistent `Record Session Log` bar above the terminal to free up vertical space.
- **Main toolbar integration:** Moved **MultiExec** and **Session Log** (`Start/Stop Recording Log`, `Timestamps`, `Mask Secrets`, `Reveal Log File in Finder`) into the main top toolbar.
