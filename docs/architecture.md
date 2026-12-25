# From launch to reply

The [GlideKit embedding guide](../Packages/GlideKit/README.md#embed-the-mac-assistant)
covers voice, native Mac input, verification, assistant turns and reusable UI.
Glide supplies its provider selection, login, product policy, local commands
and window presentation. The app builds compile the same sources directly.
The package tests also import the public API from a separate module.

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
  TaskSession -->|Built-in agent| GlideAssistantSession
  GlideAssistantSession --> MacAgentHost
  MacAgentHost --> Runtime
  TaskSession -->|Structured planner| TaskPlanner
  TaskPlanner -->|Commands| Runtime[GlideKit execution runtime]
  Runtime -->|Receipts and updated view| TaskSession
  TaskSession -->|Progress and reply| Composer
  AppDelegate -->|--mcp| GlideServer
  GlideServer <-->|Tools and results| GlideMacDriver
  GlideMacDriver --> Runtime
```

## Follow a task

1. [Welcome](../Sources/Glide/Presentation/Welcome.swift) offers browser sign-in or available local intelligence.
   [ChatGPTSignIn](../Sources/Glide/Infrastructure/Authentication/ChatGPTSignIn.swift) handles the browser return and session storage.
2. [Composer](../Sources/Glide/Presentation/Composer.swift) submits the draft.
   [TaskSession](../Sources/Glide/Application/Agent/TaskSession.swift) handles text, voice, corrections and approvals.
3. [GlideAssistantSession](../Packages/GlideKit/Sources/GlideKit/Assistant/GlideAssistantSession.swift) runs the built-in agent. The [structured planner](../Sources/Glide/Application/Planning/TaskPlanner.swift) handles local and structured decisions.
   [GlideKit](../Packages/GlideKit) supplies provider adapters, observations, execution and receipts.
   The session checks the result and continues or displays a reply.
4. In host mode the host owns the conversation. [Harness](../Packages/GlideKit/Sources/GlideKit/Mac)
   handles calls and [HarnessBar](../Packages/GlideKit/Sources/GlideKit/Mac/HarnessBar.swift) presents review and stop controls.
   Closing standard input ends the server.
