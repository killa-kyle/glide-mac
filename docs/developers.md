# Build and extend Glide

These instructions cover the current source. For the Mac download, [start here](../README.md).

## Build from source

With Xcode and the macOS 26 SDK installed, clone with submodules and build.

```sh
git clone --recurse-submodules https://github.com/killa-kyle/glide-mac.git
cd glide-mac
./build.sh
```

The build compiles [GlideKit](https://github.com/killa-kyle/GlideKit) into
the app executable. Set `GLIDE_OUTPUT` to an empty output directory and
`GLIDE_MODULE_CACHE` to a compiler cache directory if desired.

## Use your own streaming engine

In Glide, choose **Bring your own → GlideKit streaming**
in the model picker. Enable Auto, enter the server URL and model ID, and
supply a bearer key only if your server requires one. Remote servers use
`wss://`. A local server can use `ws://127.0.0.1` with a port. This option
does not use your ChatGPT credentials.

The server must implement the [GlideKit engine protocol](https://github.com/killa-kyle/GlideKit#streaming-desktop-engine).
It receives the task, approved app context and command receipts. Enable
window images only if you want the server to see the entire selected window.
During automatic sharing, updated images can arrive while a decision is
pending. Glide validates the returned command locally before acting.

## Use a streaming Chat Completions endpoint

In Glide, choose **Bring your own → Streaming Chat
Completions** and enable Auto. Enter the full HTTPS Chat Completions URL,
model ID and any required API key. Local HTTP is limited to 127.0.0.1.
No separate GlideKit server is required. Select a model that streams SSE
and follows a JSON schema in the prompt. Enable images only for a vision
model you trust with the selected windows.

Glide sends approved context and action results to that endpoint. A changed
view can cancel a pending answer and start another billable request.
This option uses the key you provide, independently of ChatGPT sign-in.

## Accessibility setup

After connecting, choose **Open Accessibility**. If Glide is missing from the
list, drag its icon from the setup window into the list or use **+** to select
Glide.app. Turn on Glide and approve the change in macOS. The guide closes
when access is confirmed. If you chose **Set Up Later**, right-click the
composer and choose **Set Up Accessibility…** to return.

Drag the Glide icon in the composer to snap it to the left, center or right
of the top or bottom edge. Glide remembers the display and position.

Hover over a reply and click **×** to dismiss it. With the composer focused
and idle, Escape dismisses the reply too. Your conversation stays available.

## Use Glide with an MCP host

Included in the Glide download. The host launches
the bundled executable over standard input and output. Use your actual install path.

```json
{
  "mcpServers": {
    "glide": {
      "command": "/Applications/Glide.app/Contents/MacOS/Glide",
      "args": ["--mcp"]
    }
  }
}
```

The host provides intelligence. Glide skips desktop sign-in and exposes
`glide_chat`, `glide_computer` and `glide_validate`. Use a trusted host because
tool results can include content from approved windows. macOS permissions still apply.

### Review once for a trusted host

With **Auto-select apps** and **Full access** enabled in Glide, the first
window review offers **Trust TEAM/identifier** for an eligible signed launcher.
Verify the team and signing identifier before choosing it. This permits that
host to read text and images and control eligible apps, including sending
and deleting, across tasks and future connections. Only one host is remembered.
Glide verifies the direct parent process on the Mac. A wrapper can change that
identity. Do not trust a shared scripting interpreter. MCP client names and
model instructions cannot grant access.

**Allow for session** still covers only reviewed apps in the current connection.
**Stop** or **Close** pauses trusted access on that connection. Normal desktop
input between calls retires old window observations. To revoke future access,
choose **Forget trusted host** in Glide’s approval settings. Switching off
Auto-select or Full access suspends inheritance. With system shortcuts enabled, a trusted host can navigate and search with Spotlight
without another review. Screenshots, system changes and file selection still require
separate review. macOS permissions and changed-window checks still apply.

Glide cannot infer the active approval mode of an individual conversation
from a standard MCP request. The host enforces its own tool-call policy.

[Follow launch through execution](architecture.md) · [Test the stdio connection](../Tests/mcp_stdio.py)
