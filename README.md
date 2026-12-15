# Glide

Control one Mac app at a time with short, reviewable steps. I built this for things like finding the newest receipt, comparing two tabs and checking off a task. It works without a model. You can also bring your own.

[Watch the demo](https://killa-kyle.github.io/glide-mac/#voice) · [See the measurements](docs/results.json) · [Privacy](#privacy)

![A local run with the accessibility inspector open](docs/frame.jpg)

## Build

You'll need macOS 15 or later and a recent Xcode command line toolchain with Swift 6. This is an early source release.

```sh
git clone https://github.com/killa-kyle/glide-mac.git
cd glide-mac
./build.sh
open .build/Glide.app
```

If needed, choose **Enable Accessibility** and allow Glide under System Settings → Privacy & Security → Accessibility. Glide does not need Screen Recording permission. The default build is ad hoc signed. After rebuilding you may need to remove and add the app in Accessibility again. To use a stable signing identity, set `SIGN_IDENTITY` before building.

## Voice email

Choose **Voice email → Use microphone** and say “Open GitHub, copy the link, and draft an email.” Allow microphone and speech recognition when prompted. Alternatively, **Run sample audio** streams the bundled synthetic voice through the same on-device Apple Speech recognizer. This requires on-device US English speech support. No hosted model or API key is involved.

The example recognizes one phrase. A dedicated WebKit window opens this GitHub repository and verifies the URL. Glide replaces the system clipboard, opens the [public form](https://killa-kyle.github.io/glide-mac/draft.html) and fills two empty fields with a template using WebKit. It checks both values and the blank recipient. Review the draft in the browser. No message is sent. This is a fixed workflow, not general voice navigation.

The website video shows the actual sample run at its original speed, including short pauses for readability. We synchronized the same input audio to the video. Kokoro (af_heart) on MLX generated the sample audio offline. Glide itself does not require MLX or include a screen recorder.

## Your first run

1. Click **Try sample**. Glide opens its bundled practice app and loads nine steps. This replaces the steps in the editor. A model, API key and browser are all optional.
2. Review the target and steps. Choose **Run steps**. The practice app displays a fictional render receipt. Watch Glide switch between Receipt and Job log, fill in $52.91 and 6.5 hours, and check Logged. Nothing is billed or submitted.
3. **Inspect** shows what matched. **Stop steps** cancels future actions. Click **Reset sample** in the practice window to clear the fields before replaying.
4. For your own task, open one standard window and use **Choose app**. Enter steps using exact labels or connect a model. Changes in your own app are real.

Glide uses macOS Accessibility to find controls by role and label. For example, `Check "Review"` looks for one unchecked checkbox labeled Review, asks macOS to press it, then reads the state again. The browser preview cannot control your Mac.

## Share a link

Choose **Share a link**. The sample opens Glide on GitHub. You can replace the URL with another public HTTPS page without credentials, a port, query or fragment.

1. Pick a browser and choose **Open and verify**. Your browser visits the page. Glide reads the active web address via Accessibility. If the browser hides it or redirects to a different address, copying stays disabled.
2. **Copy link and draft** replaces your clipboard with the verified URL and builds an email preview in memory. Your clipboard may sync between devices.
3. **Simulate send** only updates the preview. **Open real draft** hands the subject and body to your default mail handler without a recipient. Your mail app may sync the draft. You choose the recipient and send there.

## Optional Safari example

Start the optional sample server with `python3 examples.py`. It serves generated files on loopback. Open [Lab notes](http://127.0.0.1:18456/1/notes) and [Run archive](http://127.0.0.1:18456/1/files) in separate tabs in one Safari window. Leave the archive selected. Enter Safari as the target. Turn on Inspect, paste these steps and press Run steps.

```text
Open newest dated link; read "Total"; switch to "Lab notes"; fill "Scratch note"
```

The note should contain $52.91. The video uses a styled version of this sample. Close the server with Control-C.

## Commands

Use straight double quotes for exact labels. Separate up to ten steps with semicolons. One standard window must be open in the named application.

| Steps | What happens |
| --- | --- |
| `Open "Details"` or `Switch to "Summary"` | Press a matching link, button, radio button or tab. |
| `Check "Review"` | Check one unchecked box and verify its state. |
| `Open newest dated link` | Select the unique latest YYYY-MM-DD link by its visible label. |
| `Read "Total"` | Read a simple positive number or currency amount following the label in accessible text. |
| `Use lowest` or `Use highest` | Select the window title associated with the lowest or highest reading. Compare like units. |
| `Fill "Answer"` | Write the last reading or selected title into one empty field. Check the value. |
| `Wait 2` | Pause for 1 to 20 seconds. |

Review every step before running. An exact match can still do something consequential. Use disposable data first. Stop cancels pending actions. Completed steps remain in place if a later step fails. The current release works with accessible controls. It cannot operate arbitrary canvases, scanned PDFs or unlabeled controls. Hidden controls can appear in a window's accessibility hierarchy. Check the result yourself.

## Bring a model

Open **Connect a model** in Glide. The website never needs your credentials.

| Mode | Setup | What leaves Glide |
| --- | --- | --- |
| No model | Enter steps directly or use Try sample. | No model request. |
| Local server | Start Ollama or LM Studio with a model loaded. Select its preset or Other local, enter the model ID, then choose Draft locally. | A request to 127.0.0.1. Check your server’s own logging and routing. |
| Hosted provider | Choose OpenAI, OpenRouter or Other HTTPS. Enter the model ID and API key. Verify the host before choosing Send to provider. | A request directly to that provider. Fees and retention policies apply. |

Use a full Chat Completions URL for custom servers. A compatible response returns text at `choices[0].message.content`. Describe the exact labels. For example, “Check the box labeled Review.” Choose **Review in editor**, check the target and steps, then press **Run steps**. Drafting alone never runs actions.

## Privacy

- **On your Mac** — Apple Speech recognizes the voice command locally. The inspector keeps up to six events in memory. Glide doesn’t record your screen, save microphone audio or store prompts and keys.
- **Optional model** — Only a request for a draft sends typed text, command rules, model ID and any key to your endpoint. No screenshots or accessibility tree. Providers can log or charge for requests. Local servers may forward them.
- **Other apps** — Websites can log visits. Apps and the clipboard may sync. The form holds your draft in the page until you choose to open your mail app.

## License

[MIT](LICENSE). The bundled Geist fonts have their own [SIL Open Font License](docs/OFL.txt).
