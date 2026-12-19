#!/usr/bin/env python3
"""Exercise native multi-window navigation with isolated workspace data."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--app", type=Path, help="Launch a signed debug bundle through macOS instead of running SwiftPM's binary")
arguments = parser.parse_args()
if arguments.app:
    app = arguments.app.resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    binary = (app / "Contents/MacOS/Marika").read_bytes()
    if not info["CFBundleIdentifier"].startswith("app.marika.testing.") or b"MARIKA_DRIVER" not in binary:
        parser.error("--app requires a debug bundle with a separate app.marika.testing.* identifier")

with tempfile.TemporaryDirectory(prefix="marika-windows-") as temporary:
    root = Path(temporary)
    data = root / "data"
    data.mkdir()
    spaces, projects, sessions = [], [], []
    for name in ("Studio", "Research"):
        folder = root / name
        folder.mkdir()
        space_id, project_id, session_id = [str(uuid.uuid4()) for _ in range(3)]
        spaces.append(dict(id=space_id, name=name, color="blue", section="Projects"))
        projects.append(dict(id=project_id, path=str(folder), name=name, spaceID=space_id,
                             conversationSessionID=session_id, layout=dict(showsInspector=False)))
        sessions.append(dict(id=session_id, projectID=project_id, agent="codex", title=name + " chat", mode="ask",
                             createdAt="2026-11-30T12:00:00Z", updatedAt="2026-11-30T12:00:00Z"))
    (data / "workspace.json").write_text(json.dumps(dict(projects=projects, sessions=sessions, spaces=spaces,
        selectedSpaceID=spaces[0]["id"], selectedProjectID=projects[0]["id"],
        preferences={"defaultAgent": "codex", "defaultMode": "ask", "claudeBilling": "subscription",
                     "welcomeCompleted": True})))

    screenshots = Path(os.environ.get("MARIKA_WINDOW_SCREENSHOTS", temporary))
    screenshots.mkdir(parents=True, exist_ok=True)
    driver = root / "driver.json"
    driver.write_text(json.dumps([{"op": "wait", "seconds": 1},
                                  {"op": "workspaceWindows", "directory": str(screenshots)},
                                  {"op": "workspaceFullScreen"}, {"op": "quit"}]))
    environment = dict(MARIKA_DEMO="1", MARIKA_DATA=str(data), MARIKA_DRIVER=str(driver))
    if arguments.app:
        log = root / "launch.log"
        launch = ["/usr/bin/open", "-n", "-W", "--stderr", str(log)]
        for key, value in environment.items():
            launch.extend(["--env", f"{key}={value}"])
        result = subprocess.run(launch + [str(app)], timeout=100)
        output = log.read_text() if log.exists() else ""
        print(output, end="")
        if result.returncode != 0 or "[driver] Workspace windows passed:" not in output or "[driver] FAILED" in output:
            raise SystemExit("The bundle did not pass the macOS launch and window test.")
    else:
        subprocess.run([str(repo / ".build/debug/Marika")], check=True, timeout=100,
                       env=dict(os.environ, **environment))
