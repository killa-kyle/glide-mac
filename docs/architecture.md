# From launch to reply

[Glide.swift](../Sources/Glide/Composition/Glide.swift) declares the SwiftUI app and menus.
[AppDelegate](../Sources/Glide/Composition/AppDelegate.swift) selects a mode in
`applicationDidFinishLaunching` and owns the windows.

```mermaid
flowchart TD
  AppDelegate -->|Desktop| Restore{Saved choice?}
  Restore -->|New or restore failed| Welcome
  Welcome -->|ChatGPT or Apple Intelligence| Composer
  Restore -->|Restored| Composer
  Composer -->|Text or voice| TaskSession
  TaskSession -->|Goal and observation| DesktopEngine
  DesktopEngine -->|Commands| Runtime[GlideKit execution runtime]
  Runtime -->|Receipts and updated view| TaskSession
  TaskSession -->|Progress and reply| Composer
  AppDelegate -->|--mcp| GlideServer
  GlideServer <-->|Tools and results| MacGlideDriver
  MacGlideDriver --> Runtime
```

## Follow a task

1. [Welcome](../Sources/Glide/Presentation/Welcome.swift) offers browser sign-in or available local intelligence.
   [ChatGPTSignIn](../Sources/Glide/Infrastructure/Authentication/ChatGPTSignIn.swift) handles the browser return and session storage.
2. [Composer](../Sources/Glide/Presentation/Composer.swift) submits the draft.
   [TaskSession](../Sources/Glide/Application/Agent/TaskSession.swift) handles text, voice, corrections and approvals.
3. [DesktopEngine](../Sources/Glide/Application/Planning/DesktopEngine.swift) prepares the next decision.
   [GlideKit](../Packages/GlideKit) supplies provider adapters, observations, execution and receipts.
   The session checks the result and continues or displays a reply.
4. In host mode the host owns the conversation. [Harness](../Sources/Glide/Application/Harness)
   handles calls and [HarnessBar](../Sources/Glide/Presentation/HarnessBar.swift) presents review and stop controls.
   Closing standard input ends the server.
