# Monitor Studio

Monitor Studio is an Omarchy Quattro bar plugin for arranging displays without
editing monitor coordinates by hand. Select a display in the visual layout to
change its resolution, refresh rate, rotation, or scale, drag displays to match
the physical desk, and assign numbered workspaces to a monitor.

The plugin is derived from Omarchy's built-in `omarchy.monitor` panel and keeps
its brightness, text-size, mirroring, and display-toggle controls.

## Preview

### Bar panel

| Main view | Profiles |
| --- | --- |
| ![Monitor Studio bar overview with mocked monitor names](preview-bar.png) | ![Monitor Studio profile management](preview-bar-profiles.png) |
| Workspace assignment (Advanced) | Display settings (Advanced) |
| ![Monitor Studio workspace assignment](preview-bar-workspaces.png) | ![Monitor Studio resolution, rotation, refresh rate, and scale settings](preview-bar-display-settings.png) |
| Connected displays (Advanced) | |
| ![Monitor Studio identify, refresh, and display controls](preview-bar-connected-displays.png) | |

### Full-screen arrangement

![Monitor Studio full-screen arrangement with mocked monitor names](preview-arrangement.png)

### Saved-profile preview

See [saved-profile preview](docs/profile-preview.md) for the confirmation and
Keep evidence.

## Features

- Responsive drag-and-drop arrangement for one, two, three, or many displays
- Full-screen arrangement editor for large and mixed-DPI layouts
- Friendly display names from monitor make/model information
- Per-display resolution, refresh-rate, rotation, and scale controls with
  EDID-based recommendations and refresh rates filtered for the selected
  resolution
- Workspace 1–10 assignment, with workspace 10 displayed as `0`
- A 15-second Preview/Keep/Revert step before display changes are saved
- Identity-aware connected-set profiles with explicit match confidence
- Saved-profile switching with a change summary and the same 15-second
  Keep/Revert preview
- Edge and center snapping with live alignment guides in both editors
- Keyboard profile switcher: arrows choose, Enter previews, Escape closes
- One-entry Undo for the last confirmed layout or workspace save
- Portable profile export/import, identity remapping, and clipboard transfer
- Bounded recent display-event history with sanitized reporting
- Opt-in lid-aware dock profiles with a closed-lid external-output guard
- Optional per-display VRR policy where Hyprland reports VRR state
- Persistent anchor displays and signed coordinates
- Identify overlays, read-only Refresh, and transitional/disabled status
- A simple first view: Extend, Duplicate, External only and Laptop only, the
  arrangement with **Swap sides** and **Preview layout**, and everything else
  under **Advanced settings**
- Internal only, External only, Extend, and compatibility-checked Duplicate
  presets with remembered variants
- Automatic restore on hotplug, startup and config reload, only for exact, strongly identified connected sets
- Restore notifications with Undo
- Read-only Display Health diagnostics, sanitized report copy, and guarded repair previews
- New-set recommendations: Extend, Mirror, or Arrange manually

## Next-release assistance and safety

**Automatic restore** waits for a quiet connection window and rechecks the
connected-set generation in the backend. The single IPC-owning panel also polls
every five seconds while closed to discover events not represented by the
Quickshell screen list (including disabled outputs). Only exact matches with
strong identity evidence qualify; moved, weak, ambiguous, connector-only legacy
and unknown sets never auto-apply. An already matching topology is a no-op.

A qualifying profile applies without a countdown and the notification offers
Undo. The saved profile is not rewritten. If the screens do not end up as
saved, the 15-second preview and watchdog are used instead, with Undo and Open
notifications. An attempted or skipped generation is fenced in private runtime
state, so Undo, timeout and widget recreation do not cause restore loops; a
config reload re-arms it. A genuinely
observed different set re-arms restoration. Editing, dragging, pending
transactions, Display Health, and explicit read-only refresh suppress that
observation rather than retrying after the user finishes editing. Edit guards
are shared between per-screen instances in the shell engine.

The installed Omarchy notification API (`omarchy notification send --exec`)
supports **one click action per notification**, not two labeled action buttons.
Monitor Studio therefore sends two short-lived entries: **Undo** (bound to the
specific preview ID) and **Open** (opens the panel). Opening, dismissing, missing
or silencing either entry never confirms the preview. A stale Undo in notification
history cannot revert a later transaction. The overlay/watchdog remain the safety
path if notifications are unavailable.

**Display Health** is a read-only snapshot check for unsupported/missing advertised
modes, scale geometry, overlaps, disabled displays, broken mirror sources, profile
identity uncertainty and unavailable workspace targets. Disabled displays can be
intentional; these are review findings, not proof of broken hardware. **Copy
sanitized report** uses `wl-copy` and a numeric allowlist: it excludes display
names, serial/EDID identity, profile IDs/names, filesystem paths and raw errors.
Review even sanitized reports before sharing. It does not probe link bandwidth,
read kernel logs, benchmark the GPU or guarantee that a cable is healthy.

**Preview safe repair** explicitly enables all connected displays side by side,
clears mirroring, uses advertised modes and remaps unavailable workspace targets
to the anchor. It never rewrites user configuration, identifies ambiguous
hardware, or silently saves changes. The normal backend validation and
Keep/Revert transaction can reject a repair; missing mode data disables it.

For a **new connected set**, choose **Recommended Extend**, **Mirror**, or
**Arrange manually**. Extend chooses the first advertised resolution with the
offered refresh nearest 60 Hz, retains valid scale/rotation and enables all
outputs. Mirror requires a mode advertised by every output, uses scale 1 and
landscape, and can stretch unlike aspect ratios. No PPI, projector, cable or
device-class heuristics are used. These recommendations do not replace saved
profile variants and apply only after an explicit click and Keep. Arrange manually
dismisses the suggestion for this panel instance/set and opens the existing editor
(or connected-display controls when fewer than two outputs are enabled).

Limits: physical docking, mixed-GPU and notification interaction still require
hardware acceptance testing; a disconnect/reconnect entirely between observations
cannot re-arm the generation fence. Legacy `restore` remains a compatibility CLI
for older callers; the panel now exclusively uses guarded `auto-restore`.

## Install

The public repository must exist before this command will work:

```bash
omarchy plugin add https://github.com/vuhungthang/omarchy-monitor-studio.git --enable
```

Omarchy installs third-party plugins disabled unless `--enable` is provided.
Review the repository before enabling it: shell plugins run unsandboxed with
your user permissions.

Because this plugin declares `omarchy.clonedFrom: "omarchy.monitor"`, enabling
it replaces the built-in monitor widget. Removing it restores the built-in
source and bar placement.

## Use

1. Open the display icon in the Omarchy bar.
2. Use **Identify** when connector labels are unclear, and **Refresh** after a
   dock, KVM, wireless, or virtual display changes.
3. Choose **Extend**, **Duplicate**, **External only** or **Laptop only**, or
   drag the screens (or use **Swap sides**) to match your desk. Resolution,
   scale, rotation, workspaces, text size, connected displays and Display Health
   are under **Advanced settings**.
4. Review the compatibility summary before duplicating unlike panels.
5. Select **Preview layout** to try staged changes. Presets preview immediately.
6. To switch between saved setups such as Work and Gaming, open **Profiles**,
   select the monitor icon on a compatible profile, review the listed changes,
   then choose **Preview on screen**. **Keep** updates that profile and makes it
   the reconnect preference; **Revert** or the timer restores the previous live
   layout and leaves the previous preference alone.
7. Select **Keep** within 15 seconds. Select **Revert** or wait for the timer
   to restore the previous live layout. Closing the compact panel does not
   confirm or cancel the transaction; its overlay and watchdog remain active.
8. Use **Switch profile…** for a keyboard-only exact-match picker. Up/Down move,
   Enter previews the highlighted profile, and Escape closes. The same action is
   available over IPC (see below).
9. Use **Undo last layout** to preview the topology or workspace assignments
   from before the last Keep. Revert and timeout keep the entry; keeping the
   Undo consumes it. A changed connected set or an intervening layout edit makes
   the entry stale instead of applying unrelated state.
10. In the arrangement editor, edge and center guides appear while dragging.
    **S** toggles snapping; arrow keys still nudge precisely. The toggle is on
    by default in fresh panel instances.
11. In **Profiles**, copy a profile to the clipboard with **Export**, or use the
    identity toggle first for same-hardware backups. **Import from clipboard**
    validates the complete file before saving, assigns fresh local IDs and
    de-duplicates names. An imported profile is never restored automatically
    until you preview it and **Keep** it. Imported profiles that omit identity evidence show a
    **Map** action when their connector set matches; mapping never applies a
    layout or changes the reconnect preference.
12. **Display Health → Recent events** lists settled connection changes, profile
    match outcomes, preview keeps/reverts/timeouts, and lid-rule decisions.
    Routine polling is not recorded. The sanitized report includes only event
    types and codes, never detail text.
13. Optional **Lid-aware dock profiles** bind one open and one closed profile to
    the current connected set. Closed-lid rules require a readable lid switch and
    at least one enabled external output; otherwise the rule is skipped.
14. Per-display **Variable refresh rate** appears only when Hyprland reports VRR
    state for the output. Hyprland does not expose the per-output policy in JSON,
    so Monitor Studio carries the active profile's saved policy as its best
    available readback; **Global (follow compositor)** avoids overriding an
    external policy.

If a preview makes the panel unreachable, invoke the independent shell IPC
from a terminal or launcher:

```bash
omarchy shell omarchy.monitor revert
```

For a keyboard escape hatch, add this binding yourself to your Hyprland user
configuration (Monitor Studio does not install or edit key bindings):

```text
bindd = SUPER SHIFT, BackSpace, Emergency display revert, exec, omarchy shell omarchy.monitor revert
```

The panel IPC also exposes:

```bash
omarchy shell omarchy.monitor profilePicker   # open the exact-match switcher
omarchy shell omarchy.monitor undoLast        # preview the entry, if available
```

Workspace-only changes are saved immediately when you select **Preview layout**. Arrangement, mode, rotation, scale, anchor, enable/disable, and
topology-preset changes use the confirmation timer.

## Profiles and matching

The schema-v2 store keeps a separate topology for each connected display set,
including identity evidence, modes, arrangement, workspaces, anchor, and
confirmed preset variants. Exact matches may restore automatically. A known
monitor that moved connectors must be explicitly updated or saved as a new
profile. Weak or ambiguous matches never overwrite a profile; use **Identify**
and verify connector assignments first.

Naming, selecting, and duplicating profiles do not apply a topology. **Preview
layout** on a profile applies its saved monitors, modes, scale, rotation,
position, and workspace targets through the normal Keep/Revert transaction. The
first release requires an exact, strongly identified connected set; moved, weak,
ambiguous, connector-only legacy, and unknown sets stay disabled with the reason
shown in the tooltip. The summary lists what will change before anything is
applied. Re-previewing an already matching layout records the preference without
touching the compositor. Deleting a profile requires confirmation and does not
alter the live desktop. See [saved-profile preview](docs/profile-preview.md) for
screenshots and the verification steps.

## Persistence and recovery

Kept monitor and workspace settings are stored as validated JSON at:

```text
~/.local/state/omarchy/monitor-studio/profiles.json
```

The plugin reapplies the active profile when its widget loads only after an
exact, strongly identified connected-set match, and again after a hotplug or
config reload. Such a restore skips the countdown and sends a notification with
**Undo**; the countdown is used if the screens do not end up as saved. It does not edit `~/.config/hypr/monitors.lua` or
replace unrelated monitor rules. The single-entry Undo, opt-in lid rules and
bounded event journal live beside the profile store:

```text
~/.local/state/omarchy/monitor-studio/undo.json
~/.local/state/omarchy/monitor-studio/lid-rules.json
$XDG_RUNTIME_DIR/omarchy-monitor-studio/events.json
```

The event journal is private runtime state and is cleared on logout. The
previous profile file is kept as `profiles.json.bak`; a damaged file is set
aside, the last good copy is used, and you are notified. Undo and
lid rules are private user state; removing them only discards recovery history
or the opt-in lid automation. During Keep, the confirmed state is
re-enumerated and repaired through the runtime monitor transaction without a
full Hyprland reload. Workspace-only saves may reload Hyprland to clear
superseded runtime workspace rules; no permanent loader is added to the
Hyprland configuration.

Older schema-v1 state at
`~/.local/state/omarchy/monitor-studio/layout.json` is retained as a backup and
imported only when its connector set exactly matches. Migration is atomic and
idempotent; the legacy backup is removed only after the first successful
schema-v2 Keep.

If a saved layout causes trouble, turn automatic restore off, then reload
Hyprland:

```bash
bash ~/.config/omarchy/plugins/io.github.vuhungthang.monitor-studio/apply-layout.sh restore-off
hyprctl reload
```

Restore stays off until you keep a layout or run `apply-layout.sh restore-on`.
Running `hyprctl reload` twice within a minute also pauses it, as do Undo and an
unconfirmed restore, until a display is reconnected.

To discard only Monitor Studio's saved profiles, remove `profiles.json`, then
run `hyprctl reload`. Your own `monitors.lua` remains the fallback. Before the
first confirmed migration, preserve `layout.json` as the recovery copy.

## Troubleshooting

- **A display is missing:** select **Refresh** after the connection settles.
  Check the cable, dock/KVM, and `hyprctl monitors all -j` if it remains absent.
- **A profile is moved, weak, or ambiguous:** use **Identify**. Update or fork a
  moved profile deliberately; uncertain profiles cannot be kept automatically.
- **A mode or Duplicate is unavailable:** choose a mode advertised by the
  affected display. Lower resolution or refresh rate may avoid link/GPU limits.
  Duplicate uses a shared advertised mode for matching panels. For mixed-aspect
  panels it preserves each display's current advertised mode and warns that
  Hyprland may stretch or crop the mirrored image.
- **The compositor adjusted a result:** Monitor Studio saves the re-enumerated
  result and explains which mode, position, scale, or mirror grouping changed.
- **The panel became unreachable:** use emergency IPC or wait for the detached
  watchdog. `hyprctl reload` remains the final fallback.

## Remove

```bash
omarchy plugin remove io.github.vuhungthang.monitor-studio
hyprctl reload
```

Removal does not delete saved profiles. Delete
`~/.local/state/omarchy/monitor-studio/profiles.json` if you do not want to keep
them for a future installation; a pre-confirmation `layout.json` may also exist
as the schema-v1 recovery backup.

## Migrating from the development clone

Early development builds wrote
`~/.config/hypr/monitor-layout.generated.lua` and required a loader block in
`~/.config/hypr/monitors.lua`. The public plugin does not use either one.
After confirming the public plugin restores its own saved state, remove that
old generated file and its clearly labelled loader block manually. Preserve
all other content in `monitors.lua`.

## Dependencies

Required dependencies are provided by a normal Omarchy Quattro installation:

- Bash, `jq`, GNU coreutils, and util-linux (`setsid`)
- Hyprland's `hyprctl`
- Omarchy display helpers for brightness, scaling, and text size
- Quickshell and the Omarchy shell QML modules

`edid-decode` is optional. When available, it provides the monitor's native
resolution recommendation; otherwise the highest advertised mode is used.

## Verify a checkout

```bash
./scripts/verify-release
```

The command validates the manifest, shell scripts, QML, package structure,
layout transaction behavior, EDID cache behavior, and layout model logic. The
14-scenario evidence map and manual-hardware boundary are recorded in
[docs/acceptance-matrix.md](docs/acceptance-matrix.md).

## Security

Monitor Studio launches local system commands and changes the live Hyprland
display configuration. It performs no network downloads and does not use
`sudo` or `pkexec`. Monitor names and JSON payloads are validated before they
are translated into Hyprland Lua statements. EDID make, model, description,
serial, and connector text is treated as untrusted and rendered as plain text;
profile state stays in the local user state directory. See [SECURITY.md](SECURITY.md) and
[docs/security-and-operations.md](docs/security-and-operations.md) for the
complete boundary and recovery model.

## License and attribution

Monitor Studio is available under the MIT License. It is derived from the
Omarchy monitor plugin; the upstream copyright notice is retained in
[LICENSE](LICENSE), with derivative details in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
