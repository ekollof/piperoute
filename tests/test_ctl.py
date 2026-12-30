#!/usr/bin/python3
"""Pure tests for the control helper: no live routing is changed."""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
CTL = os.path.join(HERE, "..", "bin", "piperoute-ctl")
loader = importlib.machinery.SourceFileLoader("piperoute_ctl", CTL)
spec = importlib.util.spec_from_loader(loader.name, loader)
ctl = importlib.util.module_from_spec(spec)
loader.exec_module(ctl)

# External values are validated before they can reach an argv.
assert ctl.ID_RE.match("12345")
assert not ctl.ID_RE.match("1;wpctl set-default 80")
assert not ctl.ID_RE.match("-1")
assert ctl.ENDPOINT_RE.match("alsa_output.usb-UMC-00.pro-output-0")
assert not ctl.ENDPOINT_RE.match("sink;rm -rf /")
assert ctl.MANAGED_RE.match("pr_test_a1b2")
assert not ctl.MANAGED_RE.match("alsa_output.usb-UMC")
assert len(ctl.safe_text("A" * 500)) <= 240
assert "<" not in ctl.safe_text("<script>alert(1)</script>")
assert "&" not in ctl.safe_text("a & b")
assert "'" in ctl.safe_text("Logitech's Mic")
assert ctl.safe_text('"studio"') == '"studio"'

# Structured graph building from a pw-dump-shaped object list.
dump = [
    {"id": 10, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "alsa_output.usb-UMC", "node.description": "UMC 404HD",
        "media.class": "Audio/Sink"}}},
    {"id": 11, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "Brave", "media.class": "Stream/Output/Audio"}}},
    {"id": 12, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "Midi-Bridge", "media.class": "Midi/Bridge"}}},
    {"id": 14, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "webcam", "media.class": "Video/Source"}}},
    {"id": 15, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "bluez_midi.server", "node.description": "BLE MIDI 1",
        "media.class": "Midi/Bridge"}}},
    {"id": 20, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 10, "port.name": "playback_FL", "port.direction": "in"}}},
    {"id": 21, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 10, "port.name": "monitor_FL", "port.direction": "out"}}},
    {"id": 22, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 11, "port.name": "output_FL", "port.direction": "out"}}},
    {"id": 23, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 12, "port.name": "Midi Through: Port-0 (capture)",
        "object.path": "alsa:seq:default:client_14:capture_0",
        "port.direction": "out"}}},
    {"id": 26, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 12, "port.name": "UMC404HD 192k: MIDI 1 (playback)",
        "object.path": "alsa:seq:default:client_16:playback_0",
        "port.direction": "in"}}},
    {"id": 27, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 15, "port.name": "in", "port.direction": "in"}}},
    {"id": 28, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 15, "port.name": "out", "port.direction": "out"}}},
    {"id": 25, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 14, "port.name": "capture_1", "port.direction": "out"}}},
    {"id": 30, "type": "PipeWire:Interface:Link", "info": {"props": {
        "link.output.port": 22, "link.input.port": 20}}},
]
graph = ctl.build_graph(dump)
by_name = {n["name"]: n for n in graph["nodes"]}
assert set(by_name) == {
    "alsa_output.usb-UMC", "Brave", "14:Midi Through", "16:UMC404HD 192k", "bluez_midi.server"
}, by_name.keys()
assert "webcam" not in by_name, "video nodes stay out of the patchbay"
assert "Midi-Bridge" not in by_name, "the bridge is split into per-client boxes"
assert by_name["Brave"]["kind"] == "stream"
assert by_name["14:Midi Through"]["kind"] == "midi"
assert by_name["14:Midi Through"]["outputs"][0]["name"] == "Midi-Bridge:Midi Through: Port-0 (capture)"
assert by_name["16:UMC404HD 192k"]["inputs"][0]["name"] == "Midi-Bridge:UMC404HD 192k: MIDI 1 (playback)"
assert by_name["bluez_midi.server"]["label"] == "BLE MIDI 1"
assert by_name["bluez_midi.server"]["outputs"][0]["name"] == "bluez_midi.server:out"
assert by_name["alsa_output.usb-UMC"]["label"] == "UMC 404HD"
assert by_name["Brave"]["outputs"][0]["name"] == "Brave:output_FL"
assert by_name["alsa_output.usb-UMC"]["inputs"][0]["name"] == "alsa_output.usb-UMC:playback_FL"
assert graph["links"] == [{"id": "30", "out": "22", "in": "20"}]
assert graph["managed"] == []
assert ctl.port_by_id(dump, "20")["port.direction"] == "in"
assert ctl.port_by_id(dump, "22")["port.direction"] == "out"
assert ctl.port_by_id(dump, "999") is None

# Connecting addresses the exact port ids from the canvas, never textual
# names. Two clients may expose identical names; the id still selects one.
original_dump = ctl.dump_json
original_run = ctl.run
calls = []
ctl.dump_json = lambda: (dump, "")
ctl.run = lambda argv: (calls.append(argv) or (True, "", ""))
assert ctl.cmd_connect(["22", "20"]) == 0
assert calls[-1] == [ctl.PW_LINK, "22", "20"]
with contextlib.redirect_stdout(io.StringIO()):
    assert ctl.cmd_connect(["20", "22"]) == 1, "input-to-input is refused"
    assert ctl.cmd_connect(["999", "20"]) == 1, "unknown port is refused"
    assert ctl.cmd_connect(["Brave:output_FL", "alsa_output:playback_FL"]) == 1, "names are refused"
assert len(calls) == 1, "only the valid pair reached pw-link"
ctl.dump_json = original_dump
ctl.run = original_run

# Patch snapshots use stable endpoint identity, not session-local ids, so a
# setup can be loaded after a restart. Ambiguous endpoints refuse to guess.
snapshot = ctl.build_snapshot(dump)
assert snapshot["version"] == 1
assert snapshot["links"] == [{
    "out": {"node": "Brave", "port": "output_FL", "dir": "out",
            "mediaClass": "Stream/Output/Audio", "path": "", "app": ""},
    "in": {"node": "alsa_output.usb-UMC", "port": "playback_FL", "dir": "in",
           "mediaClass": "Audio/Sink", "path": "", "app": ""},
}], snapshot["links"]
assert snapshot["virtualNodes"] == []
assert snapshot["defaults"] == {"sink": "", "source": ""}
assert ctl.validate_snapshot(snapshot) == snapshot

with_metadata = dump + [{"id": 40, "type": "PipeWire:Interface:Metadata", "metadata": [
    {"subject": 0, "key": "default.audio.sink", "value": {"name": "alsa_output.usb-UMC"}},
    {"subject": 0, "key": "default.audio.source", "value": "mic"},
]}]
assert ctl.build_snapshot(with_metadata)["defaults"] == {
    "sink": "alsa_output.usb-UMC", "source": "mic"}

plan = ctl.plan_apply(snapshot, dump)
assert plan["desired"] == [("22", "20")]
assert plan["missing"] == [] and plan["extra"] == [] and plan["skipped"] == 0

without_stream_port = [obj for obj in dump if obj.get("id") != 22]
missing_plan = ctl.plan_apply(snapshot, without_stream_port)
assert missing_plan["desired"] == [] and missing_plan["skipped"] == 1

ambiguous_dump = dump + [
    {"id": 16, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "Brave", "media.class": "Stream/Output/Audio"}}},
    {"id": 29, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 16, "port.name": "output_FL", "port.direction": "out"}}},
]
try:
    ctl.plan_apply(snapshot, ambiguous_dump)
    raise AssertionError("ambiguous endpoint was resolved")
except ctl.SnapshotAmbiguous:
    pass

# A saved discriminator that no longer matches must make the endpoint missing,
# never fall back to a replacement client with the same node and port names.
discriminated = json.loads(json.dumps(snapshot))
discriminated["links"][0]["out"]["app"] = "brave"
discriminated["links"][0]["out"]["path"] = "Brave:output_0"
matching_dump = [
    {"id": 10, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "alsa_output.usb-UMC", "media.class": "Audio/Sink"}}},
    {"id": 20, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 10, "port.name": "playback_FL", "port.direction": "in"}}},
    {"id": 11, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "Brave", "media.class": "Stream/Output/Audio",
        "application.process.binary": "brave"}}},
    {"id": 22, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 11, "port.name": "output_FL", "port.direction": "out",
        "object.path": "Brave:output_0"}}},
    {"id": 16, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "Brave", "media.class": "Stream/Output/Audio",
        "application.process.binary": "firefox"}}},
    {"id": 29, "type": "PipeWire:Interface:Port", "info": {"props": {
        "node.id": 16, "port.name": "output_FL", "port.direction": "out",
        "object.path": "Brave:output_0"}}},
]
assert ctl.plan_apply(discriminated, matching_dump)["desired"] == [("22", "20")]
replacement_only = [obj for obj in matching_dump if obj.get("id") not in (11, 22)]
replacement_plan = ctl.plan_apply(discriminated, replacement_only)
assert replacement_plan["desired"] == [] and replacement_plan["skipped"] == 1
stale_path = json.loads(json.dumps(discriminated))
stale_path["links"][0]["out"]["path"] = "Brave:output_9"
stale_plan = ctl.plan_apply(stale_path, matching_dump)
assert stale_plan["desired"] == [] and stale_plan["skipped"] == 1

stored = {"version": 1, "presets": {"demo": {
    "name": "Demo", "savedAt": 1, "snapshot": snapshot}}}
original_read = ctl.read_presets_from_store
ctl.read_presets_from_store = lambda: (stored, "")
calls = []
ctl.run = lambda argv: (calls.append(argv) or (True, "", ""))
with contextlib.redirect_stdout(io.StringIO()):
    ctl.dump_json = lambda: (dump, "")
    assert ctl.cmd_apply_snapshot(["demo"]) == 0
    assert calls == [], "already-applied patch makes no calls"
    ctl.dump_json = lambda: ([obj for obj in dump if obj.get("id") != 30], "")
    assert ctl.cmd_apply_snapshot(["demo"]) == 0
    assert calls == [[ctl.PW_LINK, "22", "20"]]
    calls.clear()
    ctl.dump_json = lambda: (ambiguous_dump, "")
    assert ctl.cmd_apply_snapshot(["demo"]) == 1
    assert calls == [], "ambiguous endpoints are refused before any change"
ctl.read_presets_from_store = original_read
ctl.dump_json = original_dump
ctl.run = original_run

# A node this plugin created is reported as managed and tagged as virtual.
dump.append({"id": 13, "type": "PipeWire:Interface:Node", "info": {"props": {
    "node.name": "pr_node_abcd", "media.class": "Audio/Sink",
    "node.description": "pr_node_abcd"}}})
dump.append({"id": 24, "type": "PipeWire:Interface:Port", "info": {"props": {
    "node.id": 13, "port.name": "playback_FL", "port.direction": "in"}}})
managed_graph = ctl.build_graph(dump)
assert managed_graph["managed"][0]["name"] == "pr_node_abcd"
assert any(n["kind"] == "virtual" for n in managed_graph["nodes"])

# Bounded parsing of a pactl dump and the object.id -> index mapping.
pactl_raw = """Sink Input #128451
\tDriver: PipeWire
\tProperties:
\t\tapplication.name = "Brave"
\t\tnode.name = "Brave"
\t\tobject.id = "111"

Sink Input #128452
\tProperties:
\t\tnode.name = "Other"
\t\tobject.id = "222"
"""
blocks = ctl.pactl_blocks(pactl_raw, "Sink Input #")
assert [b["index"] for b in blocks] == ["128451", "128452"]
assert ctl.block_prop(blocks[0], "object.id") == "111"
assert ctl.block_prop(blocks[0], "application.name") == "Brave"

huge = "Sink Input #1\n" + ("x\n" * 10000)
assert len(ctl.pactl_blocks(huge, "Sink Input #")[0]["lines"]) <= 4000

# A pathological graph stays bounded: the canvas payload can never exceed what
# the Run block keeps, and no node carries an unbounded port list.
big = []
for node_id in range(200):
    big.append({"id": node_id, "type": "PipeWire:Interface:Node", "info": {"props": {
        "node.name": "node_%d" % node_id, "media.class": "Audio/Sink"}}})
    for port in range(60):
        big.append({"id": 1000 + node_id * 100 + port,
                    "type": "PipeWire:Interface:Port", "info": {"props": {
                        "node.id": node_id, "port.name": "p%d" % port,
                        "port.direction": "in" if port % 2 else "out"}}})
bounded = ctl.build_graph(big)
assert len(bounded["nodes"]) <= ctl.MAX_NODES
assert all(len(n["inputs"]) <= ctl.MAX_PORTS_PER_KIND for n in bounded["nodes"])
assert all(len(n["outputs"]) <= ctl.MAX_PORTS_PER_KIND for n in bounded["nodes"])
assert len(json.dumps(bounded)) < ctl.MAX_GRAPH_BYTES

print("control-helper tests passed")
