const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const Model = require('../Model.js');
const Topology = require('../TopologyModel.js');

const context = {};
vm.runInNewContext(
  fs.readFileSync(require('node:path').join(__dirname, '../StudioModel.js'), 'utf8'),
  context);

// --- Keyboard profile switcher ------------------------------------------------

const profiles = [
  { id: 'moved', name: 'Moved', previewStatus: { status: 'moved' } },
  { id: 'work', name: 'Work', previewStatus: { status: 'exact', legacyConnectorOnly: false } },
  { id: 'legacy', name: 'Legacy', previewStatus: { status: 'exact', legacyConnectorOnly: true } },
  { id: 'home', name: 'Home', previewStatus: { status: 'exact', legacyConnectorOnly: false } }
]
const picker = Model.profilePickerEntries(profiles, 'home')
assert.deepEqual(picker.map(entry => entry.id), ['home', 'work'])
assert.equal(picker[0].active, true)
assert.equal(Model.movePickerIndex(0, 2, 1), 1)
assert.equal(Model.movePickerIndex(1, 2, 1), 0)
assert.equal(Model.movePickerIndex(0, 0, 1), -1)

// --- Snapping and guides ------------------------------------------------------

const anchor = { name: 'a', logicalX: 0, logicalY: 0, logicalWidth: 1920, logicalHeight: 1080 }
const centered = { name: 'b', logicalX: 5000, logicalY: 90, logicalWidth: 800, logicalHeight: 900 }
const centerSnap = Model.snapDisplayPosition(centered, [anchor], 30)
assert.equal(centerSnap.y, 90) // center alignment at y = (1080 - 900) / 2
assert.equal(centerSnap.x, 5000) // no x edge or center within capture distance

const edgeNearCenter = { name: 'b', logicalX: 1912, logicalY: 7, logicalWidth: 1440, logicalHeight: 900 }
assert.deepEqual(Model.snapDisplayPosition(edgeNearCenter, [anchor], 12), { x: 1920, y: 0 })

const guides = Model.displaySnapGuides(centered, [anchor], 30)
assert.deepEqual(guides.vertical, [])
assert.deepEqual(guides.horizontal, [540])

// --- VRR ----------------------------------------------------------------------

const displays = [{
  name: 'DP-1', enabled: true, x: 0, y: 0, width: 1920, height: 1080,
  refreshRate: 60, scale: 1, transform: 0, vrr: 0, vrrSupported: true,
  availableModes: ['1920x1080@60Hz', '1920x1080@120Hz']
}]
const staged = Model.stageDisplaySettings(displays, {}, 'DP-1', { vrr: 2 })
assert.deepEqual(staged, { 'DP-1': { vrr: 2 } })
const payload = Topology.buildTopologyPayload(Model.displaysWithSettings(displays, staged), staged)
assert.equal(payload[0].vrr, 2)
assert.equal(Model.cleanVrr(9), null)
assert.equal(Model.cleanVrr(-1), -1)
assert.equal(Model.vrrLabel(-1), 'global')
assert.equal(Model.vrrLabel(3), 'fullscreen game/video')
const summary = Model.profileChangeSummary(
  { topology: { monitors: payload } }, displays, {})
assert.equal(summary.changed, true)
assert.match(summary.changes[0].changes.join(' '), /VRR fullscreen only \(was off\)/)
const duplicate = Topology.prepareDuplicatePreview(
  [displays[0], { ...displays[0], name: 'eDP-1', x: 1920, vrr: 1 }], {}, 'DP-1')
assert.equal(duplicate.proposed[0].vrr, 0)
assert.equal(duplicate.proposed[1].vrr, 1)

// --- Event history ------------------------------------------------------------

const events = [
  { at: '2026-11-28T10:05:00Z', type: 'displays', code: 'changed', detail: 'Connected set changed' },
  { at: '2026-11-28T10:06:00Z', type: 'profile', code: 'not-exact', detail: 'secret monitor name' },
  { at: '2026-11-28T10:07:00Z', type: 'hostile', code: 'bad code!', detail: '/home/private' }
]
assert.equal(
  Model.displayEventLabel(events[0]),
  '10:05 · displays · changed — Connected set changed')
assert.equal(JSON.stringify(context.sanitizedEvents(events)), JSON.stringify([
  { type: 'displays', code: 'changed' },
  { type: 'profile', code: 'not-exact' },
  { type: 'event', code: 'event' }
]))
const report = context.sanitizedReport(displays, { status: 'exact' }, {}, false,
  Topology, events)
assert(!/secret|private|hostile/.test(report))
assert.match(report, /recentEvents/)

console.log('switch feature model tests passed');
