"""Launch the built app like an MCP host. No account, desktop access or model required."""
import json
import selectors
import subprocess
import sys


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
            app.stdin.close()
            assert app.wait(timeout=10) == 0
            assert not app.stdout.read().strip()
        finally:
            if app.poll() is None:
                app.kill()
    print("MCP startup, tools, valid and invalid actions, and EOF shutdown passed")


if __name__ == "__main__":
    check(sys.argv[1])
