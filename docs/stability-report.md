# Monitor Studio: stability report

23 December 2026, commit `0159e7d` on `improved`. Two independent reviews (Claude and Astra). Nothing was changed.

**Update, same day:** "Fix first" items 1 to 4 and items 11 and 12 are fixed. The rest is open.

## Short answer

The everyday path now works: your log shows the saved layout restoring by itself when the monitor was connected (11:09). What is not yet solid is everything around it: getting out of a bad state, and never losing saved data.

The standard to aim for, in four promises:

1. **I can always get back.** Recovery and Undo win over automation.
2. **It never says "saved" unless it saved exactly what I saw.**
3. **It restores quietly, every time**: restart, sleep, dock, reload.
4. **It never loses my layouts.**

"Proof" below: **Reproduced** = run in a sandbox with a fake Hyprland. **Read** = from the code only.

## Fix first: two of these are from my latest change

| # | What you would see | Fix | Size | Proof |
|---|---|---|---|---|
| 1 | **The documented recovery no longer works.** `hyprctl reload` used to rescue a bad layout; the plugin now puts the saved one straight back. *(New in `0159e7d`.)* | Add a "stop restoring" recovery command, and pause restore if a reload follows a restore quickly | M | Reproduced |
| 2 | **Undo does not stick.** After Undo, the next config reload brings the layout back. *(New in `0159e7d`.)* | Undo pauses restore until the monitors change | S | Reproduced |
| 3 | **A failed Keep near the end of the countdown leaves the unconfirmed layout on screen**, with nothing left to revert it | The countdown timer waits for Keep to finish, then reverts if needed | M | Reproduced |
| 4 | **A damaged profile file wipes every saved layout** on the next Keep, with no backup | Keep the bad file, keep a last-good copy, tell the user | S | Reproduced |

## Next: saving and restoring

| # | What you would see | Fix | Size | Proof |
|---|---|---|---|---|
| 5 | Two actions at once lose data (10 at once: 9 lost; unlikely by hand) | One lock for every write | M | Reproduced |
| 6 | Saving workspaces when the change is rejected still stores it | Apply first, save only on success | S | Reproduced |
| 7 | If Hyprland refuses part of a layout (such as turning a screen off), Keep can save it anyway | Reject partial results | M | Read; Astra ran the logic |
| 8 | A monitor on a new port (`DP-4` to `DP-6`) is not restored | Match by serial number and rename, when unambiguous | M | Reproduced |
| 9 | After sleep, positions can reset with the same monitors, and nothing restores them | Compare once after waking | M | Read |
| 10 | Screens restore, but workspaces go to the wrong monitor | Check workspaces separately from positions | S | Read |
| 11 | The "retry when busy" I added never runs, because the panel counts busy as editing. *(New.)* | Separate "busy" from "editing" | S | Read |
| 12 | An old Undo notification can overwrite a newer workspace change | Any new change cancels older Undo | S | Read |

## Polish: what makes it feel finished

| What you would see | Fix | Size | Proof |
|---|---|---|---|
| About a third of one CPU core used while idle: a 1.6 s check every 5 s | React to monitor events; poll only something tiny | M | Measured on your machine |
| Swap sides on stacked screens of different widths leaves them touching only at a corner | Swap along the shared edge | S | Reproduced |
| With three screens, keyboard focus lands on the hidden Swap button | Skip hidden buttons | S | Read |
| Keep errors show technical text | One plain sentence and what to do next | S | Read |
| Profiles are all named "Current displays" | Name them after the monitors | S | Read |
| Screen readers get almost nothing: two labels in the whole plugin | Label tiles, buttons and countdown | M | Searched |
| Logs are erased at every restart, so failures cannot be investigated | Keep a small private history on disk | S | Read |

## Do less

- **One restore path** instead of three (automatic, old `restore` command, manual).
- **One Undo** with one rule, instead of the notification and panel versions.
- **One yes-or-no "may I restore?" decision** instead of overlapping busy, dirty and generation flags. Item 11 is what that overlap costs.
- **Leave the HTML prototypes out** of the released plugin.
- **Add no features** until items 1 to 4 are done.

## Suggested order

1. **Safety:** 1 to 4, plus 11 and 12.
2. **Trust:** 5 to 10, with "one restore path".
3. **Finish:** polish, starting with CPU use and error wording.
4. Only then split the two large files.

## Not tested

Sleep and wake, a dock, a restart, three monitors, mouse dragging and screen readers were not tried on hardware. Do not release this version to the marketplace before items 1 to 4 are fixed.
