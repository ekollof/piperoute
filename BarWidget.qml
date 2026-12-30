import QtQuick
import Quickshell
import Quickshell.Services.Pipewire
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "omakit"
import "RoutingModel.js" as Model

BarWidget {
  id: root
  moduleName: "io.github.ekollof.piperoute"

  // Native, event-driven reads of the running PipeWire graph for the bar label
  // and the Devices tab. No polling process runs while nothing is open.
  readonly property var pwNodes: Pipewire.nodes ? Pipewire.nodes.values : []
  readonly property var pwLinks: Pipewire.linkGroups ? Pipewire.linkGroups.values : []
  readonly property var defaultSinkNode: Pipewire.defaultAudioSink
  readonly property var defaultSourceNode: Pipewire.defaultAudioSource

  // Primitive snapshots only: PipeWire deletes and reuses nodes while running,
  // so live PwNode QObjects are never held in a Repeater model.
  property var sinks: []
  property var sources: []
  property var playbackStreams: []
  property var captureStreams: []
  property var defaultSink: null
  property var defaultSource: null

  // Structured graph data for the canvas, refreshed on demand.
  property var graph: ({ nodes: [], links: [], managed: [] })
  property string pendingAction: ""
  property string errorText: ""
  property string statusText: ""
  property var selectedStream: null

  // Saved patch setups live in the plugin's private Store file. The helper
  // reads that same file (through the Store helper) only when applying one.
  property var presetsData: ({ version: 1, presets: ({}) })
  property var presetList: []
  property string pendingStoreAction: ""
  property string pendingPresetName: ""
  property string pendingPresetKey: ""
  property var pendingStoreValue: null

  property bool popupOpen: false
  property bool graphOpen: false

  readonly property string helperPath: decodeURIComponent(
    Qt.resolvedUrl("bin/piperoute-ctl").toString().replace(/^file:\/\//, ""))

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  Component.onCompleted: { resnapshot(); presetsStore.read() }
  onPwNodesChanged: { resnapshot(); scheduleGraphRefresh() }
  onPwLinksChanged: { resnapshot(); scheduleGraphRefresh() }
  onDefaultSinkNodeChanged: resnapshot()
  onDefaultSourceNodeChanged: resnapshot()

  function resnapshot() {
    defaultSink = Model.row(root.defaultSinkNode)
    defaultSource = Model.row(root.defaultSourceNode)

    var pb = Model.rows(root.pwNodes, "playback")
    for (var i = 0; i < pb.length; i++)
      pb[i].route = Model.routeOf(root.pwLinks, pb[i].id, "playback") || defaultSink

    var cap = Model.rows(root.pwNodes, "capture")
    for (var j = 0; j < cap.length; j++)
      cap[j].route = Model.routeOf(root.pwLinks, cap[j].id, "capture") || defaultSource

    sinks = Model.rows(root.pwNodes, "sink")
    sources = Model.rows(root.pwNodes, "source")
    playbackStreams = pb
    captureStreams = cap

    if (selectedStream && !hasStream(selectedStream.id)) selectedStream = null
  }

  function hasStream(id) {
    var all = playbackStreams.concat(captureStreams)
    for (var i = 0; i < all.length; i++) if (all[i].id === Number(id)) return true
    return false
  }

  function statusLine() {
    if (!Pipewire.ready) return strings.t("status.connecting")
    var out = defaultSink ? defaultSink.label : strings.t("status.none")
    var input = defaultSource ? defaultSource.label : strings.t("status.none")
    var streams = playbackStreams.length + captureStreams.length
    return strings.t("status.output").arg(out) + " · " +
      strings.t("status.input").arg(input) + " · " +
      strings.t("status.streams").arg(streams)
  }

  // A read is often in flight when the user clicks. Never drop the click:
  // keep the newest user action and start it as soon as the current run ends.
  property var queuedAction: null

  function runCtl(action, args) {
    if (ctl.running) {
      if (action !== "graph") queuedAction = { action: action, args: args }
      return
    }
    startCtl(action, args)
  }

  function startCtl(action, args) {
    pendingAction = action
    if (action === "graph") root.lastGraphRefreshMs = Date.now()
    statusText = strings.t("busy")
    errorText = ""
    ctl.command = [helperPath, action].concat(args)
    ctl.start()
  }

  function refreshGraph() { runCtl("graph", []) }

  readonly property bool graphBusy: graphLoader.item ? graphLoader.item.dragging : false
  property double lastGraphRefreshMs: 0

  // Topology changes arrive as native Pipewire events. Debounce them so a
  // burst of node/link changes causes one graph read, not one per signal, and
  // keep automatic reads to at most one per second. A refresh mid-drag would
  // replace the node the pointer is holding.
  function scheduleGraphRefresh() {
    if (!(root.graphOpen || root.popupOpen) || root.graphBusy) return
    var wait = Math.max(200, 1000 - (Date.now() - root.lastGraphRefreshMs))
    graphDebounce.interval = wait
    graphDebounce.restart()
  }

  function takeGraph(text) {
    var data
    try { data = JSON.parse(text) }
    catch (e) { errorText = strings.t("badGraph"); return }
    if (!data || !Array.isArray(data.nodes) || !Array.isArray(data.links)) {
      errorText = strings.t("badGraph")
      return
    }
    var managed = []
    if (Array.isArray(data.managed)) {
      for (var i = 0; i < data.managed.length && managed.length < 64; i++) {
        var m = data.managed[i]
        if (!m || typeof m !== "object") continue
        managed.push({
          id: String(m.id || "").slice(0, 20),
          description: Model.safeLabel(m.description || m.name, 100),
          "class": Model.safeLabel(m["class"], 60)
        })
      }
    }
    graph = {
      nodes: data.nodes.slice(0, 64),
      links: data.links.slice(0, 128),
      managed: managed
    }
    if (graphLoader.item) graphLoader.item.applyGraph(graph)
  }

  function refreshPresetList() { presetList = Model.presetList(presetsData) }

  function boundedStoreValue(value) {
    if (!value || typeof value !== "object" || value.version !== 1
        || !value.presets || typeof value.presets !== "object") {
      return ({ version: 1, presets: ({}) })
    }
    return { version: 1, presets: value.presets }
  }

  function clonePresets() {
    var next = boundedStoreValue(presetsData)
    var copy = {}
    for (var key in next.presets) copy[key] = next.presets[key]
    return { version: 1, presets: copy }
  }

  function savePreset(name) {
    var display = Model.safeLabel(name, 40)
    if (!display) { errorText = strings.t("preset.enterName"); return }
    pendingPresetName = display
    pendingPresetKey = Model.presetKey(display)
    runCtl("snapshot", [])
  }

  function takeSnapshot(text) {
    var data
    try { data = JSON.parse(text) }
    catch (e) { errorText = strings.t("badSnapshot"); statusText = strings.t("ready"); return }
    if (!data || data.version !== 1 || !Array.isArray(data.links) || data.links.length > 128
        || !Array.isArray(data.virtualNodes) || !data.defaults || typeof data.defaults !== "object") {
      errorText = strings.t("badSnapshot")
      statusText = strings.t("ready")
      return
    }
    var next = clonePresets()
    next.presets[pendingPresetKey] = {
      name: pendingPresetName,
      savedAt: Date.now(),
      snapshot: data
    }
    pendingStoreAction = "save"
    pendingStoreValue = next
    presetsStore.write(next)
  }

  function applyPreset(key) {
    var entry = presetsData && presetsData.presets ? presetsData.presets[key] : null
    if (!entry) { errorText = strings.t("preset.missing"); return }
    pendingPresetName = Model.safeLabel(entry.name || key, 40) || key
    pendingPresetKey = key
    runCtl("apply-snapshot", [String(key).slice(0, 40)])
  }

  function deletePreset(key) {
    var entry = presetsData && presetsData.presets ? presetsData.presets[key] : null
    if (!entry) { errorText = strings.t("preset.missing"); return }
    pendingPresetName = Model.safeLabel(entry.name || key, 40) || key
    pendingPresetKey = key
    var next = clonePresets()
    delete next.presets[key]
    pendingStoreAction = "delete"
    pendingStoreValue = next
    presetsStore.write(next)
  }

  function takeStore(result) {
    if (result.op === "read") {
      if (result.state === "ok") {
        presetsData = boundedStoreValue(result.value)
        refreshPresetList()
      } else if (result.state === "missing") {
        presetsData = ({ version: 1, presets: ({}) })
        refreshPresetList()
      } else {
        var readDetail = String(result.reason || "").slice(0, 200)
        errorText = result.state + (readDetail ? ": " + readDetail : "")
      }
      return
    }
    if (result.op === "write") {
      var action = pendingStoreAction
      if (result.state === "ok") {
        if (pendingStoreValue) presetsData = pendingStoreValue
        pendingStoreValue = null
        refreshPresetList()
        statusText = action === "delete"
          ? strings.t("preset.deleted").arg(pendingPresetName)
          : strings.t("preset.saved").arg(pendingPresetName)
        errorText = ""
      } else {
        var writeDetail = String(result.reason || "").slice(0, 200)
        errorText = result.state + (writeDetail ? ": " + writeDetail : "")
        statusText = strings.t("ready")
        pendingStoreValue = null
      }
      pendingStoreAction = ""
    }
  }

  function finish(result) {
    var action = pendingAction
    var next = queuedAction
    queuedAction = null

    if (result.state !== "ok") {
      var detail = String(result.reason || result.stdout || "").slice(0, 200)
      errorText = result.state + (detail ? ": " + detail : "")
      statusText = strings.t("ready")
      if (!next && action === "apply-snapshot" && (root.popupOpen || root.graphOpen))
        root.scheduleGraphRefresh()
    } else if (action === "snapshot") {
      takeSnapshot(String(result.stdout || ""))
    } else if (action === "apply-snapshot") {
      var skippedMatch = String(result.stdout || "").match(/skipped=([0-9]+)/)
      var skipped = skippedMatch ? Number(skippedMatch[1]) : 0
      statusText = skipped > 0
        ? strings.t("preset.loadedPartial").arg(pendingPresetName).arg(skipped)
        : strings.t("preset.loaded").arg(pendingPresetName)
      errorText = ""
      if (!next && (root.popupOpen || root.graphOpen)) root.refreshGraph()
    } else if (action === "graph") {
      root.lastGraphRefreshMs = Date.now()
      takeGraph(String(result.stdout || ""))
      // takeGraph leaves errorText set when the payload was unusable.
      if (errorText === "") statusText = strings.t("ready")
    } else {
      if (action === "create-node") {
        var parts = String(result.stdout || "").trim().split(/\s+/)
        statusText = parts.length >= 3
          ? strings.t("created").arg(parts[2]) : strings.t("createdGeneric")
      } else {
        statusText = strings.t("ready")
      }
      errorText = ""
      // Re-read immediately for a topology change so the canvas shows the
      // new or removed virtual device at once. If another action is queued,
      // let it finish first; its own branch refreshes after that.
      if (!next && (root.popupOpen || root.graphOpen)) {
        if (action === "create-node" || action === "destroy") root.refreshGraph()
        else root.scheduleGraphRefresh()
      }
    }

    if (next) startCtl(next.action, next.args)
  }

  function setDefaultSink(row) {
    if (!row) return
    var node = Model.nodeById(root.pwNodes, row.id)
    if (node) Pipewire.preferredDefaultAudioSink = node
    runCtl("default", [String(row.id)])
  }

  function setDefaultSource(row) {
    if (!row) return
    var node = Model.nodeById(root.pwNodes, row.id)
    if (node) Pipewire.preferredDefaultAudioSource = node
    runCtl("default", [String(row.id)])
  }

  function chooseStream(row) {
    selectedStream = (selectedStream && selectedStream.id === row.id) ? null : row
  }

  function moveStream(target) {
    if (!selectedStream || !target) return
    runCtl(selectedStream.kind === "playback" ? "move-output" : "move-input",
      [String(selectedStream.id), target.name])
    selectedStream = null
  }

  function openGraph() {
    popupOpen = false
    graphOpen = true
    statusText = ""
    errorText = ""
    presetsStore.read()
    refreshGraph()
  }

  function closeGraph() { graphOpen = false }

  function close() { popupOpen = false }

  Store {
    id: presetsStore
    pluginId: "io.github.ekollof.piperoute"
    name: "presets.json"
    maxBytes: 1048576
    schema: ({
      type: "object",
      required: ["version", "presets"],
      additionalProperties: false,
      properties: {
        version: { type: "integer", minimum: 1, maximum: 1 },
        presets: { type: "object", maxProperties: 32 }
      }
    })
    onFinished: result => root.takeStore(result)
  }

  Run {
    id: ctl
    command: []
    // The helper reads the same Store file when applying a preset; pass the
    // state base when one is configured so it finds the same directory.
    environment: Quickshell.env("XDG_STATE_HOME") ? ({ XDG_STATE_HOME: Quickshell.env("XDG_STATE_HOME") }) : ({})
    deadlineMs: 12000
    // pw-dump on a busy graph is larger than the block's 64 KiB default, and
    // a truncated JSON document would make the canvas fail to parse. The
    // helper also caps what it emits (MAX_GRAPH_BYTES).
    maxBytes: 8388608
    keepBytes: 1048576
    onFinished: result => root.finish(result)
  }

  Connections {
    target: Pipewire.nodes
    function onValuesChanged() { root.resnapshot(); root.scheduleGraphRefresh() }
  }
  Connections {
    target: Pipewire.linkGroups
    function onValuesChanged() { root.scheduleGraphRefresh() }
  }

  Timer {
    id: graphDebounce
    interval: 200
    repeat: false
    onTriggered: {
      if ((root.graphOpen || root.popupOpen) && !ctl.running && !root.graphBusy)
        root.refreshGraph()
    }
  }

  // Safety net for changes the native PipeWire model does not signal (for
  // example a new null sink made by another client). The event path above is
  // what makes ordinary changes appear immediately.
  Timer {
    interval: 5000
    repeat: true
    running: root.popupOpen || root.graphOpen
    onTriggered: if (!ctl.running) root.refreshGraph()
  }

  Loader {
    id: graphLoader
    source: Qt.resolvedUrl("GraphCanvas.qml")
    onLoaded: {
      item.screen = Qt.binding(function() { return root.QsWindow.window ? root.QsWindow.window.screen : null })
      item.opened = Qt.binding(function() { return root.graphOpen })
      item.statusText = Qt.binding(function() { return root.statusText })
      item.errorText = Qt.binding(function() { return root.errorText })
      item.presets = Qt.binding(function() { return root.presetList })
      item.applyGraph(root.graph)
    }
    Connections {
      target: graphLoader.item
      function onCloseRequested() { root.closeGraph() }
      function onRefreshRequested() { root.refreshGraph() }
      function onPresetsRequested() { root.presetsStore.read() }
      function onSavePresetRequested(name) { root.savePreset(name) }
      function onLoadPresetRequested(key) { root.applyPreset(key) }
      function onDeletePresetRequested(key) { root.deletePreset(key) }
      function onActionRequested(action, args) { root.runCtl(action, args) }
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.vertical ? "󰌘" : ("󰌘 " + (root.defaultSink ? root.defaultSink.short : "…"))
    tooltipText: root.statusLine() + "\n" + strings.t("tooltip")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton) root.openGraph()
      else if (mouseButton === Qt.RightButton) {
        root.graphOpen = false
        root.errorText = ""
        root.popupOpen = !root.popupOpen
        if (root.popupOpen) { presetsStore.read(); root.refreshGraph() }
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(420)
    contentHeight: popup.fittedContentHeight(Math.min(620, column.implicitHeight))

    Flickable {
      id: scroller
      anchors.fill: parent
      clip: true
      contentWidth: width
      contentHeight: column.implicitHeight
      focus: true

      Keys.onPressed: event => {
        if (event.key === Qt.Key_Escape) { root.close(); event.accepted = true }
      }

      Column {
        id: column
        width: scroller.width
        spacing: Style.space(3)

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: strings.t("title")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.statusText + (root.errorText ? "  ·  " + root.errorText : "")
          color: root.errorText ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.4)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Button {
          width: parent.width
          iconText: "󰌘"
          text: strings.t("action.openGraph")
          onClicked: root.openGraph()
        }

        PanelSectionHeader {
          width: parent.width
          text: strings.t("section.presets").arg(root.presetList.length)
        }
        Text {
          width: parent.width
          visible: root.presetList.length === 0
          textFormat: Text.PlainText
          text: strings.t("preset.none")
          color: Qt.darker(Commons.Color.popups.text, 1.5)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
        Repeater {
          model: root.presetList
          delegate: Item {
            width: scroller.width
            height: Math.max(presetRowText.implicitHeight, presetLoadBtn.implicitHeight, presetDeleteBtn.implicitHeight)
            Text {
              id: presetRowText
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - presetLoadBtn.width - presetDeleteBtn.width - Style.space(12)
              textFormat: Text.PlainText
              elide: Text.ElideRight
              text: modelData.name + "  ·  " + strings.t("preset.links").arg(modelData.links)
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
            Button {
              id: presetLoadBtn
              anchors.right: presetDeleteBtn.left
              anchors.rightMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("action.loadPreset")
              onClicked: root.applyPreset(modelData.key)
            }
            Button {
              id: presetDeleteBtn
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰅙"
              tooltipText: strings.t("action.deletePreset")
              onClicked: root.deletePreset(modelData.key)
            }
          }
        }

        PanelSectionHeader {
          width: parent.width
          text: strings.t("section.managed").arg(root.graph.managed ? root.graph.managed.length : 0)
        }
        Repeater {
          model: root.graph.managed || []
          delegate: Item {
            width: scroller.width
            height: Math.max(nodeText.implicitHeight, removeBtn.implicitHeight)
            Text {
              id: nodeText
              anchors.left: parent.left
              anchors.right: removeBtn.left
              anchors.rightMargin: Style.space(4)
              textFormat: Text.PlainText
              elide: Text.ElideRight
              text: modelData.description + "  (" + modelData["class"] + ")"
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
            Button {
              id: removeBtn
              anchors.right: parent.right
              iconText: "󰅙"
              tooltipText: strings.t("action.destroy")
              onClicked: root.runCtl("destroy", [modelData.id])
            }
          }
        }
        Row {
          width: parent.width
          spacing: Style.space(4)
          Button {
            text: strings.t("action.createSink")
            onClicked: root.runCtl("create-node", ["sink"])
          }
          Button {
            text: strings.t("action.createSource")
            onClicked: root.runCtl("create-node", ["source"])
          }
        }

        PanelSectionHeader { width: parent.width; text: strings.t("section.outputs") }
        Repeater {
          model: root.sinks
          delegate: Button {
            width: scroller.width
            leftAlign: true
            iconText: "󰓃"
            text: modelData.label
            selected: root.defaultSink && root.defaultSink.id === modelData.id
            onClicked: root.setDefaultSink(modelData)
          }
        }

        PanelSectionHeader { width: parent.width; text: strings.t("section.inputs") }
        Repeater {
          model: root.sources
          delegate: Button {
            width: scroller.width
            leftAlign: true
            iconText: "󰍬"
            text: modelData.label
            selected: root.defaultSource && root.defaultSource.id === modelData.id
            onClicked: root.setDefaultSource(modelData)
          }
        }

        PanelSectionHeader { width: parent.width; text: strings.t("section.playback") }
        Repeater {
          model: root.playbackStreams
          delegate: Button {
            width: scroller.width
            leftAlign: true
            iconText: "󱀞"
            text: modelData.label + "  →  " + (modelData.route ? modelData.route.label : strings.t("status.none"))
            selected: root.selectedStream && root.selectedStream.id === modelData.id
            onClicked: root.chooseStream(modelData)
          }
        }

        PanelSectionHeader { width: parent.width; text: strings.t("section.capture") }
        Repeater {
          model: root.captureStreams
          delegate: Button {
            width: scroller.width
            leftAlign: true
            iconText: "󰍬"
            text: modelData.label + "  ←  " + (modelData.route ? modelData.route.label : strings.t("status.none"))
            selected: root.selectedStream && root.selectedStream.id === modelData.id
            onClicked: root.chooseStream(modelData)
          }
        }

        PanelSectionHeader {
          width: parent.width
          visible: root.selectedStream !== null
          text: root.selectedStream ? strings.t("section.routeTo").arg(root.selectedStream.label) : ""
        }
        Repeater {
          model: root.selectedStream && root.selectedStream.kind === "playback" ? root.sinks : root.sources
          delegate: Button {
            width: scroller.width
            leftAlign: true
            iconText: root.selectedStream && root.selectedStream.kind === "playback" ? "󰓃" : "󰍬"
            text: modelData.label
            onClicked: root.moveStream(modelData)
          }
        }
      }
    }
  }
}
