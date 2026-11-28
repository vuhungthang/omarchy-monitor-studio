# Changelog

All notable user-visible changes to Monitor Studio will be documented here.

## [Unreleased]

### Added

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

## [1.0.0] - Unreleased

### Added

- Responsive drag-and-drop monitor arrangement with a full-screen editor.
- Friendly monitor labels and recommended per-display resolutions.
- Per-display resolution and scale previews with a 15-second safety rollback.
- Workspace-to-monitor assignment for workspaces 1–10.
- Self-contained persistence that does not edit Hyprland user configuration.
