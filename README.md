# Glide

Control one Mac app at a time with short, reviewable steps. I built this for things like finding the newest receipt, comparing two tabs and checking off a task. It works without a model. You can also bring your own.

[Watch the demo](https://killa-kyle.github.io/glide-mac/#demo) · [See the measurements](docs/results.json) · [Privacy](#privacy)

![A local run with the accessibility inspector open](docs/frame.jpg)

## Build

You'll need macOS 15 or later and a recent Xcode command line toolchain with Swift 6. This is an early source release.

```sh
git clone https://github.com/killa-kyle/glide-mac.git
cd glide-mac
./build.sh
open .build/Glide.app
```

If needed, choose **Enable Accessibility** and allow Glide under System Settings → Privacy & Security → Accessibility. Only recording needs Screen Recording permission. The default build is ad hoc signed. After rebuilding you may need to remove and add the app in Accessibility again. To use a stable signing identity, set `SIGN_IDENTITY` before building.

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

Glide has no account, analytics, tracking SDK, prompt database or cloud backend. Its inspector keeps the last six matching events in memory. The model sheet uses an ephemeral HTTP session and rejects redirects. It sends the command rules, model ID and typed draft request directly to the chosen endpoint with any key in the authorization header. It never attaches the screen, inspector trace or window tree. The provider can charge for and retain requests. The key is not saved by Glide. A local server can have its own logging or cloud routing.

Recording is opt-in per run. It saves a silent MP4 of Glide and the target window to Movies for up to 30 seconds. Other tabs and visible content may be captured. Inspect before sharing. The operating system, host apps and web services can retain data independently. The website uses local assets and no tracking scripts. GitHub hosts the site and can log requests.

## License

[MIT](LICENSE). The bundled Geist fonts have their own [SIL Open Font License](docs/OFL.txt).
