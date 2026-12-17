#!/usr/bin/env python3
"""Exercise Pocket authorization, chat routing and desktop pairing controls with isolated data."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="marika-pocket-settings-"))
data, project = root / "data", root / "Project"
data.mkdir(); project.mkdir()
pid, sid = [str(uuid.uuid4()) for _ in range(2)]
(data / "workspace.json").write_text(json.dumps({
    "preferences": {"defaultAgent": "codex", "defaultMode": "ask", "claudeBilling": "subscription", "welcomeCompleted": True},
    "projects": [{"id": pid, "name": "Pocket workspace", "path": str(project), "conversationSessionID": sid}],
    "sessions": [{"id": sid, "projectID": pid, "agent": "codex", "title": "Pocket QA", "mode": "ask", "createdAt": "2026-11-30T12:00:00Z", "updatedAt": "2026-11-30T12:00:00Z"}]}))
check = {"op": "pocketCheck", "host": "127.0.0.1", "path": str(root / "pairing-link")}
if "--relay" in sys.argv:
    check["phase"] = "relay"
steps = [{"op": "wait", "seconds": 1}, {"op": "agentsMock", "seconds": .1},
    check, {"op": "settingsWindow"},
    {"op": "appearance", "dark": True}, {"op": "wait", "seconds": 2},
    {"op": "shot", "window": "Pocket", "path": str(root / "settings-dark.png")},
    {"op": "appearance", "dark": False}, {"op": "wait", "seconds": 2},
    {"op": "shot", "window": "Pocket", "path": str(root / "settings-light.png")}, {"op": "appearance", "dark": True}, {"op": "wait", "seconds": 2}, {"op": "shot", "window": "Pocket", "path": str(root / "settings-dark-settled.png")}, {"op": "quit"}]
script = root / "driver.json"; script.write_text(json.dumps(steps))
with (root / "driver.log").open("w") as log:
    result = subprocess.run([str(repo / ".build/debug/Marika")], env=dict(os.environ,
        MARIKA_DATA=str(data), MARIKA_DRIVER=str(script), MARIKA_DEMO="1", MARIKA_SETTINGS_TAB="pocket"),
        stdout=log, stderr=subprocess.STDOUT, timeout=90)
text = (root / "driver.log").read_text()
assert result.returncode == 0 and "[driver] FAILED" not in text and "Pocket[540x" in text, text[-3000:]
(root / "pairing-link").unlink(missing_ok=True)
print("Pocket authorization, chat and settings UI passed:", root)
