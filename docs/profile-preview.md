# Saved-profile preview

Monitor Studio can now switch between saved display layouts from the Profiles
section. Selecting a profile's monitor icon shows what will change; **Preview on
screen** passes the saved topology through the existing 15-second Keep/Revert
transaction.

## Behavior

- Only an **exact, strongly identified** connected set can preview. Moved, weak,
  ambiguous, connector-only legacy, and different connected sets are disabled
  with the reason in the tooltip.
- The summary lists changes to enabled/disabled outputs, mode, scale, rotation,
  position, and workspace targets before anything is applied.
- **Keep** updates the selected profile, persists the re-enumerated result, and
  makes it the reconnect preference. **Revert** and the watchdog restore the
  previous live layout and leave the previous preference untouched.
- Re-previewing a layout that already matches is a no-op: the preference is
  recorded and the compositor is not touched.
- A display change between selection and preview invalidates the plan through
  the existing hardware-generation check.

## Evidence

These screenshots were taken with version 1.1.0, so the panel around the
profile list looks different now.

The screenshots come from a live Hyprland session with two profiles for the
same panel: **Work** (1920×1200) and **Focus** (1920×1080).

### 1. Review the change summary

![Profiles showing that Focus changes mode from 1920×1200 to 1920×1080](proofs/profile-preview-summary.png)

### 2. Confirm through the existing transaction

![Keep these display settings overlay with Revert and Keep](proofs/profile-preview-confirmation.png)

### 3. Keep updates the selected profile

![Focus row selected after Keep, with the live display at 1920×1080](proofs/profile-preview-kept.png)

Backend verification after the Keep shown above:

```text
activeProfileId = focus
focus.updatedAt  = 2026-11-28T05:50:50Z
focus.mode       = 1920x1080@60.003
pending          = {}   (transaction completed)
```

The watchdog path was also observed: a preview left untouched for 15 seconds
reverted the display to 1920×1200 and removed the pending transaction.

## Automated coverage

```bash
bash tests/profile-preview.test.sh
node tests/layout-model.test.js
node tests/profile-matching.test.js
PATH="/usr/lib/qt6/bin:$PATH" bash scripts/verify-release
```

`tests/profile-preview.test.sh` uses the fake compositor to prove that:

- a saved profile creates a `topology` transaction carrying `profile-id`;
- Keep with `update-profile` updates the selected profile and preference;
- a matching profile is a no-op that emits no compositor call;
- a different connected set and a connector-only legacy profile are refused.

Physical acceptance still covers dock/undock, KVM identity changes, mixed-scale
desktops, lid events, and losing the control screen during a preview. See
[the acceptance matrix](acceptance-matrix.md).
