# Glide for Mac

## 0.5.9

### Change direction while Glide works

- When you interrupt a task, Glide keeps track of actions already sent to your Mac, including app launches, links, input batches and archive creation.
- A cancelled request can no longer display a connection error over your new instructions.
- Glide refreshes its view of the desktop after the previous action finishes winding down. It asks the agent to inspect the result before repeating a change.
- If a workspace link goes nowhere, the agent can reconsider controls it saw earlier and try another route.

### For developers

The built-in agent now reports completion or a blocker explicitly. GlideKit callers can supply a lazy desktop context provider. Existing callers can continue passing a context string.
