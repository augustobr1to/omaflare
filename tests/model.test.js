// Run with: node --test tests/*.test.js
// Loads Model.js the way QML would, minus the `.pragma library` line. The
// commands were checked against `cf … --dry-run` (cf 1.0.0-rc.7).
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const vm = require("node:vm")

const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8").replace(/^\.pragma library\s*/, "")
const sandbox = { module: { exports: {} } }
vm.runInNewContext(source, sandbox)
const M = sandbox.module.exports
const plain = (v) => JSON.parse(JSON.stringify(v))
const ZONE = "0123456789abcdef0123456789abcdef"

const zone = (over) => Object.assign({
  id: ZONE, name: "example.com", status: "active", paused: false, development_mode: 0,
  name_servers: ["ada.ns.cloudflare.com", "bob.ns.cloudflare.com"],
  account: { id: "fedcba9876543210fedcba9876543210", name: "Example" }, plan: { name: "Free Website" }
}, over)

test("whoami: signed in and signed out", () => {
  assert.deepEqual(plain(M.parseWhoami('{"authenticated":false,"error":"Not logged in","profile":{"name":"default","source":"default","overridden":false}}')),
    { ok: true, authenticated: false, profile: "default", email: "", source: "default" })
  const on = M.parseWhoami('{"authenticated":true,"profile":{"name":"work"},"user":{"email":"ada@example.com"}}')
  assert.equal(on.authenticated, true)
  assert.equal(on.profile, "work")
  assert.equal(on.email, "ada@example.com")
  assert.equal(M.parseWhoami('{"authenticated":true,"profile":{"name":"<img src=x>"}}').profile, "")
  assert.equal(M.parseWhoami("nope").ok, false)
})

test("zones: an array or a wrapped list, sorted, validated", () => {
  const z = M.parseZones(JSON.stringify([zone({ name: "b.example", id: "1".repeat(32) }), zone({ development_mode: 3600 })]))
  assert.equal(z.ok, true)
  assert.deepEqual([...z.zones].map((x) => x.name), ["b.example", "example.com"])
  const ex = z.zones[1]
  assert.equal(ex.devSeconds, 3600)
  assert.equal(ex.plan, "Free Website")
  assert.equal(ex.accountId, "fedcba9876543210fedcba9876543210")
  assert.deepEqual([...ex.nameServers], ["ada.ns.cloudflare.com", "bob.ns.cloudflare.com"])
  assert.equal(M.parseZones(JSON.stringify({ result: [zone()] })).zones.length, 1)
  assert.equal(M.parseZones(JSON.stringify([zone({ development_mode: -42 })])).zones[0].devSeconds, 0)
})

test("zones with hostile ids or names are dropped", () => {
  const z = M.parseZones(JSON.stringify([
    zone({ id: "../../x" }), zone({ name: "<img src=x>.com" }), zone({ name: "a;b.com" }),
    zone({ status: "<b>" , id: "2".repeat(32), name: "ok.example" })
  ]))
  assert.deepEqual([...z.zones].map((x) => x.name), ["ok.example"])
  assert.equal(z.zones[0].status, "other")
  assert.equal(M.parseZones("garbage").ok, false)
})

test("records: known types only, capped, content kept as text", () => {
  const r = M.parseRecords(JSON.stringify([
    { id: "a".repeat(32), type: "A", name: "example.com", content: "192.0.2.1", proxied: true, ttl: 1 },
    { id: "b".repeat(32), type: "txt", name: "example.com.", content: "<script>x</script>", proxied: false, ttl: 300 },
    { type: "BOGUS", name: "x", content: "y" }
  ]))
  assert.equal(r.records.length, 2)
  assert.equal(r.records[1].type, "TXT")
  assert.equal(r.records[1].name, "example.com")
  assert.equal(r.records[1].content, "<script>x</script>")
  assert.equal(r.truncated, false)
  const many = Array.from({ length: 100 }, (_, i) => ({ type: "A", name: "h" + i + ".example.com", content: "192.0.2." + (i % 250) }))
  const full = M.parseRecords(JSON.stringify(many))
  assert.equal(full.records.length, 100)
  assert.equal(full.truncated, true)
})

test("settings", () => {
  const s = M.parseSetting('{"id":"security_level","value":"under_attack","editable":true,"modified_on":null}')
  assert.deepEqual(plain(s), { ok: true, id: "security_level", value: "under_attack", editable: true, timeRemaining: 0 })
  assert.equal(M.parseSetting('{"result":{"id":"development_mode","value":"on","time_remaining":3600}}').timeRemaining, 3600)
  assert.equal(M.parseSetting("[]").ok, false)
})

test("commands are argv lists with validated ids and fixed bodies", () => {
  assert.deepEqual([...M.whoamiCommand()], ["cf", "auth", "whoami"])
  assert.deepEqual([...M.zonesCommand()], ["cf", "zones", "list", "--per-page", "50", "--order", "name"])
  assert.deepEqual([...M.recordsCommand(ZONE)], ["cf", "dns", "records", "list", "--zone", ZONE, "--per-page", "100"])
  assert.deepEqual([...M.settingCommand(ZONE, "security_level")], ["cf", "zones", "settings", "get", "security_level", "--zone", ZONE])
  assert.deepEqual([...M.settingCommand(ZONE, "ssl")], [])
  assert.deepEqual([...M.devModeCommand(ZONE, true)], ["cf", "zones", "settings", "edit", "development_mode", "--zone", ZONE, "--body", '{"value":"on"}'])
  assert.deepEqual([...M.securityCommand(ZONE, "under_attack")].slice(-1), ['{"value":"under_attack"}'])
  assert.deepEqual([...M.securityCommand(ZONE, '"}, "x": "')], [])
  assert.deepEqual([...M.purgeCommand(ZONE)], ["cf", "cache", "purge", "--zone", ZONE, "--body", '{"purge_everything":true}', "--force"])
  for (const bad of ["", "example.com", "--zone=x", "0123456789abcdef0123456789abcdeg"]) {
    assert.deepEqual([...M.recordsCommand(bad)], [], bad)
    assert.deepEqual([...M.purgeCommand(bad)], [], bad)
  }
  assert.match([...M.loginCommand()][4], /^cf auth login; /)
})

test("dashboard URL only from validated ids and names", () => {
  const z = M.parseZones(JSON.stringify([zone()])).zones[0]
  assert.equal(M.dashboardUrl(z), "https://dash.cloudflare.com/fedcba9876543210fedcba9876543210/example.com")
  assert.equal(M.dashboardUrl(null), "https://dash.cloudflare.com/")
  assert.equal(M.dashboardUrl({ accountId: "x", name: "example.com" }), "https://dash.cloudflare.com/")
})

test("copy options and search", () => {
  const zones = M.parseZones(M.demo("large").zones).zones
  assert.equal(zones.length, 73)
  assert.deepEqual([...M.copyOptions(zones[0])].map((o) => o.kind), ["name", "zoneId", "accountId", "nameServers"])
  const all = M.filterZones(zones, "", 40)
  assert.equal(all.shown.length, 40)
  assert.equal(all.hidden, 33)
  assert.deepEqual([...M.filterZones(zones, "SITE-07", 40).shown].map((z) => z.name), ["site-07.example"])
  assert.equal(M.filterZones(zones, "pending", 40).shown[0].name, "example.org")
})

test("errors are classified by what fixes them", () => {
  assert.equal(M.classifyError("Not logged in. Run cf auth login"), "auth")
  assert.equal(M.classifyError("Authentication error (10000)"), "auth")
  assert.equal(M.classifyError("403 Forbidden: missing permission"), "denied")
  assert.equal(M.classifyError("fetch failed: getaddrinfo ENOTFOUND api.cloudflare.com"), "network")
  assert.equal(M.classifyError("429 Too Many Requests"), "rate")
  assert.equal(M.classifyError("weird"), "other")
  assert.equal(M.firstLine("┌ Error\n│ Unknown argument: value\n└\n"), "Unknown argument: value")
  assert.equal(M.firstLine("\u001b[31mBoom\u001b[0m"), "Boom")
})

test("minutes left", () => {
  assert.equal(M.minutesLeft(0), 0)
  assert.equal(M.minutesLeft(61), 2)
  assert.equal(M.minutesLeft(10800), 180)
})

test("demo data uses example domains only", () => {
  const on = M.demo("connected")
  assert.equal(M.parseWhoami(on.whoami).authenticated, true)
  const zones = M.parseZones(on.zones).zones
  assert.equal(zones.length, 3)
  for (const z of zones) assert.match(z.name, /\.(com|net|org|example)$/)
  for (const z of zones) assert.match(z.name, /example/)
  assert.ok(zones.find((z) => z.name === "example.com").devSeconds > 0)
  assert.equal(M.parseWhoami(M.demo("signedout").whoami).authenticated, false)
  assert.equal(M.demo("attack").security, "under_attack")
  assert.equal(M.parseRecords(on.records).records.length, 5)
})

test("displayed and copied text loses control, bidi and zero-width characters", () => {
  assert.equal(M.clean("v=spf1 -all\nrm -rf ~\n"), "v=spf1 -all rm -rf ~")
  assert.equal(M.clean("good‮live​⁦x\u0007"), "goodlivex")
  const r = M.parseRecords(JSON.stringify([{ type: "TXT", name: "a‮b.example.com", content: "line1\r\nline2‏" }]))
  assert.equal(r.records[0].content, "line1 line2")
  assert.equal(r.records[0].name, "ab.example.com")
  const z = M.parseZones(JSON.stringify([zone({ account: { id: "f".repeat(32), name: "Acme‮\nCorp" }, plan: { name: "Pro\u0000" } })])).zones[0]
  assert.equal(z.accountName, "Acme Corp")
  assert.equal(z.plan, "Pro")
  assert.equal(M.firstLine("Boom‮ evil"), "Boom evil")
})

test("Under Attack: nothing happens while the level is unknown or already right", () => {
  assert.deepEqual(plain(M.attackPlan(undefined, true, "")), { ok: false, reason: "unknown" })
  assert.deepEqual(plain(M.attackPlan(undefined, false, "high")), { ok: false, reason: "unknown" })
  assert.equal(M.attackPlan("under_attack", true).reason, "already")
  // Off never lowers a zone that isn't Under Attack.
  assert.equal(M.attackPlan("high", false, "low").reason, "notOn")
})

test("Under Attack: on saves the level, off restores it or falls back to medium", () => {
  assert.deepEqual(plain(M.attackPlan("high", true)), { ok: true, level: "under_attack", save: "high", fallback: false })
  assert.equal(M.attackPlan("weird_level", true).save, "")
  assert.deepEqual(plain(M.attackPlan("under_attack", false, "high")), { ok: true, level: "high", save: "", fallback: false })
  assert.deepEqual(plain(M.attackPlan("under_attack", false, undefined)), { ok: true, level: "medium", save: "", fallback: true })
  assert.equal(M.attackPlan("under_attack", false, "under_attack").level, "medium")
  assert.equal(M.attackPlan("under_attack", false, "x; rm").fallback, true)
})

test("saved levels keep only valid zone ids and restorable levels", () => {
  const good = "a".repeat(32)
  const saved = M.parseLevelsBefore({ [good]: "high", ["b".repeat(32)]: "under_attack", "../x": "low", ["c".repeat(32)]: "<b>" })
  assert.deepEqual(plain(saved), { [good]: "high" })
  assert.deepEqual(plain(M.parseLevelsBefore(JSON.stringify({ [good]: "low" }))), { [good]: "low" })
  assert.deepEqual(plain(M.parseLevelsBefore(null)), {})
  assert.deepEqual(plain(M.parseLevelsBefore([1, 2])), {})
})

test("two presses: the first arms, the same second fires, anything else re-arms", () => {
  const z1 = "1".repeat(32), z2 = "2".repeat(32)
  let s = M.arm("", "attack", z1)
  assert.deepEqual(plain(s), { fire: false, armed: "attack:" + z1 })
  assert.deepEqual(plain(M.arm(s.armed, "attack", z1)), { fire: true, armed: "" })
  assert.equal(M.arm(s.armed, "attack", z2).fire, false)
  assert.equal(M.arm(s.armed, "dev", z1).fire, false)
  assert.equal(M.armedZone("dev:" + z1), z1)
  assert.equal(M.armedAction("purge:" + z1), "purge")
  assert.equal(M.armedZone(""), "")
})

test("a timed-out run is its own kind of error", () => {
  assert.equal(M.classifyError("timed out"), "timeout")
  assert.equal(M.classifyError("connection timed out after 5000ms"), "network")
})

test("the saved level survives a failed off and is set before on", () => {
  const Z = "0123456789abcdef0123456789abcdef"
  const on = M.attackPlan("high", true, "")
  // On: the level is saved before the change, so a timed-out "on" that
  // Cloudflare applied still restores to high.
  assert.deepEqual(plain(M.levelsBeforeAttack({}, Z, true, on)), { [Z]: "high" })
  // An "on" that fails leaves the saved level in place (nothing is cleared).
  assert.equal(M.levelsAfterAttack({ [Z]: "high" }, Z, true, false), null)
  assert.equal(M.levelsAfterAttack({ [Z]: "high" }, Z, true, true), null)
  // Off: nothing is saved beforehand, and the level is kept when it fails.
  const off = M.attackPlan("under_attack", false, "high")
  assert.equal(off.level, "high")
  assert.equal(M.levelsBeforeAttack({ [Z]: "high" }, Z, false, off), null)
  assert.equal(M.levelsAfterAttack({ [Z]: "high" }, Z, false, false), null)
  // The retry after a failed off still restores high, not medium.
  assert.equal(M.attackPlan("under_attack", false, "high").level, "high")
  // Only a successful off drops it.
  assert.deepEqual(plain(M.levelsAfterAttack({ [Z]: "high", other: "low" }, Z, false, true)), { other: "low" })
  // Bad ids and unrestorable levels change nothing.
  assert.equal(M.levelsBeforeAttack({}, "../x", true, on), null)
  assert.equal(M.levelsBeforeAttack({}, Z, true, M.attackPlan("weird", true, "")), null)
  assert.equal(M.levelsAfterAttack(null, Z, false, true), null)
})

test("a name shared by a moved and an active zone resolves to the active one", () => {
  const zones = [
    { id: "1".repeat(32), name: "example.com", status: "moved" },
    { id: "2".repeat(32), name: "example.com", status: "active" },
    { id: "3".repeat(32), name: "example.net", status: "pending" },
    { id: "4".repeat(32), name: "twice.example", status: "active" },
    { id: "5".repeat(32), name: "twice.example", status: "active" }
  ]
  assert.equal(M.zoneByName(zones, "example.com").id, "2".repeat(32))
  assert.equal(M.zoneByName(zones, "example.net").id, "3".repeat(32))
  assert.equal(M.zoneByName(zones, "twice.example"), null)
  assert.equal(M.zoneByName(zones, "nope.example"), null)
  assert.equal(M.zoneByName(null, "x"), null)
})

test("Under Attack is planned from a fresh read, never from the cached level", () => {
  const Z = "0123456789abcdef0123456789abcdef"
  const read = (value) => JSON.stringify({ id: "security_level", value: value, editable: true })
  // The panel cached medium, then the dashboard set high: on saves high.
  const cached = "medium"
  const fresh = M.freshValue(0, read("high"), "security_level")
  assert.notEqual(fresh, cached)
  const on = M.attackDecision(fresh, true, { [Z]: "low" }, Z)
  assert.equal(on.write, true)
  assert.equal(on.level, "under_attack")
  assert.deepEqual(plain(on.levels), { [Z]: "high" })
  assert.equal(on.reply, "ok")
  // Already Under Attack (set from the dashboard): nothing is written.
  const already = M.attackDecision("under_attack", true, {}, Z)
  assert.equal(already.write, false)
  assert.equal(already.reply, "already on")
  assert.equal(already.levels, null)
  // A level outside the known ones is not saved, and drops a stale saved one.
  const odd = M.attackDecision("strange", true, { [Z]: "low" }, Z)
  assert.equal(odd.write, true)
  assert.deepEqual(plain(odd.levels), {})
})

test("Under Attack off keeps a level set elsewhere and drops the stale saved one", () => {
  const Z = "0123456789abcdef0123456789abcdef", other = "f".repeat(32)
  // The dashboard moved the zone from under_attack to high before off.
  const off = M.attackDecision("high", false, { [Z]: "medium", [other]: "low" }, Z)
  assert.equal(off.write, false)
  assert.equal(off.reply, "not on; kept high")
  assert.equal(off.kept, "high")
  assert.deepEqual(plain(off.levels), { [other]: "low" })
  // Nothing saved: nothing to drop.
  assert.equal(M.attackDecision("high", false, {}, Z).levels, null)
  // Still Under Attack: restore the saved level; it is cleared only after the
  // write succeeds (levelsAfterAttack), so the plan leaves it alone.
  const back = M.attackDecision("under_attack", false, { [Z]: "low" }, Z)
  assert.deepEqual([back.write, back.level, back.levels, back.reply], [true, "low", null, "ok"])
  const medium = M.attackDecision("under_attack", false, {}, Z)
  assert.deepEqual([medium.write, medium.level, medium.reply, medium.flash], [true, "medium", "restored to medium", "attackOffMedium"])
})

test("a failed or timed-out read changes nothing", () => {
  const Z = "0123456789abcdef0123456789abcdef"
  const read = JSON.stringify({ id: "security_level", value: "high" })
  assert.equal(M.freshValue(1, read, "security_level"), "")
  assert.equal(M.freshValue(-1, "", "security_level"), "")
  assert.equal(M.freshValue(0, "not json", "security_level"), "")
  // An answer about another setting is not this one.
  assert.equal(M.freshValue(0, read, "development_mode"), "")
  assert.equal(M.freshValue(0, read, "security_level"), "high")
  for (const on of [true, false]) {
    const d = M.attackDecision(M.freshValue(-1, "", "security_level"), on, { [Z]: "high" }, Z)
    assert.deepEqual([d.write, d.levels, d.reply], [false, null, "read failed"])
  }
  assert.equal(M.attackDecision("high", true, {}, "../x").write, false)
  assert.deepEqual(plain(M.devDecision("", true)), { write: false, reply: "read failed", flash: "" })
})

test("Development Mode is planned from a fresh read", () => {
  const read = (value) => JSON.stringify({ id: "development_mode", value: value, editable: true, time_remaining: null })
  // Cached off, but the dashboard turned it on: asking for on writes nothing.
  const fresh = M.freshValue(0, read("on"), "development_mode")
  assert.deepEqual(plain(M.devDecision(fresh, true)), { write: false, reply: "already on", flash: "devAlreadyOn" })
  assert.deepEqual(plain(M.devDecision(fresh, false)), { write: true, reply: "ok", flash: "devOff" })
  assert.deepEqual(plain(M.devDecision("off", true)), { write: true, reply: "ok", flash: "devOn" })
  assert.equal(M.devDecision("off", false).write, false)
  assert.equal(M.devDecision("maybe", true).write, false)
})
