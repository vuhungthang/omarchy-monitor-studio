# Acceptance Matrix

Validated on 2026-08-24 against Hyprland 0.56.2. The aggregate command is
`./scripts/verify-release`; every automated evidence item below is part of that
gate. Fixture and fake-compositor checks are intentionally used for disruptive
failure cases so release verification does not alter the live desktop.

## Windows-like acceptance scenarios

| # | Scenario | Evidence | Result |
|---:|---|---|---|
| 1 | Never-seen monitor gets a safe layout without disturbing other profiles | `tests/profile-store.test.sh`, `tests/profile-management.test.sh`, preset fallback tests in `tests/topology-model.test.js` | Pass (automated) |
| 2 | Known monitor on the same connector restores exact topology and enabled state | v2 exact restore in `tests/profile-store.test.sh` and full topology round-trip in `tests/apply-layout.test.sh` | Pass (automated) |
| 3 | Strongly identified monitor moved to another connector is revalidated and confirmed | moved-match, fork, and update cases in `tests/profile-store.test.sh` and `tests/profile-matching.test.js` | Pass (automated) |
| 4 | Identical serial-less monitors never silently swap | ambiguous tie cases in `tests/profile-matching.test.js`; Keep guard and Identify UI lint/static audit | Pass (automated) |
| 5 | Unplug during preview cancels safely and retains a usable display | stale hot-plug recovery cases in `tests/apply-layout.test.sh` | Pass (automated fake compositor) |
| 6 | Two dock events 500 ms apart are coalesced | deterministic quiet-window sequence in `tests/display-events.test.js` | Pass (automated clock) |
| 7 | Runtime link/GPU resource conflict is actionable | forced compositor rejection in `tests/apply-layout.test.sh` plus reason-code checks in `tests/topology-model.test.js` | Pass (automated fake compositor) |
| 8 | Unlike clone targets use a disclosed common mode | common-mode table and rejection tests in `tests/topology-model.test.js`; mirror apply/revert in `tests/apply-layout.test.sh` | Pass (automated) |
| 9 | Rotated mixed-DPI scale changes preserve logical geometry | rotated logical-size, seam, and settings tests in `tests/topology-model.test.js` and `tests/layout-model.test.js` | Pass (automated) |
| 10 | Rightmost anchor preserves negative left/top coordinates | anchor/focus tests in `tests/topology-model.test.js` and persisted signed coordinates in `tests/profile-store.test.sh` | Pass (automated) |
| 11 | Rejected or timed-out risky modes restore exact prior topology | bad-mode, Revert, watchdog, and mirrored-group rollback cases in `tests/apply-layout.test.sh` | Pass (automated fake compositor) |
| 12 | Wireless/virtual target appears only after driver enumeration | unknown `Virtual-1` enumeration in `tests/monitor-snapshot.test.sh`; arrangement consumes only enumerated records | Pass (automated fixture) |
| 13 | Brief EDID/KVM identity loss never deletes or overwrites a saved profile | observation-only mismatch and retained migration/profile state in `tests/profile-store.test.sh`; weak/ambiguous matcher cases | Pass (automated) |
| 14 | Connector changes during Apply/Keep abort stale assumptions | hardware-generation rejection and stale-cancel tests in `tests/apply-layout.test.sh` | Pass (automated fake compositor) |

## Next-release assistance (automated, not hardware certification)

| Scenario | Evidence | Result |
|---|---|---|
| Settled hotplug/startup only, owner dispatch, busy/dirty/pending suppression and no repeat | Real QML snapshot handler executed in `tests/next-release.test.js`; event clock tests | Pass (automated seams) |
| Exact trusted restore preview, Undo fence, reconnect re-arm, moved/weak/legacy exclusion, unchanged store | `tests/auto-restore.test.sh` with stateful fake compositor | Pass (automated) |
| Manual preview serialized with auto restore | Shared-lock timeout regression in `tests/auto-restore.test.sh` | Pass (automated) |
| Undo/Open notifications preserve argv and never confirm | Fake `omarchy` argv capture; stale transaction-specific Undo test | Pass (automated API boundary only) |
| Health diagnostics and report contain no identity/path text | `tests/studio-model.test.js` including hostile strings | Pass (automated) |
| Supported-mode Extend/Mirror plans and unavailable-mode rejection | `tests/studio-model.test.js`; existing backend preview/revert tests | Pass (automated) |
| Health repair and recommendations use the real preview UI path | QML wiring tests and `qmllint` | Pass (static integration; live interaction pending) |
| Saved-profile change summary lists mode, scale, rotation, position and workspace differences | `tests/layout-model.test.js` including QML array-like payloads; `qmllint` | Pass (automated; live UI smoke-tested) |
| Saved-profile preview requires an exact trusted set, creates a topology transaction, and carries the selected profile ID through recovery | `tests/profile-preview.test.sh` with stateful fake compositor; `tests/profile-matching.test.js` per-profile statuses | Pass (automated fake compositor) |
| Keep updates the selected profile and preference; matching layout is a no-op; different or legacy sets are refused | `tests/profile-preview.test.sh`; live two-profile Preview/Keep smoke test | Pass (automated and live smoke, not full hardware certification) |
| Keyboard picker lists only exact, strongly identified profiles and previews with the normal transaction | `tests/switch-features.test.js`; `tests/profile-preview.test.sh`; QML wiring | Pass (automated seams) |
| Edge/center guides and snap bypass preserve precise keyboard nudges | `tests/layout-model.test.js`, `tests/switch-features.test.js` | Pass (automated) |
| Undo previews the previous topology/workspaces, survives Revert and timeout, is consumed by Keep, and rejects stale state | `tests/undo-last.test.sh` with stateful fake compositor | Pass (automated fake compositor) |
| Bounded event journal records settled outcomes, rejects unknown types, and recovers from corruption | `tests/undo-last.test.sh`, `tests/event-journal.test.sh`; sanitized-report tests | Pass (automated) |
| Export/import validates whole files, allocates fresh IDs, de-duplicates names, and maps identities without applying | `tests/profile-transfer.test.sh` | Pass (automated) |
| Lid rule chooses open/closed profiles per trusted set, respects the per-lid fence, and refuses a closed lid without external output | `tests/lid-vrr.test.sh` with injected lid state | Pass (automated fake compositor) |
| Per-display VRR is validated, applied and restored through preview/revert; old profiles omit the policy | `tests/lid-vrr.test.sh`, `tests/switch-features.test.js` | Pass (automated fake compositor; physical VRR readback pending) |

### Required manual checks before release

- Dock/undock with the panel closed, KVM identity churn, disabled-output return,
  rapid bursts and multi-GPU systems. Verify one preview, not a restore loop.
- Edit on a non-IPC-owner screen while docking; ensure no automatic mutation.
- Test actual Omarchy notification Undo, Open, dismissal, DND, shell recreation
  and stale history entries. Two entries are intentional: the installed API has
  one persisted click action per notification, no two-button action API.
- Let an automatic preview expire; verify watchdog rollback without Keep, then
  explicitly Keep another preview and check saved workspaces and anchor.
- Review Display Health, copy with/without `wl-copy`, inspect the copied report,
  and exercise safe repair/revert on overlapping, disabled and mirrored layouts.
- On a genuinely new set, exercise Extend, common-mode Mirror and manual setup;
  check mixed scale/rotation, unlike aspect ratios and missing advertised modes.
- With two saved profiles for the same physical displays, preview each from the
  bar. Keep one, verify the profile and reconnect preference update; leave the
  other to timeout and verify the prior layout and preference survive. Repeat
  after a dock/undock and with an identical serial-less monitor pair.
- Visually verify compact/full-screen layout, scrolling and keyboard focus.
- Exercise the profile picker with no matches, one match, the active profile, a
  disconnect while open, and staged edits. Confirm Escape never applies.
- Drag mixed-scale and portrait displays until edge/center guides appear; verify
  `S` bypass and arrow-key nudges. Confirm the dropped position equals the
  previewed position.
- Keep a layout, then Undo it; leave another Undo preview to time out and verify
  the entry survives. Change the connected set or a display manually and verify
  the entry becomes stale instead of applying.
- Export with and without identity, import on the same and a different connector
  set, and map only when the connector set matches. Verify a corrupt file saves
  nothing.
- With a real lid switch, test dock/undock closed-lid, suspend/resume, unknown
  lid state, and a reverted lid preview staying dismissed until a real change.
- On VRR-capable and non-capable outputs, verify that the control is hidden when
  Hyprland reports no VRR state. Check that Off/On/Fullscreen/Global applies,
  Revert restores the prior profile policy, and a rejected setting rolls back.
  Per-output policy readback is limited to the active profile's saved value
  because Hyprland exposes current VRR state, not policy, in monitor JSON.

No full hardware acceptance was performed for this implementation. A live
two-profile Preview/Keep smoke test was run on one internal display and the
original layout/profile store were restored afterward. Dock/undock, KVM,
mixed-scale, lid, projector and pointer-seam scenarios still require manual
verification on representative hardware.

## Validation scope

Automated validation passed using sanitized monitor fixtures. Physical
hot-plug, dock, projector, pointer-seam, and live-preview scenarios still
require manual verification on representative hardware.
