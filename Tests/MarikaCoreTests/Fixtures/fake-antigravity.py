#!/usr/bin/env python3
"""Synthetic Antigravity ACP server. No credentials, network, or executed tools."""
import json
import os
import sys

if sys.argv[1:] == ["usage", "--json"]:
    with open(os.environ["ACP_FIXTURE_LOG"], "a") as log:
        log.write(json.dumps(dict(method="usage")) + "\n")
    print(json.dumps(dict(command=dict(data=dict(groups=[
        dict(name="Gemini", buckets=[dict(window="5h", remaining_fraction=.75, reset_time="2026-12-17T14:00:00Z")]),
        dict(name="Claude & GPT", buckets=[dict(window="weekly", remaining_fraction=.5, reset_time="2026-12-21T12:00:00Z")]),
    ])))))
    sys.exit(0)

assert sys.argv[1:3] == ["acp", "--sandbox"]
session_id = "fixture-gemini-session"
model = "gemini-fixture-flash"
mode = "auto"
pending = None


def send(**message):
    print(json.dumps(dict(jsonrpc="2.0", **message)), flush=True)


def update(event, **values):
    send(method="session/update", params=dict(
        sessionId=session_id, update=dict(sessionUpdate=event, **values)))


def config():
    def choice(value, name):
        return dict(value=value, name=name)

    return [
        dict(id="gemini-model", category="model", name="Model", type="select",
             currentValue=model, options=[dict(group="gemini", name="Gemini", options=[
                 choice("gemini-fixture-flash", "Gemini Fixture Flash"),
                 choice("gemini-fixture-pro", "Gemini Fixture Pro")])]),
        dict(id="mode", category="mode", name="Mode", type="select", currentValue=mode,
             options=[choice("default", "Default"), choice("plan", "Plan")]),
    ]


def finish(prompt, reason="end_turn"):
    send(id=prompt, result=dict(stopReason=reason, usage=dict(inputTokens=19, outputTokens=5)))


for line in sys.stdin:
    request = json.loads(line)
    assert request["jsonrpc"] == "2.0"
    with open(os.environ["ACP_FIXTURE_LOG"], "a") as log:
        log.write(line)
    method = request.get("method")
    params = request.get("params", {})
    rid = request.get("id")
    if method == "initialize":
        assert params["protocolVersion"] == 1
        send(id=rid, result=dict(protocolVersion=1, agentInfo=dict(name="fixture", version=os.environ.get("ACP_FIXTURE_VERSION", "1.2.3")),
             agentCapabilities=dict(sessionCapabilities=dict(resume={}, close={}),
                                    promptCapabilities=dict(image=True))))
    elif method in ("session/new", "session/resume"):
        if os.environ.get("ACP_FIXTURE_SIGNED_OUT") == "1":
            send(id=rid, error=dict(code=-32000, message="Authentication required"))
        else:
            if method == "session/resume":
                assert params["sessionId"] == session_id
            result = dict(configOptions=config())
            if method == "session/new":
                result["sessionId"] = session_id
            send(id=rid, result=result)
    elif method == "session/close":
        send(id=rid, result={})
    elif method == "session/set_config_option":
        if params["configId"] == "gemini-model":
            model = params["value"]
        elif params["configId"] == "mode":
            mode = params["value"]
        send(id=rid, result=dict(configOptions=config()))
    elif method == "session/prompt":
        assert mode in ("default", "plan")
        assert params["sessionId"] == session_id
        text = " ".join(block.get("text", "") for block in params["prompt"])
        if "approval" in text:
            pending = rid
            update("tool_call", toolCallId="fixture-tool", title="Print fixture text",
                   kind="execute", rawInput=dict(command="printf fixture"))
            send(id="permission", method="session/request_permission", params=dict(
                sessionId=session_id, toolCall=dict(toolCallId="fixture-tool"), options=[
                    dict(optionId="allow-always", kind="allow_always", name="Always Allow"),
                    dict(optionId="allow-once", kind="allow_once", name="Allow Once"),
                    dict(optionId="deny-once", kind="reject_once", name="Deny Once")]))
        else:
            update("agent_message_chunk", content=dict(type="text", text="Gemini "))
            update("agent_message_chunk", content=dict(type="text", text="fixture reply"))
            finish(rid)
    elif method == "session/cancel":
        if pending is not None:
            finish(pending, reason="cancelled")
            pending = None
    elif rid == "permission":
        if pending is not None:
            assert request["result"]["outcome"]["optionId"] == "allow-once"
            update("tool_call_update", toolCallId="fixture-tool", status="completed")
            update("agent_message_chunk", content=dict(type="text", text="Approved once"))
            finish(pending)
            pending = None
    elif method:
        send(id=rid, error=dict(code=-32601, message="Unexpected method: " + method))
