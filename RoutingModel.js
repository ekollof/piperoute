/**
 * PipeRoute model helpers.
 *
 * PipeWire deletes and reuses nodes at any moment. A Repeater row that holds a
 * live PwNode QObject can dangle when that happens (the built-in audio panel
 * documents the resulting shell crash), so every row built here is a plain
 * primitive: id, name, label. Live nodes are resolved only when an action is
 * taken, and never stored in a model.
 */

var MAX_ROWS = 64
var MAX_LABEL = 80

/** Escape-safe label from untrusted node text: printable, single-line, bounded. */
function safeLabel(value, maxLen) {
  var limit = maxLen > 0 ? maxLen : MAX_LABEL
  var text = String(value === undefined || value === null ? "" : value)
  var out = ""
  for (var i = 0; i < text.length && out.length < limit; i++) {
    var ch = text.charAt(i)
    var code = text.charCodeAt(i)
    var allowed = (code >= 32 && code < 127) || code > 159
    if (!allowed) { out += " "; continue }
    // Markup-shaped input must never reach a tooltip or Text sink. Quotes and
    // apostrophes stay: they cannot form markup without <, > or &, and they
    // are common in real device names.
    if (ch === "<" || ch === ">" || ch === "&") out += " "
    else out += ch
  }
  return out.replace(/\s+/g, " ").trim().slice(0, limit)
}

/** Only the characters a PipeWire node name legitimately contains. */
function safeToken(value) {
  return String(value === undefined || null ? "" : value)
    .replace(/[^A-Za-z0-9._@-]/g, "")
    .slice(0, 200)
}

function nodeKind(node) {
  if (!node) return "unknown"
  if (node.isStream) return node.isSink ? "playback" : "capture"
  if (node.isSink) return "sink"
  // Quickshell marks typed audio sources with `audio`; untyped/virtual ones
  // can still be recognised by their media class. MIDI and video are excluded.
  if (node.audio) return "source"
  var mediaClass = String(node.type || "")
  if (mediaClass.indexOf("Audio/Source") !== -1) return "source"
  return "other"
}

function row(node) {
  if (!node || node.id === undefined || node.id === null) return null
  var label = safeLabel(node.description || node.nickname || node.name, MAX_LABEL)
  return {
    id: Number(node.id),
    name: safeToken(node.name),
    label: label || "PipeWire node " + Number(node.id),
    short: label.length > 16 ? label.slice(0, 15) + "…" : label,
    kind: nodeKind(node)
  }
}

function rows(nodes, wanted, max) {
  var values = nodes && nodes.length ? nodes : []
  var limit = max > 0 ? Math.min(max, MAX_ROWS) : MAX_ROWS
  var result = []
  for (var i = 0; i < values.length && result.length < limit; i++) {
    var r = row(values[i])
    if (r && r.kind === wanted) result.push(r)
  }
  return result
}

function nodeById(nodes, id) {
  var values = nodes && nodes.length ? nodes : []
  for (var i = 0; i < values.length; i++) {
    if (values[i] && Number(values[i].id) === Number(id)) return values[i]
  }
  return null
}

/**
 * Where a stream currently routes, as a primitive row.
 * playback: the stream produces audio, the sink consumes it (group.source = stream)
 * capture:  the source produces audio, the stream consumes it (group.target = stream)
 */
function routeOf(linkGroups, streamId, direction) {
  var values = linkGroups && linkGroups.length ? linkGroups : []
  for (var i = 0; i < values.length; i++) {
    var g = values[i]
    if (!g) continue
    if (direction === "playback") {
      if (g.source && Number(g.source.id) === Number(streamId) && g.target) return row(g.target)
    } else {
      if (g.target && Number(g.target.id) === Number(streamId) && g.source) return row(g.source)
    }
  }
  return null
}

/**
 * Initial canvas column for a node, by port topology rather than by its kind:
 *   0 = outputs only   (producers: playback streams, source devices)
 *   1 = inputs+outputs (processing: sinks with monitor ports, virtual devices)
 *   2 = inputs only    (consumers: capture streams, sink playback ports)
 * A node with no ports has nothing to patch, so it joins the middle.
 * This only decides first placement; a node the user moved is never moved back.
 */
function layoutColumn(node) {
  var hasInputs = !!(node && node.inputs && node.inputs.length)
  var hasOutputs = !!(node && node.outputs && node.outputs.length)
  if (hasOutputs && !hasInputs) return 0
  if (hasInputs && hasOutputs) return 1
  if (hasInputs && !hasOutputs) return 2
  return 1
}

/** Stable store key for a preset display name typed by the user. */
function presetKey(name) {
  var key = safeLabel(name, 40).toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40)
  return key || "preset"
}

/**
 * Project the stored preset collection to bounded rows for the UI. The store
 * schema cannot describe dynamic keys, so every field is checked here again:
 * names are plain bounded text, counts are capped, and malformed entries are
 * dropped instead of thrown into a delegate.
 */
function presetList(storeValue) {
  var presets = storeValue && storeValue.presets && typeof storeValue.presets === "object"
    ? storeValue.presets : {}
  var keys = Object.keys(presets).slice(0, 32)
  var rows = []
  var seen = {}
  for (var i = 0; i < keys.length; i++) {
    var key = String(keys[i] || "").slice(0, 80)
    if (!key || seen[key]) continue
    var entry = presets[keys[i]]
    if (!entry || typeof entry !== "object") continue
    var snapshot = entry.snapshot && typeof entry.snapshot === "object" ? entry.snapshot : entry
    var links = snapshot && Array.isArray(snapshot.links) ? snapshot.links.length : 0
    var savedAt = Number(entry.savedAt)
    if (!isFinite(savedAt) || savedAt < 0) savedAt = 0
    seen[key] = true
    rows.push({
      key: key,
      name: safeLabel(entry.name || key, 40) || key,
      savedAt: savedAt,
      links: Math.min(links, 128)
    })
  }
  rows.sort(function(a, b) { return a.name < b.name ? -1 : a.name > b.name ? 1 : 0 })
  return rows
}

function glyph(kind) {
  if (kind === "sink" || kind === "playback") return "󰓃" // volume / speaker
  if (kind === "source" || kind === "capture") return "󰍬" // microphone
  return "󰌘" // lan-connect
}

function findRow(list, id) {
  var values = list && list.length ? list : []
  for (var i = 0; i < values.length; i++) if (values[i] && values[i].id === Number(id)) return values[i]
  return null
}

if (typeof module !== "undefined") {
  module.exports = {
    safeLabel: safeLabel, safeToken: safeToken, nodeKind: nodeKind, row: row,
    rows: rows, nodeById: nodeById, routeOf: routeOf, layoutColumn: layoutColumn,
    presetKey: presetKey, presetList: presetList, glyph: glyph, findRow: findRow
  }
}
