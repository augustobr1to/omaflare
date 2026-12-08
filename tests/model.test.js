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
