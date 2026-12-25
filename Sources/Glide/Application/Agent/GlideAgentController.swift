import AppKit

/// Bridges the provider-independent `GlideAgentRuntime` and `MacAgentHost`
/// to Glide's `TaskSession` UI, voice interruption, OAuth tokens, and debug log.
@MainActor final class GlideAgentController {
    private let route: TaskRoute
    private let host: MacAgentHost
    private let provider: any GlideAgentProvider
    private let runtime: GlideAgentRuntime
    private let debugLog: GlideDebugLog
    private let onEvent: @MainActor (GlideAgentEvent) -> Void
    private let onRequestApproval: @MainActor (_ summary: String) -> Void

    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var lastPhysicalActivity: ContinuousClock.Instant?
    private(set) var planUsageLimited = false
    private(set) var isRunning = false
    private var activeTask: Task<Void, Never>?

    init(
        route: TaskRoute,
        interruption: GlideInterruption,
        debugLog: GlideDebugLog,
        includeImages: @escaping @MainActor () -> Bool,
        settingsValid: @escaping @MainActor () -> Bool,
        needsApproval: @escaping @MainActor () -> Bool,
        onStatus: @escaping @MainActor (_ title: String, _ detail: String) -> Void,
        onRequestApproval: @escaping @MainActor (_ summary: String) -> Void,
        onEvent: @escaping @MainActor (GlideAgentEvent) -> Void
    ) throws {
        self.route = route
        self.debugLog = debugLog
        self.onEvent = onEvent
        self.onRequestApproval = onRequestApproval

        var weakSelf: (() -> GlideAgentController?) = { nil }

        let host = MacAgentHost(
            includeImages: includeImages,
            settingsValid: settingsValid,
            followOpenedDocuments: { !needsApproval() },
            approvalCheck: { summary in
                guard needsApproval() else { return true }
                guard let controller = weakSelf() else { return false }
                return await controller.waitForApproval(summary: summary)
            },
            onStatus: onStatus,
            onUserActivityCheck: {
                weakSelf()?.lastPhysicalActivity
            }
        )
        host.requiresActionApproval = needsApproval
        self.host = host

        let provider: any GlideAgentProvider
        if let planSession = route.planSession, !planSession.isEmpty {
            let model = route.model.isEmpty ? ChatGPTPlan.luna : route.model
            provider = GlideResponsesProvider(config: .init(
                model: model,
                reasoningEffort: model == ChatGPTPlan.luna ? "high" : nil,
                steeringEffort: model == ChatGPTPlan.luna ? "high" : nil,
                timeout: .seconds(60),
                maxRetainedImages: 3,
                onAttempt: Self.benchmarkMeter(model),
                tokenProvider: { try await ChatGPTSignIn.access(for: planSession) }
            ))
        } else if route.provider == .openai {
            let apiKey = route.key
            let model = route.model
            provider = GlideResponsesProvider(config: .init(
                model: model,
                reasoningEffort: "low",
                timeout: .seconds(60),
                maxRetainedImages: 3,
                tokenProvider: { apiKey }
            ))
        } else {
            let url = try Proposal.endpoint(route.address, local: route.provider.local)
            provider = GlideChatAgentProvider(config: .init(
                endpoint: url,
                model: route.model,
                apiKey: route.key
            ))
        }
        self.provider = provider

        // The upstream agent owns the answer. MCP uses GlideMCP directly.
        host.modelOwnedCompletion = true
        self.runtime = GlideAgentRuntime(
            provider: provider,
            executor: host,
            interruption: interruption,
            options: .init(
                instructions: AgentPolicy.systemInstructions,
                maxStepsPerTurn: 56,
                modelOwnedCompletion: true
            ),
            onPlanUsageLimit: { message in
                Task { @MainActor in
                    weakSelf()?.handle(.failed(message), planUsageLimited: true)
                }
            },
            onEvent: { event in
                Task { @MainActor in
                    weakSelf()?.handle(event)
                }
            }
        )

        weakSelf = { [weak self] in self }
    }

    func matches(_ other: TaskRoute) -> Bool {
        route.planSession == other.planSession &&
        route.provider == other.provider &&
        route.model == other.model &&
        route.address == other.address &&
        route.key == other.key
    }

    func recordPhysicalUserActivity() {
        lastPhysicalActivity = .now
    }

    func warmConnection() {
        guard let responses = provider as? GlideResponsesProvider else { return }
        Task { await responses.prepare() }
    }

    var canContinue: Bool { host.canContinue }

    func submit(_ text: String, reviewSharing: Bool) {
        let continuing = isRunning && !reviewSharing
        activeTask?.cancel()
        isRunning = true
        resolveApproval(false)
        host.cleanupOverlays(keepingObservations: continuing)
        activeTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            if reviewSharing {
                let content = route.pictures ? "text and window images" : "text"
                guard await waitForApproval(summary: "Share the request, desktop window titles and app " + content + " with " + route.host + " for this task?") else { return }
            }
            guard !Task.isCancelled, host.canContinue else { return }
            // Check names off the main thread, after sharing approval. Never
            // enumerate the user's app inventory into the model prompt.
            let mentioned = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                let roots = fm.urls(for: .applicationDirectory, in: [.localDomainMask, .systemDomainMask, .userDomainMask])
                let names = roots.flatMap { root in
                    (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                 options: .skipsHiddenFiles)) ?? []
                }.filter { $0.pathExtension == "app" }.map { $0.deletingPathExtension().lastPathComponent }
                return DesktopFacts.mentionedApps(in: text, candidates: names)
            }.value
            guard !Task.isCancelled, host.canContinue else { return }
            await runtime.submit(text, contextProvider: { @MainActor [host] in
                guard host.canContinue else { return nil }
                return host.desktopContextSummary() + (mentioned.isEmpty ? "" : "\n" + mentioned)
            })
        }
    }

    func stop(reason: String = "Stopped by user") {
        resolveApproval(false)
        isRunning = false
        host.cleanupOverlays()
        let runtime = self.runtime
        Task {
            await runtime.stop(reason: reason)
        }
        activeTask?.cancel()
        activeTask = nil
    }

    func reset() {
        resolveApproval(false)
        isRunning = false
        host.cleanupOverlays()
        let runtime = self.runtime
        Task {
            await runtime.resetConversation()
        }
        activeTask?.cancel()
        activeTask = nil
    }

    func resolveApproval(_ approved: Bool) {
        if let cont = approvalContinuation {
            approvalContinuation = nil
            cont.resume(returning: approved)
        }
    }

    private func waitForApproval(summary: String) async -> Bool {
        resolveApproval(false)
        onRequestApproval(summary)
        return await withCheckedContinuation { cont in
            approvalContinuation = cont
        }
    }

    // Opt-in benchmark stdout only. No prompts, identifiers, or desktop data.
    private static func benchmarkMeter(_ model: String) -> (@Sendable (Bool, GlideResponseUsage?) -> Void)? {
        guard model == ChatGPTPlan.luna, CommandLine.arguments.contains("--glide-benchmark-usage") else { return nil }
        return { retry, usage in
            var fields: [String: Any] = ["retry": retry, "time": Date().timeIntervalSince1970]
            fields["input"] = usage?.inputTokens
            fields["cached"] = usage?.cachedInputTokens
            fields["output"] = usage?.outputTokens
            fields["credits"] = usage?.credits
            fields["estimate"] = usage?.estimatePerMillion(input: 2.5, cached: 0.25, output: 12.5)
            if let data = try? JSONSerialization.data(withJSONObject: fields) {
                print("GLIDE_USAGE " + String(decoding: data, as: UTF8.self))
                fflush(stdout)
            }
        }
    }

    private func handle(_ event: GlideAgentEvent, planUsageLimited: Bool = false) {
        self.planUsageLimited = planUsageLimited && route.planSession != nil
        // Record routing and receipt flags only. Never log tool arguments or user content.
        if CommandLine.arguments.contains("--glide-benchmark-usage") {
            switch event {
            case .toolFinished(let call, let result, _):
                let tool = host.tools.contains(where: { $0.name == call.name }) ? call.name : "unknown"
                print("GLIDE_TOOL \(tool) error=\(result.isError) interrupted=\(result.interrupted) replan=\(result.requiresReplan)")
                // Opt-in diagnosis for disposable fixtures: this can include window text.
                if result.isError || result.requiresReplan, ProcessInfo.processInfo.environment["GLIDE_BENCHMARK_ERRORS"] == "1" {
                    print("GLIDE_ERROR \(tool) " + result.output.prefix(500).replacingOccurrences(of: "\n", with: " "))
                }
            case .needsUser: print("GLIDE_END needs_user")
            case .finished: print("GLIDE_END finished")
            case .incomplete: print("GLIDE_END incomplete")
            case .failed: print("GLIDE_END failed")
            case .interrupted: print("GLIDE_END interrupted")
            default: break
            }
        }
        switch event {
        case .usage(let usage):
            let reporter = ChatGPTPlan.usageReporter(
                debugLog,
                lunaPlan: route.planSession != nil && route.model == ChatGPTPlan.luna,
                trace: CommandLine.arguments.contains("--desktop-engine")
            )
            reporter(usage)
        case .finished:
            host.retireObservation()
            isRunning = false
        case .failed, .incomplete, .needsUser:
            isRunning = false
            host.cleanupOverlays()
        default:
            break
        }
        onEvent(event)
    }
}
