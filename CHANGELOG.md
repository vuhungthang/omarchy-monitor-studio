# Changelog

All notable user-visible changes to Monitor Studio will be documented here.

## [Unreleased]

## [1.2.0] - 2026-12-23

### Changed

- Simpler panel: presets and arrangement first, with **Swap sides** and
  **Preview layout** (was Apply); text size, workspaces, display settings,
  connected displays and health moved under **Advanced settings**.
- An exact, strongly identified profile is restored without the 15-second
  countdown, with an Undo notification. The preview is still used when the
  screens do not end up as saved.

### Fixed

- Undo of a restore stays undone, and repeated `hyprctl reload` pauses restore;
  `restore-off` and `restore-on` control it explicitly.
- A Keep that fails near the end of the countdown is reverted.
- A damaged profile file is preserved and the last good copy is used.
- An older Undo notification no longer overwrites a newer change.
- Keep no longer saves the old position when the layout shifts during the
  countdown, and reports an error when nothing could be saved.
- Keep errors are shown in the countdown window.
- The saved profile is restored again after a Hyprland config reload.
- A restore that arrives while the panel is briefly busy is retried.
- A Keep that fails for any reason leaves Revert and the countdown working.
- A Keep that fails puts the previous workspace assignments back.
- An imported profile is not restored automatically until you preview and keep
  it.
- The full-screen editor names the selected display instead of showing
  "undefined", and its button reads **Preview layout** like the panel's.

## [1.1.0] - 2026-11-28

### Added

- Keyboard **Switch profile** picker with exact-match filtering, active-profile
  highlight, per-profile change summary, arrow/Enter/Escape navigation, and an
  `omarchy.monitor profilePicker` IPC command.
- Edge and center snapping with live alignment guides in the compact
  and full-screen arrangement editors, a visible Snap toggle, and `S` shortcut.
  Arrow-key nudging remains precise and unsnapped.
- Single-entry **Undo last layout** covering manual topology changes, presets,
  profile switches, automatic preview Keep, and workspace-only saves. Revert and
  timeout preserve the entry; a successful Undo consumes it; connected-set and
  topology checks reject stale entries. `undoLast` is also available over IPC.
- Bounded **Recent events** journal and Display Health view for settled display
  changes, profile match outcomes, preview keeps/reverts/timeouts/cancellations,
  and lid decisions. Sanitized reports include event types and codes only.
- Portable profile **Export/Import** with a versioned envelope, optional display
  identity evidence, whole-file validation, fresh local IDs, collision-safe
  names, connector-set mapping, and clipboard transfer.
- Opt-in **Lid-aware dock profiles** bound to the trusted connected set, with
  lid/hotplug coalescing, per-lid generation fencing, and a closed-lid
  external-output requirement.
- Optional per-display **VRR policy** carried through staging, topology payloads,
  profile storage, preview rollback and change summaries, exposed only where
  Hyprland reports VRR state.
- Saved-profile **Preview layout**: a per-profile change summary and explicit
  preview through the existing Keep/Revert transaction. Keep updates the
  selected profile and reconnect preference; Revert and timeout restore the
  previous live layout without changing that preference. Only exact, strongly
  identified connected sets are eligible; an already matching layout is a no-op.
- Exact trusted connected-set restore after settled hotplug and startup through
  the normal 15-second preview/watchdog, with per-generation loop suppression
  and cross-panel editing guards. Connector-only legacy matches are excluded.
- Separate actionable Undo/Open restore notifications using the installed Omarchy
  single-click argv API. Neither action silently confirms a preview.
- Read-only Display Health, allowlisted sanitized clipboard reports, and explicit
  side-by-side repair through the existing confirmation transaction.
- New connected-set Extend/Mirror/manual recommendations based only on advertised
  modes, conservative refresh selection and valid existing scale/rotation.
- Fake-compositor and pure/QML-control-flow regression coverage for these paths.

- Public release documentation, security boundary, and aggregate verification.
- Per-display rotation controls for landscape, portrait, and inverted orientations.
- Per-display refresh-rate selection, filtered to modes supported at the chosen resolution.
- Coalesced display hot-plug refreshes with automatic cancellation and safe
  recovery when hardware changes during a layout confirmation.
- Identity-aware connected-set profiles: exact sets restore automatically,
  moved monitors require confirmation, and confirmed moves can update or fork
  a profile explicitly.
- Profile management for naming, selecting, duplicating, and confirmed deletion,
  with plain-language exact, moved, weak, ambiguous, and new-set guidance.
- Persistent anchor-display selection with signed, anchor-relative profile
  coordinates that remain independent of transient keyboard or pointer focus.
- Keyboard-accessible display identification overlays, an immediate read-only
  Refresh action, and explicit active, disabled, and transitioning status.
- Internal only, External only, and Extend presets using the same guarded
  preview transaction, with remembered per-profile topology variants.
- Duplicate mode with advertised-mode validation, an up-front compatibility
  summary, and exact rollback to the previous extended or mirrored grouping.
- Connector transport and structured constraint explanations, including saved
  compositor adjustments, plus an independent emergency-revert IPC command.

### Fixed

- Avoid an undefined boolean binding for the new-display-set recommendation
  before the first hardware snapshot arrives.
- Normalize Hyprland's numeric mirror-source IDs before they reach the panel,
  so Duplicate can reliably return to Extend, Internal only, or External only.
- Preserve each display's current advertised mode for mixed-aspect Duplicate,
  and warn that Hyprland's mirror path may stretch or crop the image.
- Show profile update and save-as-new actions directly in the display
  confirmation overlay when known monitors move connectors, and explain when
  uncertain matches must be identified instead of silently disabling Keep.
- Keep the 15-second display confirmation and applied geometry visible when a
  display change recreates the shell's per-screen monitor panel.
- Clear Duplicate mirroring when switching to Extend, Internal only, or
  External only, including recovery from previously saved mirrored variants.
- Recover pending confirmations as soon as a replacement bar widget loads,
  queue state refreshes instead of dropping them while a read is in flight, and
  avoid a full Hyprland reload when keeping a display layout.
- Register the custom monitor IPC handler on one deterministic screen instance,
  avoiding duplicate-handler races when per-screen bar widgets are rebuilt.

### Security

- Render monitor-provided make, model, description, and connector labels as
  plain text, and exclude them from tooltips that use automatic text parsing.
- Reject symbolic links and foreign-owned runtime paths, and enforce private
  permissions before creating display transaction or restore-lock files.

## [1.0.0] - 2026-08-23

### Added

- Responsive drag-and-drop monitor arrangement with a full-screen editor.
- Friendly monitor labels and recommended per-display resolutions.
- Per-display resolution and scale previews with a 15-second safety rollback.
- Workspace-to-monitor assignment for workspaces 1–10.
- Self-contained persistence that does not edit Hyprland user configuration.
