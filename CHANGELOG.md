# Glide for Mac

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
