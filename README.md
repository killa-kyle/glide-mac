# Glide for Mac

Glide is a little bar that sits above your Mac apps. Type a request or say it out loud. Glide can read a PDF in Preview, compare the options, and put the answer straight into your meeting notes in TextEdit. You can watch it work, change your mind, or press **Esc** in Glide to stop.

[Watch two Glide tasks in 37 seconds](https://glide.krose.work/glide-live.mp4) · [Get started](#try-your-first-task) · [What gets shared?](#you-choose-what-glide-can-see)

**Open-source preview** · Apple silicon · macOS 15 or later

[Download Glide 0.5.30 for Apple silicon](https://github.com/killa-kyle/glide-mac/releases/download/v0.5.30/Glide-0.5.30-arm64.zip) · [Release notes and checksum](https://github.com/killa-kyle/glide-mac/releases/tag/v0.5.30)

For future updates, choose **Glide → Check for Updates… → Install and Restart**. If you’re upgrading from 0.5.16 or earlier, replace your existing app with this download once.

<!-- glide-release-verification -->
[![VirusTotal scan on 2026-12-28 · 1 of 66 vendors flagged this ZIP](https://img.shields.io/badge/VirusTotal-1%2F66%20flagged-b42318?logo=virustotal&logoColor=white)](https://www.virustotal.com/gui/file/1b72aee39569811e020da6a65365417616a45364b0d1d845716147e03234bfd2) · Scanned December 28, 2026

<details><summary>Verify the download</summary>

**SHA-256** · `Glide-0.5.30-arm64.zip`

`1b72aee39569811e020da6a65365417616a45364b0d1d845716147e03234bfd2`

</details>
<!-- /glide-release-verification -->

Signed and notarized.

## “Can we get these printed by Friday?”

You have three quotes for 120 booklets, a $600 budget, and a meeting in five minutes. The cheapest printer can’t deliver until Monday.

With both files open, we gave Glide one request.

> Read “Print quotes.pdf” in Preview. Who’s cheapest for Friday? Replace “Board meeting.rtf” in TextEdit with the printer, total and what’s left of $600. Don’t save or send.

[![Watch Glide compare the quotes in Preview and update the meeting note in TextEdit](docs/print-quotes.jpg)](https://glide.krose.work/print-quotes.mp4)

**North Press could deliver by Friday for $565**, including setup. Glide put the recommendation and the remaining **$35** in the note and left it open for review.

[Watch the 18-second recording](https://glide.krose.work/print-quotes.mp4) · Recorded in real time with ChatGPT and sample files

## Try your first task

1. **Open the ZIP** and drag Glide into Applications. Open Glide and choose **ChatGPT**, **Apple Intelligence** on a supported Mac, or **My own model**.
2. **Follow the prompts** to enable Accessibility in System Settings. With ChatGPT, Glide then asks whether it can see your screen while it works. We recommend **Turn on**, then allow Screen Recording. Choose **Not now** to share app text only.
3. **Open a webpage you’re reading** in Safari and a blank document in TextEdit. Click Glide in the Dock to show the bar. Type this or click the microphone and say it.

> Summarize the article open in Safari in three bullets. Put them in the blank TextEdit document and leave it unsaved.

Want a shorter version? Try **“Make that one sentence.”** Check the result before saving. Glide is a preview and can miss details.

## You choose what Glide can see

Glide asks for approval by default. **Accessibility** lets it read and use app controls. **Screen Recording** lets it see your screen. With **Auto-select apps** and **Full access** enabled, Glide can work across apps and share task context without asking again for each task. Choose **Ask every time** in **Glide Settings → Approvals** to review each click and edit. Check **Connected apps** for apps that manage their own approvals.

**You also choose where the work goes.** With ChatGPT, OpenAI can receive your request, window titles and app text. If you turn on **Screen pictures**, Glide also sends pictures of your screen while it works on a task. They show the whole screen it’s working on, including menus and private content in apps Glide is allowed to see. No pictures are sent between tasks, and none are sent until you choose. Turn this off at any time in **Glide Settings → Screen & voice** or by right-clicking the Glide bar. Signing out clears your choice.

Prefer a different model? [Connect a model on your Mac, on your network, or with a provider you trust](https://glide.krose.work/#own-model). Apple Intelligence is also an option on supported Macs running macOS 26 or later. Capabilities vary by model.

[Privacy and sharing](https://glide.krose.work/#privacy) · [Setup and troubleshooting](https://glide.krose.work/#help)

<details>
<summary>Why did Glide stop when I still have ChatGPT credits?</summary>

Open [ChatGPT Usage](https://chatgpt.com/settings/usage) and check **Connected App Limits**. Confirm that Glide can use your plan. If you want to keep going after the plan limit, enable **Allow other apps to use credits after reaching your usage limit** and save. This permits all approved connected apps to spend your credits. Review any work already done before asking Glide to continue.

</details>

<details>
<summary>Can Glide find a document if I forget its name?</summary>

With ChatGPT connected, try “Find the TextEdit note about the summer picnic and tell me when it starts.” Glide can search filenames and document text locally with Spotlight. If several files match, give it another detail. The selected document’s contents may be shared with ChatGPT under your approval settings.

Document search is experimental. We’ve tested short text files in TextEdit. If you leave out the app, Glide uses your Mac’s default for the file.

</details>

[Connect an agent with MCP](https://glide.krose.work/#mcp) · [Build or extend Glide](docs/developers.md) · [GlideKit](https://github.com/killa-kyle/GlideKit) · [License](LICENSE)
