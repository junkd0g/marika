#!/usr/bin/env python3
"""Native iPhone development UI fixtures; no real device or account operations."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="marika-iphone-ui-"))
data, project = root / "data", root / "Studio"
data.mkdir(); project.mkdir()
pid, sid = [str(uuid.uuid4()).upper() for _ in range(2)]
date = "2026-11-30T12:00:00Z"
(data / "workspace.json").write_text(json.dumps(dict(
    preferences=dict(defaultAgent="codex", defaultMode="ask", claudeBilling="subscription", welcomeCompleted=True),
    projects=[dict(id=pid, name="Studio", path=str(project), conversationSessionID=sid)],
    sessions=[dict(id=sid, projectID=pid, agent="codex", title="Project chat", mode="ask", createdAt=date, updatedAt=date)])))
def step(op, **kw): return dict(op=op, **kw)
def run(name, steps):
    script, log = root / (name + ".json"), root / (name + ".log")
    script.write_text(json.dumps(steps))
    with log.open("w") as output:
        result = subprocess.run([str(repo / ".build/debug/Marika")], cwd=repo,
            env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(script), MARIKA_DEMO="1",
                     MARIKA_EDITOR_DEFAULTS_SUITE="app.marika.iphone." + uuid.uuid4().hex),
            stdout=output, stderr=subprocess.STDOUT, timeout=100)
    assert result.returncode == 0 and "[driver] FAILED" not in log.read_text(), f"{log}\n{log.read_text()[-6000:]}"
run("fixtures", [step("wait", seconds=1), step("agentsMock"), step("size", width=1240, height=860),
    step("iPhoneDevelopment", phase="empty"), step("assertMarker", name="iphone-app-workspace"),
    step("appearance", dark=True), step("wait", seconds=.3), step("shot", path=str(root / "empty-dark.png")),
    step("iPhoneDevelopment", phase="create"), step("wait", seconds=.3), step("shot", path=str(root / "build-dark.png")),
    step("size", width=900, height=640), step("appearance", dark=False), step("wait", seconds=.3), step("shot", path=str(root / "build-light.png")),
    step("iPhoneDevelopment", phase="error"), step("shot", path=str(root / "error-light.png")),
    step("size", width=1240, height=860), step("appearance", dark=True), step("wait", seconds=.3), step("shot", path=str(root / "error-dark.png")), step("quit")])
run("restore", [step("wait", seconds=1), step("agentsMock"), step("iPhoneDevelopment", phase="restore"), step("quit")])
print("iPhone creation, build, device access and persistence fixtures passed. Evidence:", root)
