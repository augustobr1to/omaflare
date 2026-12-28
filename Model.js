.pragma library

// Pure parsing and command building for Omaflare. No QML types in here, so the
// tests in tests/ can run this file under plain Node.
//
// `cf` prints a command's result as JSON on stdout when stdout isn't a
// terminal, and messages on stderr. Everything it prints comes from the
// Cloudflare API and is treated as untrusted: strings are bounded, lists are
// capped, and anything that reaches a command line or a URL (zone and account
// IDs, names) is checked against a strict pattern first. Request bodies are
// built only from fixed values.

var MAX_ZONES = 200
var MAX_RECORDS = 100
var MAX_STRING = 253

function str(value, max) {
  var text = value === undefined || value === null ? "" : String(value)
  var limit = max || MAX_STRING
  return text.length > limit ? text.slice(0, limit) : text
}

// Text shown or copied from the API: no control characters, and none of the
// bidi or zero-width marks that make one string look like another. Line
// breaks become spaces, so a copied value is always one line.
var INVISIBLE = /[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]/g

function clean(value, max) {
  return str(value, max).replace(/[\r\n\t]+/g, " ").replace(INVISIBLE, "").trim()
}

function json(text) {
  var raw = String(text || "").trim()
  if (raw === "" || raw.length > 4194304) return null
  try { return JSON.parse(raw) } catch (e) { return null }
}

// A list command prints an array, or for some endpoints an object wrapping it.
function items(data) {
  if (Array.isArray(data)) return data
  if (data && typeof data === "object") {
    if (Array.isArray(data.result)) return data.result
    if (Array.isArray(data.items)) return data.items
  }
  return []
}

function safeId(value) {
  var id = str(value, 40).toLowerCase()
  return /^[0-9a-f]{32}$/.test(id) ? id : ""
}

// A DNS name we are willing to show in a URL path: labels only.
function safeDomain(value) {
  var d = str(value).toLowerCase().replace(/\.$/, "")
  return /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9-]{2,63}$/.test(d) ? d : ""
}

function safeProfile(value) {
  var p = str(value, 64)
  return /^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/.test(p) ? p : ""
}

// `cf auth whoami`: {"authenticated": true|false, "profile": {"name": …}, …}
function parseWhoami(text) {
  var out = { ok: false, authenticated: false, profile: "", email: "", source: "" }
  var data = json(text)
  if (!data || typeof data !== "object" || Array.isArray(data)) return out
  out.ok = typeof data.authenticated === "boolean"
  out.authenticated = data.authenticated === true
  var profile = data.profile && typeof data.profile === "object" ? data.profile : {}
  out.profile = safeProfile(profile.name)
  out.source = str(profile.source, 32).replace(/[^A-Za-z0-9 _-]/g, "")
  var email = str((data.user && data.user.email) || data.email, 120)
  out.email = /^[^\s<>"'@]+@[A-Za-z0-9.-]+$/.test(email) ? email : ""
  return out
}

var ZONE_STATUS = ["active", "pending", "initializing", "moved", "deleted", "deactivated", "read only"]

function parseZone(raw) {
  if (!raw || typeof raw !== "object") return null
  var id = safeId(raw.id)
  var name = safeDomain(raw.name)
  if (id === "" || name === "") return null
  var account = raw.account && typeof raw.account === "object" ? raw.account : {}
  var plan = raw.plan && typeof raw.plan === "object" ? raw.plan : {}
  var status = str(raw.status, 24).toLowerCase()
  var ns = []
  var list = Array.isArray(raw.name_servers) ? raw.name_servers : []
  for (var i = 0; i < list.length && ns.length < 4; i++) {
    var server = safeDomain(list[i])
    if (server !== "") ns.push(server)
  }
  // development_mode: seconds left while on, 0 or negative while off.
  var dev = Number(raw.development_mode)
  return {
    id: id,
    name: name,
    status: ZONE_STATUS.indexOf(status) !== -1 ? status : "other",
    paused: raw.paused === true,
    accountId: safeId(account.id),
    accountName: clean(account.name, 80),
    plan: clean(plan.name, 40),
    nameServers: ns,
    devSeconds: isFinite(dev) && dev > 0 ? Math.round(dev) : 0
  }
}

function parseZones(text) {
  var data = json(text)
  var out = { ok: data !== null, zones: [] }
  var list = items(data)
  for (var i = 0; i < list.length && out.zones.length < MAX_ZONES; i++) {
    var z = parseZone(list[i])
    if (z) out.zones.push(z)
  }
  out.zones.sort(function(a, b) { return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0) })
  return out
}

var RECORD_TYPES = ["A", "AAAA", "CNAME", "MX", "TXT", "NS", "SRV", "CAA", "PTR", "HTTPS", "SVCB", "LOC", "CERT", "DNSKEY", "DS", "NAPTR", "SMIMEA", "SSHFP", "TLSA", "URI"]

function parseRecords(text) {
  var data = json(text)
  var out = { ok: data !== null, records: [], truncated: false }
  var list = items(data)
  for (var i = 0; i < list.length; i++) {
    if (out.records.length >= MAX_RECORDS) break
    var r = list[i]
    if (!r || typeof r !== "object") continue
    var type = str(r.type, 10).toUpperCase()
    if (RECORD_TYPES.indexOf(type) === -1) continue
    var ttl = Number(r.ttl)
    out.records.push({
      id: safeId(r.id),
      type: type,
      name: clean(r.name).replace(/\.$/, ""),
      content: clean(r.content, 512),
      proxied: r.proxied === true,
      ttl: isFinite(ttl) && ttl > 0 ? Math.round(ttl) : 0
    })
  }
  // One page of 100 came back full: there may be more.
  out.truncated = list.length >= MAX_RECORDS
  return out
}

var SECURITY_LEVELS = ["off", "essentially_off", "low", "medium", "high", "under_attack"]

// `cf zones settings get <id>`: {"id": "security_level", "value": "medium", …}
function parseSetting(text) {
  var data = json(text)
  if (data && data.result && typeof data.result === "object") data = data.result
  var out = { ok: false, id: "", value: "", editable: true, timeRemaining: 0 }
  if (!data || typeof data !== "object" || Array.isArray(data)) return out
  out.id = str(data.id, 40)
  var v = data.value
  out.value = typeof v === "string" ? str(v, 40) : (typeof v === "number" ? String(v) : "")
  out.editable = data.editable !== false
  var t = Number(data.time_remaining)
  out.timeRemaining = isFinite(t) && t > 0 ? Math.round(t) : 0
  out.ok = out.id !== ""
  return out
}

// Commands. Each is an argv list. Zone IDs pass safeId; bodies are fixed.
function whoamiCommand() { return ["cf", "auth", "whoami"] }

function zonesCommand() { return ["cf", "zones", "list", "--per-page", "50", "--order", "name"] }

function recordsCommand(zoneId) {
  var id = safeId(zoneId)
  return id === "" ? [] : ["cf", "dns", "records", "list", "--zone", id, "--per-page", "100"]
}

function settingCommand(zoneId, setting) {
  var id = safeId(zoneId)
  if (id === "" || (setting !== "security_level" && setting !== "development_mode")) return []
  return ["cf", "zones", "settings", "get", setting, "--zone", id]
}

function devModeCommand(zoneId, on) {
  var id = safeId(zoneId)
  if (id === "") return []
  return ["cf", "zones", "settings", "edit", "development_mode", "--zone", id, "--body", on ? '{"value":"on"}' : '{"value":"off"}']
}

function securityCommand(zoneId, level) {
  var id = safeId(zoneId)
  if (id === "" || SECURITY_LEVELS.indexOf(level) === -1) return []
  return ["cf", "zones", "settings", "edit", "security_level", "--zone", id, "--body", '{"value":"' + level + '"}']
}

// Purge everything. `--force` skips cf's own prompt; the panel asks first.
// What turning Under Attack on or off should do, given the zone's level now
// and the level saved when it went on. Nothing happens while the level is
// unknown, turning on a zone already on, or turning off a zone that isn't.
//   { ok, level, save, fallback, reason }
function attackPlan(current, on, before) {
  if (current === undefined || current === null || current === "") return { ok: false, reason: "unknown" }
  if (on) {
    if (current === "under_attack") return { ok: false, reason: "already" }
    return { ok: true, level: "under_attack", save: restorable(current) ? current : "", fallback: false }
  }
  if (current !== "under_attack") return { ok: false, reason: "notOn" }
  var back = restorable(before) ? before : ""
  return { ok: true, level: back || "medium", save: "", fallback: back === "" }
}

// A setting read just now, for planning a change: the value when the read
// succeeded and named the expected setting, "" otherwise. A change is never
// planned from the cached value, since the dashboard may have changed it.
function freshValue(exitCode, out, setting) {
  if (exitCode !== 0) return ""
  var parsed = parseSetting(out)
  return parsed.ok && parsed.id === setting ? parsed.value : ""
}

// What an Under Attack request does, planned from the level read just now
// (`fresh`, "" when the read failed or timed out) and the saved levels.
//   { write, level, levels, reply, flash, kept }
// `write`: run securityCommand(id, level). `levels`: the saved levels to
// store now, or null to leave them. `reply`: what happened, in the words
// setUnderAttack uses. `flash`: the status to show. `kept`: the level left
// in place when nothing was written.
function attackDecision(fresh, on, levels, zoneId) {
  var id = safeId(zoneId)
  var out = { write: false, level: "", levels: null, reply: "", flash: "", kept: "" }
  if (id === "" || fresh === undefined || fresh === null || fresh === "") {
    out.reply = "read failed"
    return out
  }
  var saved = levels && typeof levels === "object" ? levels[id] : undefined
  var plan = attackPlan(fresh, on, saved)
  if (!plan.ok) {
    out.kept = fresh
    if (plan.reason === "already") { out.reply = "already on"; out.flash = "attackAlready"; return out }
    // Off on a zone that isn't Under Attack: someone set another level since.
    // Keep it, and forget the saved level, which no longer describes the zone.
    out.reply = "not on; kept " + fresh
    out.flash = "attackNotOn"
    if (saved !== undefined) out.levels = withoutLevel(levels, id)
    return out
  }
  out.write = true
  out.level = plan.level
  if (on) {
    // Save the level read just now; a level we don't know replaces nothing
    // with a stale one, so the old saved level is dropped instead.
    out.levels = restorable(plan.save) ? withLevel(levels, id, plan.save) : (saved !== undefined ? withoutLevel(levels, id) : null)
    out.reply = "ok"
    out.flash = "attackOn"
  } else {
    out.reply = plan.fallback ? "restored to medium" : "ok"
    out.flash = plan.fallback ? "attackOffMedium" : "attackOff"
  }
  return out
}

// What a Development Mode request does, planned from the value read just now
// ("on", "off", or "" when the read failed). `on` is the state asked for.
//   { write, reply, flash }
function devDecision(fresh, on) {
  if (fresh !== "on" && fresh !== "off") return { write: false, reply: "read failed", flash: "" }
  if ((fresh === "on") === on) return { write: false, reply: on ? "already on" : "already off", flash: on ? "devAlreadyOn" : "devAlreadyOff" }
  return { write: true, reply: "ok", flash: on ? "devOn" : "devOff" }
}

function withLevel(levels, id, level) {
  var next = copyLevels(levels)
  next[id] = level
  return next
}

function withoutLevel(levels, id) {
  var next = copyLevels(levels)
  delete next[id]
  return next
}

// The saved levels around an Under Attack change. The level a zone had is
// saved before turning Under Attack on: harmless if the change then fails
// (it is only ever used to leave Under Attack, and the next "on" replaces
// it), and it covers an "on" that times out after Cloudflare applied it.
// The saved level is dropped only once an "off" has succeeded, so a failed
// "off" keeps it for the retry instead of falling back to medium.
function levelsBeforeAttack(levels, id, on, plan) {
  var key = safeId(id)
  if (!on || key === "" || !plan || !plan.ok || !restorable(plan.save)) return null
  var next = copyLevels(levels)
  next[key] = plan.save
  return next
}

function levelsAfterAttack(levels, id, on, succeeded) {
  var key = safeId(id)
  if (on || !succeeded || key === "" || !levels || levels[key] === undefined) return null
  var next = copyLevels(levels)
  delete next[key]
  return next
}

function copyLevels(levels) {
  var next = {}
  if (levels && typeof levels === "object") for (var k in levels) next[k] = levels[k]
  return next
}

function restorable(level) {
  return SECURITY_LEVELS.indexOf(level) !== -1 && level !== "under_attack"
}

// The saved levels, from the plugin's `levelsBefore` setting: zone id to the
// level the zone had before Under Attack. Anything else is dropped.
function parseLevelsBefore(setting) {
  var data = setting
  if (typeof data === "string") data = json(data)
  var out = {}
  if (!data || typeof data !== "object" || Array.isArray(data)) return out
  var n = 0
  for (var key in data) {
    if (n >= MAX_ZONES) break
    var id = safeId(key)
    if (id !== "" && restorable(data[key])) { out[id] = data[key]; n++ }
  }
  return out
}

function purgeCommand(zoneId) {
  var id = safeId(zoneId)
  return id === "" ? [] : ["cf", "cache", "purge", "--zone", id, "--body", '{"purge_everything":true}', "--force"]
}

var DONE = "; code=$?; omarchy-show-done $code"

function loginCommand() {
  return ["omarchy-launch-tui", "--title=Cloudflare login", "bash", "-c", "cf auth login" + DONE]
}

function logoutCommand() {
  return ["omarchy-launch-tui", "--title=Cloudflare logout", "bash", "-c", "cf auth logout" + DONE]
}

function dashboardUrl(zone) {
  if (!zone) return "https://dash.cloudflare.com/"
  var account = safeId(zone.accountId)
  var name = safeDomain(zone.name)
  if (account === "" || name === "") return "https://dash.cloudflare.com/"
  return "https://dash.cloudflare.com/" + account + "/" + name
}

// A zone by name, for script commands. The same name can belong to two zones
// (one "moved" away, one active), so a name that matches several zones
// resolves only when exactly one of them is active; otherwise nothing.
function zoneByName(zones, name) {
  var list = Array.isArray(zones) ? zones : []
  var matches = []
  for (var i = 0; i < list.length; i++) if (list[i] && list[i].name === name) matches.push(list[i])
  if (matches.length === 1) return matches[0]
  var active = matches.filter(function(z) { return z.status === "active" })
  return active.length === 1 ? active[0] : null
}

function copyOptions(zone) {
  var options = []
  if (!zone) return options
  options.push({ kind: "name", value: zone.name })
  options.push({ kind: "zoneId", value: zone.id })
  if (zone.accountId) options.push({ kind: "accountId", value: zone.accountId })
  if (zone.nameServers.length > 0) options.push({ kind: "nameServers", value: zone.nameServers.join("\n") })
  return options
}

function filterZones(zones, query, limit) {
  var words = str(query, 64).toLowerCase().split(/\s+/).filter(function(w) { return w !== "" })
  var max = limit > 0 ? limit : 40
  var shown = [], hidden = 0
  var list = Array.isArray(zones) ? zones : []
  for (var i = 0; i < list.length; i++) {
    var z = list[i]
    var hay = (z.name + " " + z.accountName + " " + z.plan + " " + z.status).toLowerCase()
    var match = true
    for (var w = 0; w < words.length; w++) if (hay.indexOf(words[w]) === -1) { match = false; break }
    if (!match) continue
    if (shown.length < max) shown.push(z)
    else hidden++
  }
  return { shown: shown, hidden: hidden }
}

// cf tells a signed-out or under-scoped session apart in its error text.
function classifyError(stderr) {
  var text = str(stderr, 4000)
  if (/^\s*timed out\s*$/.test(text)) return "timeout"
  if (/not (logged|signed) in|not authenticated|cf auth login|unauthorized|authentication error|invalid (access )?token|expired token/i.test(text)) return "auth"
  if (/forbidden|permission|not entitled|scope/i.test(text)) return "denied"
  if (/enotfound|econnrefused|etimedout|timed out|network|fetch failed|getaddrinfo/i.test(text)) return "network"
  if (/rate limit|too many requests/i.test(text)) return "rate"
  return "other"
}

function firstLine(text) {
  var line = str(text, 2000).replace(/\u001b\[[0-9;]*m/g, "").trim().split("\n")
  for (var i = 0; i < line.length; i++) {
    var l = line[i].replace(/^[│┌└\s]+/, "").trim()
    if (l !== "" && !/^error$/i.test(l) && l.indexOf("result_info:") !== 0) return clean(l, 200)
  }
  return ""
}

// Two presses for anything that changes a zone from the keyboard or a click:
// the first arms "<action>:<zone id>", a second press of the same thing fires.
// Anything else re-arms for the new target.
function arm(current, action, zoneId) {
  var key = action + ":" + zoneId
  return current === key ? { fire: true, armed: "" } : { fire: false, armed: key }
}

function armedZone(armed) {
  var at = String(armed || "").indexOf(":")
  return at === -1 ? "" : String(armed).slice(at + 1)
}

function armedAction(armed) {
  var at = String(armed || "").indexOf(":")
  return at === -1 ? "" : String(armed).slice(0, at)
}

// Minutes left, rounded up, from seconds.
function minutesLeft(seconds) {
  var s = Number(seconds)
  return isFinite(s) && s > 0 ? Math.ceil(s / 60) : 0
}

// Canned data for looking at every state without an account, or without
// showing a real one. Reserved example domains and documentation addresses.
function demo(kind) {
  function zone(id, name, over) {
    var z = {
      id: id, name: name, status: "active", paused: false, type: "full", development_mode: 0,
      name_servers: ["ada.ns.cloudflare.com", "bob.ns.cloudflare.com"],
      account: { id: "0123456789abcdef0123456789abcdef", name: "Example account" }, plan: { name: "Free Website" }
    }
    for (var k in over) z[k] = over[k]
    return z
  }
  var zones = [
    zone("11111111111111111111111111111111", "example.com", { development_mode: 7140, plan: { name: "Pro Website" } }),
    zone("22222222222222222222222222222222", "example.net", {}),
    zone("33333333333333333333333333333333", "example.org", { status: "pending" })
  ]
  if (kind === "large") for (var i = 0; i < 70; i++) zones.push(zone("4444444444444444444444444444" + (1000 + i), "site-" + (i < 10 ? "0" : "") + i + ".example", {}))
  var records = [
    { id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", type: "A", name: "example.com", content: "192.0.2.10", proxied: true, ttl: 1 },
    { id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", type: "AAAA", name: "example.com", content: "2001:db8::10", proxied: true, ttl: 1 },
    { id: "cccccccccccccccccccccccccccccccc", type: "CNAME", name: "www.example.com", content: "example.com", proxied: true, ttl: 1 },
    { id: "dddddddddddddddddddddddddddddddd", type: "MX", name: "example.com", content: "mail.example.com", proxied: false, ttl: 3600 },
    { id: "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", type: "TXT", name: "example.com", content: "v=spf1 -all", proxied: false, ttl: 3600 }
  ]
  return {
    whoami: JSON.stringify(kind === "signedout"
      ? { authenticated: false, error: "Not logged in", profile: { name: "default", source: "default", overridden: false } }
      : { authenticated: true, profile: { name: "default", source: "default", overridden: false } }),
    zones: kind === "signedout" ? "[]" : JSON.stringify(zones),
    records: JSON.stringify(records),
    security: kind === "attack" ? "under_attack" : "medium"
  }
}

if (typeof module !== "undefined") {
  module.exports = {
    items: items, safeId: safeId, safeDomain: safeDomain, parseWhoami: parseWhoami, parseZone: parseZone,
    parseZones: parseZones, parseRecords: parseRecords, parseSetting: parseSetting, whoamiCommand: whoamiCommand,
    zonesCommand: zonesCommand, recordsCommand: recordsCommand, settingCommand: settingCommand,
    devModeCommand: devModeCommand, securityCommand: securityCommand, purgeCommand: purgeCommand,
    loginCommand: loginCommand, logoutCommand: logoutCommand, dashboardUrl: dashboardUrl,
    copyOptions: copyOptions, zoneByName: zoneByName, filterZones: filterZones, classifyError: classifyError, firstLine: firstLine,
    minutesLeft: minutesLeft, demo: demo, SECURITY_LEVELS: SECURITY_LEVELS, clean: clean,
    attackPlan: attackPlan, freshValue: freshValue, attackDecision: attackDecision, devDecision: devDecision, levelsBeforeAttack: levelsBeforeAttack, levelsAfterAttack: levelsAfterAttack, restorable: restorable, parseLevelsBefore: parseLevelsBefore,
    arm: arm, armedZone: armedZone, armedAction: armedAction
  }
}
