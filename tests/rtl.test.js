// Right-to-left languages mirror anchors, not plain x positions. These
// checks keep the panel built from anchors so Arabic, Hebrew, Persian and
// Urdu get the same layout, mirrored.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const panel = fs.readFileSync(path.join(__dirname, "..", "Panel.qml"), "utf8")

test("no item is placed with an explicit x", () => {
  const lines = panel.split("\n").filter((l) => /^\s+x:\s/.test(l))
  assert.deepEqual(lines, [])
})

test("no width is computed from another item's x", () => {
  assert.ok(!/\.x\s*-\s*x\b/.test(panel))
})

test("the value row's label is anchored to the leading edge", () => {
  const row = panel.slice(panel.indexOf("component ValueRow"))
  const label = row.slice(row.indexOf("id: rowLabel"), row.indexOf("id: rowValue"))
  assert.match(label, /anchors\.left: parent\.left/)
})

test("the zone header icon is anchored to the leading edge", () => {
  const icon = panel.slice(panel.indexOf("id: zoneIcon"), panel.indexOf("id: nameText"))
  assert.match(icon, /anchors\.left: parent\.left/)
})
