"""Launch the built app like an MCP host. No account, desktop access or model required."""
import json
import selectors
import subprocess
import sys
import uuid


def check(binary):
    with subprocess.Popen([binary, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True) as app, selectors.DefaultSelector() as reader:
        reader.register(app.stdout, selectors.EVENT_READ)
        def send(method, params, number=None):
            packet = dict(jsonrpc="2.0", method=method, params=params)
            if number is not None:
                packet["id"] = number
            app.stdin.write(json.dumps(packet) + "\n")
            app.stdin.flush()
            if number is None:
                return
            if not reader.select(timeout=15):
                raise TimeoutError(method)
            reply = json.loads(app.stdout.readline())
            assert reply["jsonrpc"] == "2.0" and reply["id"] == number, reply
            return reply["result"]

        try:
            hello = send("initialize", dict(protocolVersion="2025-06-18", capabilities={},
                         clientInfo=dict(name="stdio-check", version="1")), 1)
            assert hello["serverInfo"]["name"] == "glide"
            send("notifications/initialized", {})
            tools = send("tools/list", {}, 2)["tools"]
            assert {"glide_chat", "glide_computer", "glide_validate"} <= {tool["name"] for tool in tools}
            for i, (action, state) in enumerate([("press command+f", "valid"),
                                                 ("unsupported-operation", "invalid")], 3):
                args = {"targets": [{"app": "TextEdit", "actions": action}]}
                result = send("tools/call", dict(name="glide_validate", arguments=args), i)
                assert result["structuredContent"]["state"] == state, result
                assert result["isError"] == (state == "invalid")
            for i, (text, valid) in enumerate([
                ("a"*401, True), ("é"*250+"\nthen click Done", True),
                ("a"*5993, True), ("a"*5994, False), ("é"*2997, False)
            ], 20):
                args = {"targets": [{"app": "TextEdit", "actions": 'type "' + text + '"'}]}
                result = send("tools/call", dict(name="glide_validate", arguments=args), i)
                receipt = result["structuredContent"]
                if valid:
                    assert receipt["state"] == "valid" and receipt["total"] == 1, receipt
                else:
                    assert receipt["reason"] == "actions_too_large" and receipt["completed"] == 0, receipt
            # The fresh host has never issued these observation IDs. A stale
            # first call must retire the entire group, even for late arrivals.
            for batch, expected in [(0, "stale"), (1, "out_of_order")]:
                target = dict(app="TextEdit", actions="press tab", observationID=str(uuid.uuid4()))
                params = dict(name="glide_computer", _meta={"glide/independentFrom": 0},
                              arguments=dict(batch=batch, includeState=True, targets=[target]))
                result = send("tools/call", params, 10 + batch)
                content = result["structuredContent"]
                assert content["state"] == expected and content["nextBatch"] == 1, content
                assert content["completed"] == 0 and result["isError"]
            app.stdin.close()
            assert app.wait(timeout=10) == 0
            assert not app.stdout.read().strip()
        finally:
            if app.poll() is None:
                app.kill()
    print("MCP startup, tools, valid and invalid actions, stale group retirement and EOF shutdown passed")


if __name__ == "__main__":
    check(sys.argv[1])
