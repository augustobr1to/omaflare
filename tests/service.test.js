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
  assert.ok(/var gen = _secGen\[key\.slice\(4\)\] \|\| 0/.test(svc))
})

test("a waiting request that finds another change running says so", () => {
  const attack = svc.slice(svc.indexOf("function applyAttack"), svc.indexOf("function storeLevels"))
  assert.ok(/errorKind = "attackBusy"/.test(attack))
  assert.ok(/strings\.t\("error\.attackBusy"\)/.test(panel))
  const dev = svc.slice(svc.indexOf("function applyDev"), svc.indexOf("function setUnderAttack"))
  assert.ok(/errorKind = "devBusy"/.test(dev))
  assert.ok(/strings\.t\("error\.devBusy"\)/.test(panel))
})

test("every change request reads the setting afresh and plans only from that read", () => {
  const attack = svc.slice(svc.indexOf("function setUnderAttack"), svc.indexOf("function applyAttack"))
  assert.ok(/readFresh\(zone, "sec:", Model\.settingCommand\(zone\.id, "security_level"\)\)/.test(attack))
  assert.ok(!/securityCommand|attackDecision|security\[zone\.id\] !== undefined/.test(attack.replace(/if \(demoing\)[^\n]*\n/, "")), "no write or plan before the fresh read")
  const dev = svc.slice(svc.indexOf("function setDevMode"), svc.indexOf("function applyDev"))
  assert.ok(/readFresh\(zone, "dev:", Model\.settingCommand\(zone\.id, "development_mode"\)\)/.test(dev))
  assert.ok(!/devModeCommand|devDecision/.test(dev.replace(/if \(demoing\)[^\n]*\n/, "")))
  // The plan comes from the read's own output, not the cache.
  assert.ok(/applyAttack\(zone, on, Model\.freshValue\(exitCode, out, "security_level"\)\)/.test(svc))
  assert.ok(/applyDev\(devZone, devOn, Model\.freshValue\(exitCode, out, "development_mode"\)\)/.test(svc))
  // A read already under way when the request came in is redone.
  const fresh = svc.slice(svc.indexOf("function readFresh"), svc.indexOf("function readFailed"))
  assert.ok(/bumpGen\(zone\.id\)/.test(fresh))
  assert.ok(/key\.indexOf\("dns:"\) !== 0 && gen !== \(_secGen\[id\] \|\| 0\)/.test(svc))
})
