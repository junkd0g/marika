#!/usr/bin/env python3
"""Exercise local usage history, period controls, appearance, and restart without AI calls."""
import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

repo = Path(__file__).resolve().parents[1]
root = Path(tempfile.mkdtemp(prefix="marika-usage-"))
data, project = root / "data", root / "Studio"
(data / "transcripts").mkdir(parents=True)
project.mkdir()
(project / "README.md").write_text("# Usage fixture\n")
space = "00000000-0000-0000-0000-000000000001"
pid, codex, claude = [str(uuid.uuid4()).upper() for _ in range(3)]
now = dt.datetime.now(dt.timezone.utc)
def date(days):
    return (now - dt.timedelta(days=days)).isoformat(timespec="seconds").replace("+00:00", "Z")
sessions = [dict(id=sid, projectID=pid, agent=agent, title=title, mode="ask",
                 createdAt=date(40), updatedAt=date(0)) for sid, agent, title in
            [(codex, "codex", "Build the dashboard"), (claude, "claude", "Review the dashboard")]]
(data / "workspace.json").write_text(json.dumps(dict(
    spaces=[dict(id=space, name="Personal", section="Usage")], selectedSpaceID=space,
    preferences=dict(defaultAgent="codex", defaultMode="ask", claudeBilling="subscription", welcomeCompleted=True),
    projects=[dict(id=pid, path=str(project), name="Studio", spaceID=space, conversationSessionID=codex)],
    sessions=sessions)))
for sid, agent, title in [(codex, "codex", "gpt-5.4"), (claude, "claude", "claude-sonnet-4-6")]:
    items = []
    for i, days in enumerate([40, 12, 8, 4, 2, 1]):
        amount = dict(model=title, inputTokens=(i + 1) * 4000, outputTokens=(i + 1) * 420, cachedInputTokens=(i + 1) * 2000)
        if agent == "claude":
            amount["costUSD"] = (i + 1) * 0.12
        items.append(dict(id=str(uuid.uuid4()), date=date(days), content={"turnEnd": {"_0": dict(
            outcome="completed", inputTokens=amount["inputTokens"], outputTokens=amount["outputTokens"],
            usage=dict(agent=agent, conversationID=sid, model=title, models=[amount], cumulative=False))}}))
    (data / "transcripts" / (sid + ".json")).write_text(json.dumps(items))

def step(op, **kw): return dict(op=op, **kw)
def run(name, steps):
    script, log = root / (name + ".json"), root / (name + ".log")
    script.write_text(json.dumps(steps))
    with log.open("w") as output:
        result = subprocess.run([str(repo / ".build/debug/Marika")], cwd=repo,
            env=dict(os.environ, MARIKA_DATA=str(data), MARIKA_DRIVER=str(script), MARIKA_DEMO="1",
                     MARIKA_EDITOR_DEFAULTS_SUITE="app.marika.usage." + uuid.uuid4().hex),
            stdout=output, stderr=subprocess.STDOUT, timeout=65)
    assert result.returncode == 0 and "[driver] FAILED" not in log.read_text(), f"{log}\n{log.read_text()[-5000:]}"

run("dashboard", [step("wait", seconds=1), step("agentsMock"),
    step("usageAccountsFixture", agents=["codex", "claude", "gemini"]), step("size", width=1240, height=860),
    step("clickMarker", name="space-open-usage"), step("assertMarker", name="usage-total-turns-10"),
    step("assertMarker", name="sidebar-account-limit-codex"), step("assertMarker", name="account-limit-claude"),
    step("assertMarker", name="account-limit-gemini"),
    step("usageAccountsFixture", agents=["codex", "claude"]),
    step("assertMarker", name="sidebar-account-limit-gemini", present=False),
    step("assertMarker", name="account-limit-gemini", present=False), step("assertMarker", name="account-limit-claude"),
    step("appearance", dark=True), step("shot", path=str(root / "usage-dark.png")),
    step("appearance", dark=False), step("wait", seconds=.3), step("shot", path=str(root / "usage-light.png")),
    step("clickMarker", name="usage-period", fraction=.125), step("assertMarker", name="usage-total-turns-6"),
    step("clickMarker", name="usage-period", fraction=.875), step("assertMarker", name="usage-total-turns-12"),
    step("clickMarker", name="usage-measure", fraction=.5),
    step("size", width=900, height=640), step("appearance", dark=True),
    step("wait", seconds=.3), step("shot", path=str(root / "usage-compact-dark.png")), step("appearance", dark=False), step("wait", seconds=.3),
    step("shot", path=str(root / "usage-compact-light.png")), step("quit")])
run("restart", [step("wait", seconds=1), step("agentsMock"), step("assertMarker", name="usage-dashboard"),
    step("assertMarker", name="usage-total-turns-10"), step("quit")])
run("account-popover", [step("wait", seconds=1), step("agentsMock"),
    step("usageAccountsFixture", agents=["codex", "claude", "gemini"]), step("newSession"),
    step("size", width=900, height=640), step("assertMarker", name="usage-dashboard", present=False),
    step("clickMarker", name="sidebar-account-limit-codex"), step("assertMarker", name="account-limit-codex"),
    step("assertMarker", name="account-limit-gemini"), step("quit")])
print("Signed-in account limits, sidebar popover, usage history, period filters, appearance, and restart passed. Screenshots:", root)
