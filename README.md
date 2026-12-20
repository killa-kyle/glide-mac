# Glide for Mac

**Control your Mac with the AI you choose.** Type or speak to Glide from any app. You decide where your requests go — to a model on your Mac, on your network or with a provider you trust. ChatGPT is optional.

**Apple silicon · macOS 15 or later** · [Quick start and help](https://killa-kyle.github.io/glide-mac/)

[Download Glide 0.5.4 for Apple silicon](https://github.com/killa-kyle/glide-mac/releases/download/v0.5.4/Glide-0.5.4-arm64.zip) · [Release notes and checksum](https://github.com/killa-kyle/glide-mac/releases/tag/v0.5.4)

<!-- glide-release-verification -->
[![VirusTotal scan on 2026-12-20 · 0 of 66 vendors flagged this ZIP](https://img.shields.io/badge/VirusTotal-0%2F66%20flagged-237960?logo=virustotal&logoColor=white)](https://www.virustotal.com/gui/file/f47af4d1fdd97340496cfecfb0cf3646f8d7a569484ea38ae8aadf91025fb861) · Scanned December 20, 2026

<details><summary>Verify the download</summary>

**SHA-256** · `Glide-0.5.4-arm64.zip`

`f47af4d1fdd97340496cfecfb0cf3646f8d7a569484ea38ae8aadf91025fb861`

</details>
<!-- /glide-release-verification -->

This preview hasn’t been notarized by Apple. If macOS blocks it, [read Apple’s guidance](https://support.apple.com/en-us/102445) before you decide whether to open it.

## Why choose Glide over Skydive?

**Bring your own AI and keep the same Glide bar.** Ask Glide to turn a note into a packing list using Ollama on your Mac, your team’s model on the office network or a hosted open model. You can also use Apple Intelligence or connect ChatGPT.

[Skydive sends a live desktop video feed](https://openai.com/index/meet-skydive/) to its model. Glide keeps live capture on your Mac. If you enable window images, your chosen model can receive screenshots of relevant windows as the task progresses. Vision and cross-app capabilities vary by connection.

[Connect your own model](https://killa-kyle.github.io/glide-mac/#own-model) · [What leaves your Mac?](https://killa-kyle.github.io/glide-mac/#privacy) · [Open-source license](LICENSE)

## Finding a document

Remember what a note was about but forgot the filename? Try asking Glide to “Find the TextEdit note about the summer picnic, change the start time to noon and save it.”

With ChatGPT connected, Glide can search filenames and document text locally through Spotlight. Glide checks the open window against the file it found. If several documents match, give it another detail. The selected document’s contents can be shared with ChatGPT under your approval settings.

Document search is experimental. We’ve tested short text files in TextEdit. If you leave out the app, Glide uses your Mac’s default for the file.

## Try your first task

1. **Open Glide.** Double-click the ZIP, drag Glide to Applications and open it.
2. **Choose how to connect.** Choose **Bring your own** in model settings or select **Continue with ChatGPT** and sign in. On macOS 26 or later with Apple Intelligence enabled, you can also choose **Use Apple Intelligence on this Mac**.
3. **Ask a question.** Open Calculator and enter `42`. Click Glide in the Dock to show the bar if it’s hidden. Type the request below and press Return.

> What number is showing in Calculator? Don’t change anything.

Review any access requests. You should see **42** in Glide’s reply. To speak instead, click the microphone. Press **Esc** in Glide to stop a task.

## What can Glide see?

Glide asks for approval by default. Accessibility lets it use app controls. Screen Recording lets it see a window. With ChatGPT, your request, app text and selected window images may be sent to OpenAI. With **Auto** and **Full access** on, Glide remembers your choice. The agent can control any regular app except Glide and excluded credential apps without asking again. It can share window titles, text and enabled images throughout the conversation. Switch back to **Ask for approval** to review each task.

[Permissions and troubleshooting](https://killa-kyle.github.io/glide-mac/#help) · [Build or extend Glide](docs/developers.md) · [GlideKit](https://github.com/killa-kyle/GlideKit)
