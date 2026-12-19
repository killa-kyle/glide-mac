# Glide for Mac

**Control your Mac with the AI you choose.** Type or say “Turn this note into a packing list in TextEdit.” Glide works across your apps and shows the result in a small bar above your work.

**Apple silicon · macOS 15 or later** · [Quick start and help](https://killa-kyle.github.io/glide-mac/)

[Download Glide 0.5.0 for Apple silicon](https://github.com/killa-kyle/glide-mac/releases/download/v0.5.0/Glide-0.5.0-arm64.zip) · [Release notes and checksum](https://github.com/killa-kyle/glide-mac/releases/tag/v0.5.0)

<!-- glide-release-verification -->
[![VirusTotal scan on 2026-12-19 · 0 of 66 vendors flagged this ZIP](https://img.shields.io/badge/VirusTotal-0%2F66%20flagged-237960?logo=virustotal&logoColor=white)](https://www.virustotal.com/gui/file/972ef4df881a9131df76cf54fd753426ece1a4f9deb7bc8f1e4ca91034057fa7) · Scanned December 19, 2026

<details><summary>Verify the download</summary>

**SHA-256** · `Glide-0.5.0-arm64.zip`

`972ef4df881a9131df76cf54fd753426ece1a4f9deb7bc8f1e4ca91034057fa7`

</details>
<!-- /glide-release-verification -->

This preview hasn’t been notarized by Apple. If macOS blocks it, [read Apple’s guidance](https://support.apple.com/en-us/102445) before you decide whether to open it.

## Why choose Glide over Skydive?

[Skydive sends a live video feed of your desktop](https://openai.com/index/meet-skydive/) to its model. Glide lets you choose where the AI runs.

- **Keep a draft private.** On a supported Mac, Apple Intelligence plans with app text on your device. Type or use on-device speech recognition. Glide won’t switch to a cloud model if it gets stuck.
- **Ask ChatGPT about a chart.** Glide can send OpenAI your request, app text and screenshots of relevant windows as the task progresses. The live capture stays on your Mac.
- **Bring your own model.** Run it on your Mac for local processing or connect to a server you control. A remote server receives task data.

[What leaves your Mac?](https://killa-kyle.github.io/glide-mac/#privacy) · [Open-source license](LICENSE)

## Try your first task

1. **Open Glide.** Double-click the ZIP, drag Glide to Applications and open it.
2. **Choose how to connect.** Select **Continue with ChatGPT** and sign in. On macOS 26 or later with Apple Intelligence enabled, you can also choose **Use Apple Intelligence on this Mac**.
3. **Ask a question.** Open Calculator and enter `42`. Click Glide in the Dock to show the bar if it’s hidden. Type the request below and press Return.

> What number is showing in Calculator? Don’t change anything.

Review any access requests. You should see **42** in Glide’s reply. To speak instead, click the microphone. Press **Esc** in Glide to stop a task.

## What can Glide see?

Glide asks for approval by default. Accessibility lets it use app controls. Screen Recording lets it see a window. With ChatGPT, your request, app text and selected window images may be sent to OpenAI. Check what’s visible before you approve.

[Permissions and troubleshooting](https://killa-kyle.github.io/glide-mac/#help) · [Build or extend Glide](docs/developers.md) · [GlideKit](https://github.com/killa-kyle/GlideKit)
