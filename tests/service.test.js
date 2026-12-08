// Static checks on Service.qml for the Under Attack ordering rules: the saved
// level is dropped only after a successful action, stale reads are dropped by
// generation, and a request that finds another change running is reported.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const svc = fs.readFileSync(path.join(__dirname, "..", "Service.qml"), "utf8")
const panel = fs.readFileSync(path.join(__dirname, "..", "Panel.qml"), "utf8")

test("an off never clears the saved level before it succeeds", () => {
  const fn = svc.slice(svc.indexOf("function setUnderAttack"), svc.indexOf("function storeLevels"))
  assert.ok(!/levelsAfterAttack/.test(fn), "setUnderAttack must not clear the saved level")
  assert.ok(/levelsAfterAttack\(root\.levelsBefore, id, !root\._actionAttackOff, exitCode === 0\)/.test(svc))
})

test("every action re-reads the zone's level and stale reads are redone", () => {
  const done = svc.slice(svc.indexOf("id: actionProc"), svc.indexOf("Instantiator"))
  assert.ok(/root\.bumpGen\(id\)/.test(done))
  assert.ok(/if \(zone\) root\.loadSecurity\(zone, true\)/.test(done), "the re-read must not depend on the level having been known")
  assert.ok(/gen !== \(_secGen\[id\] \|\| 0\)/.test(svc))
  assert.ok(/gen: _secGen\[key\.slice\(4\)\] \|\| 0/.test(svc))
})

test("a waiting Under Attack request that finds another change running says so", () => {
  assert.ok(/setUnderAttack\(zone, on\) === "busy"/.test(svc))
  assert.ok(/errorKind = "attackBusy"/.test(svc))
  assert.ok(/strings\.t\("error\.attackBusy"\)/.test(panel))
})
