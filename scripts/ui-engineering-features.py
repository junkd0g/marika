#!/usr/bin/env python3
"""Native fixture checks for Devices, Workflows and Git Hosting, without real accounts/devices."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="marika-engineering-features-"))
data, project = root / "data", root / "Studio"
data.mkdir(); project.mkdir()
(project / "README.md").write_text("# Engineering fixture\n")
subprocess.run(["git", "init", "-q", str(project)], check=True)
subprocess.run(["git", "-C", str(project), "add", "."], check=True)
subprocess.run(["git", "-C", str(project), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "Initial fixture"], check=True)
pid, sid = [str(uuid.uuid4()).upper() for _ in range(2)]
date = "2026-11-28T12:00:00Z"
(data / "workspace.json").write_text(json.dumps(dict(
    preferences=dict(defaultAgent="codex", defaultMode="ask", claudeBilling="subscription", welcomeCompleted=True),
    projects=[dict(id=pid, name="Studio", path=str(project), conversationSessionID=sid)],
    sessions=[dict(id=sid, projectID=pid, agent="codex", title="Project chat", mode="ask", createdAt=date, updatedAt=date)])))
def s(op, **kw): return dict(op=op, **kw)
def run(name, steps):
    script, log = root / (name + ".json"), root / (name + ".log")
    script.write_text(json.dumps(steps))
    with log.open("w") as out:
        process = subprocess.run([str(repo / ".build/debug/Marika")], cwd=repo,
            env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(script), MARIKA_DEMO="1", MARIKA_EDITOR_DEFAULTS_SUITE="app.marika.engineering." + uuid.uuid4().hex),
            stdout=out, stderr=subprocess.STDOUT, timeout=100)
    assert process.returncode == 0 and "[driver] FAILED" not in log.read_text(), f"{log}\n{log.read_text()[-5000:]}"
run("features", [s("wait", seconds=1), s("agentsMock", seconds=.05), s("size", width=1240, height=860),
    s("engineeringFeatures"), s("wait", seconds=.3), s("assertMarker", name="devices-workspace"),
    s("appearance", dark=True), s("wait", seconds=.3), s("shot", path=str(root / "devices-dark.png")),
    s("size", width=900, height=640), s("appearance", dark=False), s("wait", seconds=.3), s("shot", path=str(root / "devices-light.png")),
    s("engineeringFeatures", phase="workflow"), s("assertMarker", name="workflows-workspace"),
    s("shot", path=str(root / "workflows-light.png")), s("engineeringPanel", panel="Git Hosting"),
    s("assertMarker", name="hosting-workspace"), s("wait", seconds=.5), s("shot", path=str(root / "hosting-light.png")),
    s("size", width=1240, height=860), s("appearance", dark=True), s("wait", seconds=.3),
    s("shot", path=str(root / "hosting-dark.png")), s("engineeringPanel", panel="Workflows"),
    s("shot", path=str(root / "workflows-dark.png")), s("quit")])
run("restore", [s("wait", seconds=1), s("agentsMock"), s("engineeringFeatures", phase="restore"), s("quit")])
run("delivery-setup", [s("wait", seconds=1), s("deliveryCheck", phase="setup"),
    s("assertMarker", name="space-ticket-start-work"), s("clickMarker", name="space-ticket-start-work"), s("clickMarker", name="ticket-mode-Software Factory"),
    s("assertMarker", name="delivery-defaults-sheet"),
    s("captureMarker", name="delivery-defaults-sheet", path=str(root / "delivery-defaults.png")), s("quit")])
run("delivery", [s("wait", seconds=1), s("deliveryCheck", phase="prepare"),
    s("assertMarker", name="space-ticket-delivery"), s("clickMarker", name="space-ticket-delivery"),
    s("deliveryCheck"), s("assertMarker", name="ticket-factory-timeline"),
    s("shot", path=str(root / "factory-timeline.png"), sheet=True), s("quit")])
print("Device access, workflow execution/approval/isolation/recovery, hosting UI and persistence passed. Evidence:", root)
