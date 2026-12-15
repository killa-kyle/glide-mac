# Five things I wanted my Mac to do

One Mac, 50 scored trials. [Individual times in milliseconds](docs/results.json). Both apps used the same documents and target states. I ran the desktop commands locally in a development build and used Skydive 26.1213.1002518 with typed instructions. This was an iterative engineering test. The new executor uses Mac accessibility roles without app-specific branches.

| Task | Glide median | Skydive median | Verified runs |
| --- | ---: | ---: | --- |
| Find latest receipt | 1.807 s | 14.164 s | 5/5 each |
| Open a child page and check one item | 0.807 s | 12.506 s | 5/5 each |
| Compare latency | 1.869 s | 12.751 s | 5/5 each |
| Copy receipt number | 1.447 s | 12.737 s | Glide 5/5, Skydive 3/5 |
| Redirect after stopping | 0.221 s | 8.557 s | 5/5 each |

## How to read this

The observer checked the destination UI after submission. Polling and UI driver delays make these upper bounds. Setup, typing, opening apps, writing the steps and model drafting are outside the clock. Medians use successes. For the two missing results, the observer found blank notes after about 35 seconds. One source tab was gone. We don’t know why. A successful archive observation took 37.854 seconds because the last read returned after the polling target. This was a soft cutoff.

Glide got the commands below. Skydive got the same core steps with an app name, an instruction to limit changes and an output format. These are structured, repeated tasks. Glide has an advantage because someone already broke the problem into steps. The trial order was not randomized. The apps and documents were warm. Neither general reasoning nor voice latency was tested.

## Replay

Run the sample server from the README. Use paths for rounds 0 through 4, replacing the number in each URL. Reset each field to empty before every run.

1. In Safari, start with the files tab active and Lab notes open. Run `Open newest dated link; read "Total"; switch to "Lab notes"; fill "Scratch note"`. Verify both the source filename and amount. The amounts were $38.24, $52.91, $64.73, $25.12 and $81.46.
2. In Notion, create a disposable child page with uniquely named, unchecked to-dos. From the parent run `Open "child title"; check "task label"`. Each assistant used separate paired items in the same list. We reopened the page and verified all ten persisted. These runs start at a visible link. They don’t measure workspace search.
3. Open /0/Birch and /0/Cedar in separate tabs. Start on Cedar. Run `Read "Latency"; switch to "Birch"; read "Latency"; use lowest; fill "Winner"`. Verify the lower-latency title appears in the second field. Expected winners were Birch, Cedar, Cedar, Birch, Birch.
4. Start on the latest PDF with a blank Lab notes tab. Run `Read "Compute receipt"; switch to "Lab notes"; fill "Scratch note"`. Check for 27, 19, 24, 28 and 17.
5. Open /0/queue. Submit `Wait 10; check "Alpha"`. Stop during the wait. Submit `Check "Beta"` or `Check "Gamma"` on alternate rounds. Verify only the redirected box is checked. Times start at the second submission. They measure executing the replacement instruction, not how fast cancellation happens. For Skydive we stopped the session and submitted a new request.

## Cost and exclusions

Local execution made zero inference calls. That excludes engineering, electricity, and optional model use. Skydive's elapsed sessions from input through stop totaled 493.303 seconds. At the [published rates](https://help.openai.com/en/articles/12642688-chatgpt-rate-card-plus-and-pro-plans), counting every second gives 411.09 Default or 4,110.86 Fastest credits. Included plan usage and actual active seconds were unknown. This is not a dollar comparison.

One disconnected observer interval of 21.119 seconds is outside that total. We reran that case from a blank note. A Glide comparison batch lost timing output and was repeated. Early Glide trials failed to retain browser values or find controls while the next page was loading. We added field focus, bounded discovery and readback before rescoring. The public demo is a separate styled run. Its timer includes lead-in and hold time.
