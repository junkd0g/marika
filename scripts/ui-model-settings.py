#!/usr/bin/env python3
"""Check the native Models page and provider settings resolved for Chat and QA."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="marika-model-settings-"))
data = root / "data"
project = root / "Studio"
data.mkdir()
project.mkdir()
(project / "README.md").write_text("# Studio\n")
pid, sid = [str(uuid.uuid4()).upper() for _ in range(2)]
date = "2026-11-21T11:00:00Z"
(data / "workspace.json").write_text(json.dumps(dict(
    projects=[dict(id=pid, name="Studio", path=str(project), conversationSessionID=sid)],
    sessions=[dict(id=sid, projectID=pid, agent="codex", title="Studio chat", mode="ask",
                   createdAt=date, updatedAt=date)],
    selectedProjectID=pid,
)))
driver = root / "steps.json"
driver.write_text(json.dumps([
    dict(op="wait", seconds=1),
    dict(op="modelSettingsFixture"),
    dict(op="settingsWindow"),
    dict(op="assertMarker", name="model-settings-default"),
    dict(op="assertMarker", name="model-settings-qa"),
    dict(op="captureMarker", name="model-settings-default", path=str(root / "models.png")),
    dict(op="quit"),
]))
log = root / "run.log"
with log.open("w") as output:
    result = subprocess.run([str(repo / ".build/debug/Marika")], cwd=repo,
                            env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(driver),
                                     MARIKA_DEMO="1", MARIKA_SETTINGS_TAB="models"),
                            stdout=output, stderr=subprocess.STDOUT, timeout=45)
assert result.returncode == 0 and "[driver] FAILED" not in log.read_text(), f"{log}\n{log.read_text()[-5000:]}"
saved = json.loads((data / "workspace.json").read_text())
assert saved["preferences"]["modelPreferences"]["codex"] == {
    "defaultModel": "fixture-general", "workflows": {"qa": "fixture-qa"}
}
print("Model settings, Chat fallback, and QA override passed. Screenshot and logs:", root)
