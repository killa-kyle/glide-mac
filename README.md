# Glide for Mac

**Ask once. Let Glide do the clicking, reading, and typing.**

Glide is a little bar that sits above your Mac apps. Type a request or say it out loud. Glide can read a PDF in Preview, compare the options, and put the answer straight into your meeting notes in TextEdit. You can watch it work, change your mind, or press **Esc** in Glide to stop.

[Watch Glide work in 18 seconds](https://killa-kyle.github.io/glide-mac/print-quotes.mp4) · [Get started](#try-your-first-task) · [What gets shared?](#you-choose-what-glide-can-see)

**Open-source preview** · Apple silicon · macOS 15 or later

[Download Glide 0.5.11 for Apple silicon](https://github.com/killa-kyle/glide-mac/releases/download/v0.5.11/Glide-0.5.11-arm64.zip) · [Release notes and checksum](https://github.com/killa-kyle/glide-mac/releases/tag/v0.5.11)

<!-- glide-release-verification -->
[![VirusTotal scan on 2026-12-24 · 0 of 66 vendors flagged this ZIP](https://img.shields.io/badge/VirusTotal-0%2F66%20flagged-237960?logo=virustotal&logoColor=white)](https://www.virustotal.com/gui/file/6d16527e19c9ae83f02c9907a357f01ec26bf6102223d53beea53991f3ee3ad7) · Scanned December 24, 2026

<details><summary>Verify the download</summary>

**SHA-256** · `Glide-0.5.11-arm64.zip`

`6d16527e19c9ae83f02c9907a357f01ec26bf6102223d53beea53991f3ee3ad7`

</details>
<!-- /glide-release-verification -->

This preview hasn’t been notarized by Apple. If macOS blocks it, [read Apple’s guidance](https://support.apple.com/en-us/102445) before you decide whether to open it.

## “Can we get these printed by Friday?”

You have three quotes for 120 booklets, a $600 budget, and a meeting in five minutes. The cheapest printer can’t deliver until Monday.

With both files open, we gave Glide one request.

> Read “Print quotes.pdf” in Preview. Who’s cheapest for Friday? Replace “Board meeting.rtf” in TextEdit with the printer, total and what’s left of $600. Don’t save or send.

[![Watch Glide compare the quotes in Preview and update the meeting note in TextEdit](docs/print-quotes.jpg)](https://killa-kyle.github.io/glide-mac/print-quotes.mp4)

**North Press could deliver by Friday for $565**, including setup. Glide put the recommendation and the remaining **$35** in the note and left it open for review.

[Watch the 18-second recording](https://killa-kyle.github.io/glide-mac/print-quotes.mp4) · Recorded in real time with ChatGPT and sample files

## Try your first task

1. **Open the ZIP** and drag Glide into Applications. Open Glide and choose **Continue with ChatGPT**. That’s all you need to install.
2. **Follow the prompts** to enable Accessibility in System Settings. If you want Glide to see window images, allow Screen Recording and enable images in Glide.
3. **Open a webpage you’re reading** in Safari and a blank document in TextEdit. Click Glide in the Dock to show the bar. Type this or click the microphone and say it.

> Summarize the article open in Safari in three bullets. Put them in the blank TextEdit document and leave it unsaved.

Want a shorter version? Try **“Make that one sentence.”** Check the result before saving. Glide is a preview and can miss details.

## You choose what Glide can see

Glide asks for approval by default. **Accessibility** lets it read and use app controls. **Screen Recording** lets it capture window images. With **Auto** and **Full access** enabled, Glide can work across apps and share task context without asking again for each task. Switch back to **Ask for approval** whenever you like.

**You also choose where the work goes.** Live screen capture stays on your Mac. With ChatGPT, OpenAI can receive your request, window titles, app text, and selected screenshots when images are enabled. Screenshots can update as the task progresses.

Prefer a different model? [Connect a model on your Mac, on your network, or with a provider you trust](https://killa-kyle.github.io/glide-mac/#own-model). Apple Intelligence is also an option on supported Macs running macOS 26 or later. Capabilities vary by model.

[Privacy and sharing](https://killa-kyle.github.io/glide-mac/#privacy) · [Setup and troubleshooting](https://killa-kyle.github.io/glide-mac/#help)

<details>
<summary>Why did Glide stop when I still have ChatGPT credits?</summary>

Open [ChatGPT Usage](https://chatgpt.com/settings/usage) and check **Connected App Limits**. Confirm that Glide can use your plan. If you want to keep going after the plan limit, enable **Allow other apps to use credits after reaching your usage limit** and save. This permits all approved connected apps to spend your credits. Review any work already done before asking Glide to continue.

</details>

<details>
<summary>Can Glide find a document if I forget its name?</summary>

With ChatGPT connected, try “Find the TextEdit note about the summer picnic and tell me when it starts.” Glide can search filenames and document text locally with Spotlight. If several files match, give it another detail. The selected document’s contents may be shared with ChatGPT under your approval settings.

Document search is experimental. We’ve tested short text files in TextEdit. If you leave out the app, Glide uses your Mac’s default for the file.

</details>

[Connect an agent with MCP](https://killa-kyle.github.io/glide-mac/#mcp) · [Build or extend Glide](docs/developers.md) · [GlideKit](https://github.com/killa-kyle/GlideKit) · [License](LICENSE)
