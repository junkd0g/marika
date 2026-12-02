#!/usr/bin/env python3
"""Verify native ticket creation from a project chat and from the Tickets board."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="marika-agent-tickets-"))
data = root / "data"
project = root / "Studio"
data.mkdir()
project.mkdir()
(project / "README.md").write_text("# Studio\n")
space, other, pid, sid = [str(uuid.uuid4()).upper() for _ in range(4)]
date = "2026-11-21T11:00:00Z"
(data / "workspace.json").write_text(json.dumps(dict(
    spaces=[dict(id=space, name="Studio"), dict(id=other, name="Personal")],
    projects=[dict(id=pid, name="Studio", path=str(project), spaceID=space, conversationSessionID=sid)],
    sessions=[dict(id=sid, projectID=pid, agent="codex", title="Studio chat", mode="ask",
                   createdAt=date, updatedAt=date)],
    selectedSpaceID=space, selectedProjectID=pid,
)))


def step(op, **values):
    return dict(op=op, **values)


def run(name, steps):
    driver, log = root / (name + ".json"), root / (name + ".log")
    driver.write_text(json.dumps([step("wait", seconds=1), step("agentsMock"), *steps, step("quit")]))
    with log.open("w") as output:
        result = subprocess.run([str(repo / ".build/debug/Marika")], cwd=repo,
                                env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(driver), MARIKA_DEMO="1"),
                                stdout=output, stderr=subprocess.STDOUT, timeout=75)
    assert result.returncode == 0 and "[driver] FAILED" not in log.read_text(), f"{log}\n{log.read_text()[-5000:]}"


run("chat", [step("agentTicketTest"), step("assertMarker", name="space-ticket-editor")])
run("board", [
    step("clickMarker", name="space-open-tickets"),
    step("clickMarker", name="space-ticket-create-ai"),
    step("spaceContentText", name="space-ticket-ai-request", text="Create a feature ticket to export the ticket board."),
    step("clickMarker", name="space-ticket-ai-submit"),
    step("wait", seconds=1),
    step("agentsTool", name="project_create_ticket", arguments=dict(title="Export the ticket board", kind="Feature")),
])
saved = json.loads((data / "workspace.json").read_text())
tickets = saved["spaces"][0]["tickets"]
assert [ticket["title"] for ticket in tickets] == ["Keep users signed in", "Export the ticket board"], tickets
assert all(ticket["projectID"] == pid for ticket in tickets), tickets
assert tickets[0]["agentSource"]["sessionID"] == sid and tickets[1]["agentSource"]["sessionID"] != sid, tickets
assert saved["spaces"][1]["tickets"] == [], saved["spaces"][1]
print("AI ticket creation, native links, and restart passed. Logs:", root)
