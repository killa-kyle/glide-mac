# Glide for Mac

## 0.5.31

- Choose ChatGPT, Apple Intelligence on supported Macs, or your own model during setup. Glide explains where requests and voice audio go.
- Find approvals, screen and voice options, and connected apps in Glide Settings. Review which apps can manage their own approvals.
- The microphone indicator now shows whether your Mac or OpenAI is transcribing your voice, even if you switch models while listening.

## 0.5.30

- Glide rechecks the document and field before copying a value or filling in text. It stops if the document changes or the field becomes protected.
- Quoted searches now match the full title, so a longer title with the same opening words no longer qualifies.
- When a drag and Save are requested together, Glide briefly waits for the same document to report an edit. If it cannot confirm the edit, it holds back Save.
- Glide can refresh the view sooner after a drag when the window settles. This release uses GlideKit 0.21.1.

## 0.5.29

- Glide can read and fill the main document in more native text editors, not only TextEdit. It stops if the source document changes before copying.
- Glide skips protected fields when it reads a value from a window.
- Web searches and video results are now checked by GlideKit against the site you asked for.
- Removed an unused demo browser window. This release uses GlideKit 0.21.0.

## 0.5.28

- Glide can click and use shortcuts while the model is still writing the rest of its plan. Text, saves, pastes and held keys still wait for the complete plan.
- Glide no longer starts over when a window reports a change but looks the same. After a drag, it checks whether anything visible changed.
- Files are quicker to work with. Glide can read a file you name without opening its folder first, check a copy it just made, show a named file in Finder and rename or duplicate files there by keyboard.
- If the connection to the model drops partway through a plan, actions still waiting are discarded.
- This release uses GlideKit 0.21.0.

## 0.5.27

- Fixed: when you ask Glide to keep the original, it now protects that file and keeps a backup even if the request also says to write or add something in it. In 0.5.26 some of these requests left the file unprotected.
- Glide understands more ways of asking, such as "Keep the original." and "make sure the original is not changed."
- When you name a file or folder, Glide can now show its folder in Finder directly instead of finding its way there step by step.
- This release uses GlideKit 0.20.1.

## 0.5.26

- Glide can drag between windows, move pages in a PDF and select part of a picture to crop. It checks the target again when the view changes.
- When you ask Glide to keep an original, it can edit a copy and write a separate note while protecting the source file.
- Choose whether Glide can share screen pictures with your model while it works. You can change your choice in Settings.
- Glide responds sooner when you start a task. This release uses GlideKit 0.20.0.

## 0.5.25

- Glide now uses GlideKit 0.19.0. For developers, the package can wait on several independent AI responses at once and carry out their actions in order.
- This update includes the faster tasks, whole-page search and checked sums introduced in 0.5.24. Glide itself works the same as in that version.

## 0.5.24

- Glide finishes everyday tasks faster. Before it starts, it reads the windows you name, or the front window if you name none, and it needs fewer steps to complete a request.
- Glide can search a whole web page at once, including text further down and in the footer.
- Sums are checked before Glide writes them into a document.
- Improved file copies, keyboard shortcuts, browser tabs and menus in newly opened windows. Glide keeps track of the copies it makes and tells you when it can’t confirm a value on the page.
- Glide now uses GlideKit 0.18.0.

## 0.5.23

- Setup and settings show where requests go, how voice is processed and what Glide keeps on your Mac.
- Authorized agents can use routine navigation within existing permissions. Glide also recognizes more main windows that macOS describes as dialogs.
- When a window changes, Glide can review an unfinished edit alongside the updated contents before answering.
- Glide now uses GlideKit 0.17.0.

## 0.5.22

- Glide checks which files it can use before creating a ZIP and verifies the finished archive.
- When several links have the same label, Glide checks where they lead before clicking.
- If a connection drops while Glide is reading, it can resume once when no changes have been made.

## 0.5.21

- Glide now uses GlideKit 0.15.0. When a window changes, Glide can update just that part of the conversation.
- If you correct a request mid-task, Glide checks the affected windows again and keeps track of work already done.
- When a web table contains the fields you asked for, Glide can send a shorter preview with the matching rows and their units. It can still read more of the page when needed.

## 0.5.20

- Glide uses GlideKit 0.14.0 to recheck changed windows and pause when an action’s result is uncertain.
- Document edits follow the original file across windows. Glide distinguishes a requested copy from an unrelated file with the same name.
- Improved how Glide reads list controls, table values and units together.
- MCP clients can see which actions were attempted, which sent input and which were skipped after an interruption.

## 0.5.19

- Glide now uses GlideKit 0.13.0 for voice capture, spoken replies, interruptions and Mac interactions.
- Glide can send changes to previously observed window text while keeping current controls and action results available.
- Added safeguards against replacing a selected name after a shortcut and continuing to type after focus changes.
- Improved verification of checkbox states, saved documents and ZIP archives.

## 0.5.18

- Glide now shows its agent the Mac’s default apps, including Messages when closed. Explicit destinations and replies take priority over the defaults.
- Fix microphone access for voice commands when macOS already shows Glide as allowed.
- Release checks now verify audio input permission in the signed app before upload and again in the downloadable ZIP.

## 0.5.17

- Choose **Glide → Check for Updates…** and **Install and Restart** to get future releases without leaving Glide. Glide checks only when you ask.
- Updates keep the app in place so macOS can retain your permissions. Glide also keeps your existing ChatGPT registration and retains the refresh token when a renewal omits a replacement.
- On 0.5.16 or earlier, install this version manually once.

## 0.5.16

- Glide now opens without waiting for macOS to refresh its name and icon. This fixes a startup hang seen when launching from an external drive.
- Repeated requests to refresh the app registration are combined in the background. Glide leaves your existing permissions in place.

## 0.5.15

- Choose **Glide → Check for Updates…** to compare your installed version with the latest stable release on GitHub. If an update is available, choose **View Update…** for release notes and the download.
- Glide checks only when you ask. You choose when to download and install an update.

## 0.5.14

- Glide refreshes its name and parachute icon with macOS on first desktop launch, after updates or moves, and when opening Accessibility settings. Existing permission choices stay intact.
- If System Settings was already open and still shows a generic icon, close and reopen it.

## 0.5.13

### A smoother first launch

- Signed and notarized. The notarization ticket travels with the app so macOS can verify it offline.
- Download the ZIP, unzip it, and drag Glide to Applications. If you’re upgrading from the preview, macOS may ask you to confirm access again because the signing certificate changed.

## 0.5.12

### Open the right document and recover from interrupted edits

- Ask Glide to open a document by name and folder. Glide checks that the app opened the file you requested before continuing.
- When an action fails partway through an edit, Glide reports which steps ran and whether the document still has unsaved changes. This helps the agent finish the edit without typing the same text twice.
- If macOS temporarily loses track of a window, Glide checks again before choosing a menu command. It reports when no command was sent.

## 0.5.11

### Keep your place across apps

- Glide follows the active document into Save dialogs and nested folder pickers. It also handles Finder renames when the filename field temporarily takes focus.
- When a window changes before a click or keystroke, Glide gives the connected agent a fresh view and reports which actions went through. This helps the agent resume without repeating an edit.
- A smaller activity bubble shows elapsed time while Glide works. You can still open the task details.
- Trusted MCP connections can follow the access mode you choose across tasks. You can revoke access, and macOS permissions still apply.
- If ChatGPT reaches a connected-app usage limit, Glide can open the relevant usage settings.

## 0.5.10

### Upstream completion, identity-bound file grants and reliable handoffs

- The upstream model now decides completion directly from factual execution receipts, active document status and focused panel state rather than local completion retries.
- Identity-bound file grants protect named source files and explicit output paths across edits, steering and delivery, and carry post-open document handoffs cleanly.
- Finder archive compression polls for the focused Finder folder window with live identity checks instead of waiting on a fixed timer.
- MCP image checks distinguish blinking text carets via exact raw-pixel fingerprints outside the caret while keeping strict staleness and sibling-change rejection.

### For developers

`GlideKit` splits into `GlideHarness`, `GlideMCP`, `GlideToolLoop` and `GlideOpenAI` products so MCP hosts can build `GlideMCP` on `GlideHarness` with no model loop or OpenAI dependency. Providers accept explicit `GlideToolChoice`, and hosts emit typed `GlideFactualReceipt` and `GlidePathGrant` metadata.

## 0.5.9

### Change direction while Glide works

- When you interrupt a task, Glide keeps track of actions already sent to your Mac, including app launches, links, input batches and archive creation.
- A cancelled request can no longer display a connection error over your new instructions.
- Glide refreshes its view of the desktop after the previous action finishes winding down. It asks the agent to inspect the result before repeating a change.
- If a workspace link goes nowhere, the agent can reconsider controls it saw earlier and try another route.

### For developers

The built-in agent now reports completion or a blocker explicitly. GlideKit callers can supply a lazy desktop context provider. Existing callers can continue passing a context string.
