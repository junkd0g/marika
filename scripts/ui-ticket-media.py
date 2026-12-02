#!/usr/bin/env python3
"""Verify ticket attachments, native preview and removal across restart."""
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid
import wave

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="marika-ticket-media-"))
data = root / "data"
data.mkdir()
image = root / "Login screenshot.png"
image.write_bytes(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAACAAAAAYCAIAAAAUMWhjAAAAKklEQVR4nGMw6P9PU8QwasGoBaMWjFpAhAX/CwNoikYtGLVg1IJRC4hAAMf9PUzpwlwdAAAAAElFTkSuQmCC"))
audio = root / "Voice note.wav"
with wave.open(str(audio), "wb") as file:
    file.setparams((1, 2, 8000, 0, "NONE", "not compressed"))
    file.writeframes(bytes(16000))
personal = "00000000-0000-0000-0000-000000000001"
ticket = str(uuid.uuid4()).upper()
date = "2026-11-21T11:00:00Z"
workspace = data / "workspace.json"
workspace.write_text(json.dumps(dict(
    spaces=[dict(id=personal, name="Personal", section="Tickets", tickets=[
        dict(id=ticket, key="PERSON-1", title="Login issue", body="After refresh", status="To Do",
             priority="Medium", kind="Bug", assignee="", archived=False, createdAt=date, updatedAt=date)
    ])],
    selectedSpaceID=personal,
)))


def step(op, **values):
    return dict(op=op, **values)


def run(name, steps):
    driver, log = root / (name + ".json"), root / (name + ".log")
    driver.write_text(json.dumps([step("wait", seconds=1), step("size", width=1100, height=800),
                                  step("clickMarker", name="space-ticket-" + ticket), *steps, step("quit")]))
    with log.open("w") as output:
        result = subprocess.run([str(repo / ".build/debug/Marika")], cwd=repo,
                                env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(driver), MARIKA_DEMO="1"),
                                stdout=output, stderr=subprocess.STDOUT, timeout=45)
    assert result.returncode == 0 and "[driver] FAILED" not in log.read_text(), log.read_text()


run("attach", [step("assertMarker", name="ticket-media-add"),
               step("ticketMediaImport", path=str(image)), step("ticketMediaImport", path=str(audio)),
               step("wait", seconds=0.25), step("shot", path=str(root / "ticket-details.png"), sheet=True)])
attachments = json.loads(workspace.read_text())["spaces"][0]["tickets"][0]["media"]
assert [item["kind"] for item in attachments] == ["image", "audio"], attachments
assert (data / "ticket-media" / (attachments[0]["id"] + ".png")).read_bytes() == image.read_bytes()
image.unlink()
run("preview", [
    step("clickMarker", name="ticket-media-preview-" + attachments[0]["id"]),
    step("assertMarker", name="ticket-media-preview-sheet"),
    step("clickMarker", name="ticket-media-preview-done"),
    step("clickMarker", name="ticket-media-preview-" + attachments[1]["id"]),
    step("assertMarker", name="ticket-media-preview-sheet"),
    step("clickMarker", name="ticket-media-preview-done"),
    step("clickMarker", name="ticket-media-remove-" + attachments[0]["id"]),
    step("assertMarker", name="ticket-media-preview-" + attachments[0]["id"], present=False),
])
assert json.loads(workspace.read_text())["spaces"][0]["tickets"][0]["media"] == attachments[1:]
print("Ticket media attachments, restart, native previews and removal passed. Logs:", root)
