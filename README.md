# Glide for Mac

Type or speak a task in a floating composer. Glide can inspect the apps you
choose, carry a task across windows, and show the result as text.

[Download Glide 0.5.0 for Apple silicon](https://github.com/killa-kyle/glide-mac/releases/download/v0.5.0/Glide-0.5.0-arm64.zip) · [Release notes and checksum](https://github.com/killa-kyle/glide-mac/releases/tag/v0.5.0)

<!-- glide-release-verification -->
[![VirusTotal scan on 2026-12-19 · 0 of 66 vendors flagged this ZIP](https://img.shields.io/badge/VirusTotal-0%2F66%20flagged-237960?logo=virustotal&logoColor=white)](https://www.virustotal.com/gui/file/972ef4df881a9131df76cf54fd753426ece1a4f9deb7bc8f1e4ca91034057fa7) · Scanned December 19, 2026

**SHA-256** · `Glide-0.5.0-arm64.zip`

`972ef4df881a9131df76cf54fd753426ece1a4f9deb7bc8f1e4ca91034057fa7`
<!-- /glide-release-verification -->

### Get started

1. Unzip the download and move **Glide.app** to Applications. GlideKit is
   included. You don't need Xcode, a command-line helper or a separate server.
2. Open Glide and choose **Continue with ChatGPT**. Finish signing in through
   your browser. Account and model availability apply. On supported Macs with
   Apple Intelligence enabled, you can also choose on-device planning.
3. Type a request like “Read the number in Calculator” and press Return.
   Use the microphone for voice input. Replies appear on screen.
4. Review the app and data Glide asks to use. Grant Accessibility for desktop
   control and Screen Recording for visual tasks as needed. Voice input needs
   microphone and speech recognition permission.

Requires an Apple silicon Mac with macOS 15 or later. On-device planning
requires macOS 26 or later and Apple Intelligence. This preview is ad-hoc
signed and has not been notarized by Apple. macOS may block it from opening.
Check the published SHA-256 before installing. See [Apple’s app security
guide](https://support.apple.com/en-us/102445) for details.

### Controls

- Click Glide in the Dock to show or hide the composer.
- **Window → Glide Controls** opens model, voice, conversation and task controls.
- **Glide → Settings** manages approvals. Review is the default.
- **Session → Debug Log** opens live activity and optional timing details.
  The activity view can contain task text. Closing the log clears it.
- Press Escape in Glide to stop. Already delivered actions may remain.

Signing in stores a session in the Mac login Keychain. Hosted tasks can send
your instructions, app text, titles, prior steps and selected images to the
chosen provider. Review what is shared, especially on screens with private
information. Verify important actions before relying on a result.

### Build from source

With Xcode and the macOS 26 SDK installed, clone with submodules and build.

```sh
git clone --recurse-submodules https://github.com/killa-kyle/glide-mac.git
cd glide-mac
./build.sh
```

The build compiles [GlideKit](https://github.com/killa-kyle/GlideKit) into
the app executable. Set `GLIDE_OUTPUT` to an empty output directory and
`GLIDE_MODULE_CACHE` to a compiler cache directory if desired.

### Use your own streaming engine

In builds from current source, choose **Bring your own → GlideKit streaming**
in the model picker. Enable Auto, enter the server URL and model ID, and
supply a bearer key only if your server requires one. Remote servers use
`wss://`. A local server can use `ws://127.0.0.1` with a port. This option
does not use your ChatGPT credentials.

The server must implement the [GlideKit engine protocol](https://github.com/killa-kyle/GlideKit#streaming-desktop-engine).
It receives the task, approved app context and command receipts. Enable
window images only if you want the server to see the entire selected window.
During automatic sharing, updated images can arrive while a decision is
pending. Glide validates the returned command locally before acting.

### Use a streaming Chat Completions endpoint

In builds from current source, choose **Bring your own → Streaming Chat
Completions** and enable Auto. Enter the full HTTPS Chat Completions URL,
model ID and any required API key. Local HTTP is limited to 127.0.0.1.
No separate GlideKit server is required. Select a model that streams SSE
and follows a JSON schema in the prompt. Enable images only for a vision
model you trust with the selected windows.

Glide sends approved context and action results to that endpoint. A changed
view can cancel a pending answer and start another billable request.
This option uses the key you provide, independently of ChatGPT sign-in.

### Accessibility setup in the current source build

After connecting, choose **Open Accessibility**. If Glide is missing from the
list, drag its icon from the setup window into the list or use **+** to select
Glide.app. Turn on Glide and approve the change in macOS. The guide closes
when access is confirmed. If you chose **Set Up Later**, right-click the
composer and choose **Set Up Accessibility…** to return.

Drag the Glide icon in the composer to snap it to the left, center or right
of the top or bottom edge. Glide remembers the display and position.

Hover over a reply and click **×** to dismiss it. With the composer focused
and idle, Escape dismisses the reply too. Your conversation stays available.

### Use Glide with an MCP host

Available in the current source build, after the 0.5.0 release. The host launches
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

[Follow launch through execution](docs/architecture.md) · [Test the stdio connection](Tests/mcp_stdio.py)
