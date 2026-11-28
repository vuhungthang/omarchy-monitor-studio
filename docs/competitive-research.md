# Monitor Studio competitive research and roadmap

**November 2026 · Baseline: checkout at `0fe80be`**

> **Status:** Item 1 (explicit saved-profile switching) is implemented. See
> [saved-profile preview](profile-preview.md) for behavior, screenshots, and
> tests. Items 2 and 3 below remain roadmap work.

Build **Preview layout** for saved profiles first. A user should be able to switch between two layouts for the same desk, such as Work and Gaming, from the Omarchy bar. Close the existing hardware acceptance gaps before shipping, then make restore decisions and layout drift visible in Display Health.

## Comparable tools

| Tool | Documented capability | Implication for Monitor Studio |
| --- | --- | --- |
| nwg-displays | Graphical display setup and workspace-to-output assignments, with configuration saved to files. | Visual arrangement and workspace binding are baseline features we already cover. [Project README](https://github.com/nwg-piotr/nwg-displays/blob/master/README.md) |
| HyprDynamicMonitors | Event-driven switching by connected displays, power and lid state. Its TUI supports different profile modes for the same hardware. | Support deliberate switching between saved layouts first. Power and lid policies can follow demand and hardware evidence. [Project README](https://github.com/fiffeek/hyprdynamicmonitors/blob/main/README.md) · [TUI guide](https://hyprdynamicmonitors.filipmikina.com/docs/quickstart/tui/) |
| hyprmoncfg | Visual editor and automatic profile switcher with an explicit profile-apply command, safe revert, status, and per-output health. | Give users a direct way to apply a named profile and show the outcome of a restore decision. [Project README](https://github.com/crmne/hyprmoncfg/blob/main/README.md) · [Daemon guide](https://github.com/crmne/hyprmoncfg/blob/main/docs/_guide/daemon.md) |
| Panorama | Quickshell editor with timed preview, profiles, EDID capability reporting, and controls for HDR, VRR, ICC and external-monitor DDC/CI. | Closest comparator for integration and breadth. Use capability-aware controls when adding advanced settings and keep them behind the existing preview flow. [Project README](https://github.com/arashonfire/panorama) |
| omarchy-display-arrange | Omarchy Display panel extension with relative placement and a matching CLI. | A simple “Place left/right/above/below” action would help users who prefer discrete controls. Monitor Studio already has snapping and keyboard nudges. [Project README](https://github.com/xe-nvdk/omarchy-display-arrange) |

The earlier [adjacent-use-case report](../report-source.md) proposed profiles, identity-aware restore, topology presets, and diagnostics. The current checkout already covers those areas, along with Identify, workspace binding, and a 15-second confirmation watchdog. Profile management supports selection and duplication, but selection only records a preference. The next release can make those saved layouts actionable. [Current README](../README.md) · [Profile controls](../ProfileSection.qml)

## Implementation order

### 1. Ship explicit saved-profile switching

Add a **Preview layout** action next to compatible profiles. Show what will change across enabled outputs, mode, scale, orientation and workspace targets. Revalidate the selected profile against a fresh hardware snapshot, then send the plan through the existing serialized Apply/Keep/Revert transaction. Treat the currently applied layout and the profile preferred on reconnect as distinct states in the UI and data flow.

Start with exact, strongly identified connected sets. For a profile whose displays have moved ports, a later **Review display mapping** action can use Identify overlays and require confirmation before preview. Keep weak, ambiguous, or missing-output mappings out of the first version.

**Acceptance:** With two profiles for the same physical displays, preview either profile from the bar. Keep persists the confirmed result and workspace assignments. Revert and timeout restore the previous live layout and preserve the prior reconnect preference. A connection change between selection and preview invalidates the plan. Reapplying an already matching layout is a no-op.

**Release gate:** Run the existing acceptance matrix on physical hardware. Prioritize dock/undock with the bar closed, KVM identity changes, mixed-scale layouts, lid close/open, and a preview that loses its control screen. Verify notification Undo, watchdog timeout, and restoration of the anchor and workspace assignments. Omarchy’s closed re-enable placement issue provides a concrete regression scenario for external portrait displays. [Acceptance matrix](acceptance-matrix.md) · [Omarchy issue #15986](https://github.com/omacom/omarchy/issues/15986)

### 2. Explain restore decisions and layout drift

Extend Display Health with **Last restore** and **Saved vs. live**. Record the latest meaningful outcome with a bounded set of reason codes, such as already matching, skipped during editing, identity needs review, reverted, or failed. Show which output settings differ and link to the matching profile preview or existing safe repair where applicable. Report observed differences separately from any suspected cause, since the snapshot may not identify which process changed the settings.

**Acceptance:** A user can tell why a dock reconnect did not apply a saved layout and take a relevant action from the panel. The sanitized report retains its existing privacy boundary. Viewing either diagnostic performs no display mutation. [Current diagnostics](../StudioModel.js) · [hyprmoncfg daemon guide](https://github.com/crmne/hyprmoncfg/blob/main/docs/_guide/daemon.md)

### 3. Add relative placement, then evaluate VRR

Add **Place relative to…** to the full-screen editor if mixed-DPI or three-display desks expose friction with the current canvas. Reuse scaled and rotated geometry to align against a chosen neighbor, then stage the change for normal preview. Verify the layout with a portrait screen and an anchor that requires negative coordinates. [Omarchy relative-placement discussion](https://github.com/omacom/omarchy/discussions/8969)

After the profile and rollback flows pass hardware checks, consider opt-in per-output VRR as the first advanced control. Ship it only when the supported Hyprland versions can reliably read back and restore the setting on tested hardware. Defer HDR, ICC, custom timings, DDC/CI input switching, and power/lid automation until there is a use case and representative hardware to test. Keep the current plugin-managed persistence model. [Hyprland monitor rules](https://wiki.hypr.land/0.55.0/configuring/basics/monitors/) · [Panorama README](https://github.com/arashonfire/panorama)

## Evidence and scope

The ordering is a maintainer recommendation based on the checkout, primary project documentation, and a reproducible scenario described in an upstream issue. Competitor features were checked against their documentation. This research did not install or benchmark the tools or run physical display scenarios. The acceptance matrix records the project's existing automated evidence and pending physical tests.
