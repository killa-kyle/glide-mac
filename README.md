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

Use **Permissions** and enable Glide under System Settings → Privacy & Security → Accessibility. Only recording needs Screen Recording permission. The default build is ad hoc signed. After rebuilding you may need to remove and add the app in Accessibility again. To use a stable signing identity, set `SIGN_IDENTITY` before building.

## Try it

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

Choose **Draft with a model**. For local inference, run a Chat Completions compatible server on 127.0.0.1 and enter the full URL and installed model ID. For a hosted provider, use the provider's HTTPS Chat Completions URL, model ID and API key. Check the hostname before submitting. A compatible response must contain text at `choices[0].message.content`. Copy the suggested steps to the editor, review them, then run separately. The local runner has no model dependency.

## Privacy

Glide has no account, analytics, tracking SDK, prompt database or cloud backend. Its inspector keeps the last six matching events in memory. The model sheet uses an ephemeral HTTP session and rejects redirects. It sends the command rules, model ID and typed draft request directly to the chosen endpoint with any key in the authorization header. It never attaches the screen, inspector trace or window tree. The provider can charge for and retain requests. The key is not saved by Glide. A local server can have its own logging or cloud routing.

Recording is opt-in per run. It saves a silent MP4 of Glide and the target window to Movies for up to 30 seconds. Other tabs and visible content may be captured. Inspect before sharing. The operating system, host apps and web services can retain data independently. The website uses local assets and no tracking scripts. GitHub hosts the site and can log requests.

## License

[MIT](LICENSE). The bundled Geist fonts have their own [SIL Open Font License](docs/OFL.txt).
