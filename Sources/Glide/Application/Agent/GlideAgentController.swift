import AppKit

/// Bridges the provider-independent `GlideAgentRuntime` and `MacAgentHost`
/// to Glide's `TaskSession` UI, voice interruption, OAuth tokens, and debug log.
@MainActor final class GlideAgentController {
    private let route: TaskRoute
    let pictureGap: ScreenPictureGap?
    private let session: GlideAssistantSession
    var memoryHost: MacAgentHost { session.host }
    private var approvalID: UUID?
    var planUsageLimited: Bool { session.planUsageLimited && route.planSession != nil }
    var isRunning: Bool { session.isRunning }
    private let debugLog: GlideDebugLog
    private let onEvent: @MainActor (GlideAgentEvent) -> Void

    init(
        route: TaskRoute,
        pictureGap: ScreenPictureGap?,
        voice: GlideVoiceSession,
        debugLog: GlideDebugLog,
        includeImages: @escaping @MainActor () -> Bool,
        settingsValid: @escaping @MainActor () -> Bool,
        needsApproval: @escaping @MainActor () -> Bool,
        onStatus: @escaping @MainActor (_ title: String, _ detail: String) -> Void,
        onRequestApproval: @escaping @MainActor (_ summary: String) -> Void,
        onEvent: @escaping @MainActor (GlideAgentEvent) -> Void
    ) throws {
        self.route = route
        self.pictureGap = pictureGap
        self.debugLog = debugLog
        self.onEvent = onEvent
        let preset: GlideAssistantProvider
        if let planSession = route.planSession, !planSession.isEmpty {
            let model = route.model.isEmpty ? GlideAssistantProvider.lunaModel : route.model
            preset = .signedInChatGPT(
                model: model,
                onAttempt: Self.benchmarkMeter(model),
                onExchange: Self.exchangeMeter(),
                tokenProvider: { try await ChatGPTSignIn.access(for: planSession) }
            )
        } else if route.provider == .openai {
            preset = .openAIResponses(model: route.model, apiKey: route.key)
        } else {
            let url = try Proposal.endpoint(route.address, local: route.provider.local)
            preset = .compatibleChatCompletions(endpoint: url, model: route.model, apiKey: route.key)
        }
        // The settings screen authorizes a single profile. No speculative fallback.
        let selected = try GlideAssistantRouter.select(
            authorizedProfiles: [.init(id: "selected", provider: preset)],
            defaultID: "selected", complexity: .routine, explicitChoiceID: "selected")
        let provider = selected.makeProvider()
        var owner: (() -> GlideAgentController?) = { nil }
        // The same policy as GlideAssistantSession(assistantName:), plus one note
        // when the assistant has no pictures to look at.
        let policy = GlideDecisionPolicy.desktopInstructions(assistantName: "Glide", includeCalculator: true)
        session = GlideAssistantSession(provider: provider,
            instructions: pictureGap.map { policy + "\n\n" + $0.guidance } ?? policy,
            voice: voice, options: .init(includeCalculator: true, attachInitialObservation: true),
            pictureScope: { includeImages() ? .screen : .off }, settingsValid: settingsValid,
            needsApproval: needsApproval, onStatus: onStatus,
            onRequestApproval: { id, summary in
                owner()?.approvalID = id
                onRequestApproval(summary)
            }, onEvent: { owner()?.handle($0) })
        owner = { [weak self] in self }
    }

    func matches(_ other: TaskRoute) -> Bool {
        route.planSession == other.planSession &&
        route.provider == other.provider &&
        route.model == other.model &&
        route.address == other.address &&
        route.key == other.key
    }

    func recordPhysicalUserActivity() { session.recordPhysicalUserActivity() }
    func warmConnection() { session.warmConnection() }
    var canContinue: Bool { session.canContinue }

    func submit(_ text: String, spoken: Bool, reviewSharing: Bool) {
        // Permission can arrive mid-task, so name pictures whenever they are on.
        let content = route.pictures ? "text and screen pictures" : "text"
        let review = "Share the request, desktop window titles and app " + content + " with " + route.host + " for this task?"
        GlideRuntimeTrace.$sink.withValue(GlideTraceOutput.sink) {
            session.submit(text, spoken: spoken, sharingReview: reviewSharing ? review : nil)
        }
    }
    func interruptForSpeech() { session.interruptForSpeech() }
    func stop(reason: String = "Stopped by user") { session.stop(reason: reason) }
    func reset() { session.reset() }
    func resolveApproval(_ approved: Bool) {
        guard let id = approvalID else { return }
        approvalID = nil
        session.resolveApproval(id, approved: approved)
    }

    // Opt-in benchmark stdout only. No prompts, identifiers, or desktop data.
    private static func exchangeMeter() -> (@Sendable (GlideResponsesProvider.Exchange) -> Void)? {
        guard CommandLine.arguments.contains("--glide-benchmark-usage") else { return nil }
        return { sample in
            let fields: [String: Any] = [
                "incremental": sample.incremental, "retry": sample.retry,
                "sent": sample.sentBytes as Any? ?? NSNull(), "received": sample.receivedBytes,
                "messages": sample.messages, "ms": sample.elapsedMS
            ]
            if let bytes = try? JSONSerialization.data(withJSONObject: fields) {
                print("GLIDE_EXCHANGE " + String(decoding: bytes, as: UTF8.self))
                fflush(stdout)
            }
        }
    }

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

    private func handle(_ event: GlideAgentEvent) {
        // Record routing and receipt flags only. Never log tool arguments or user content.
        if CommandLine.arguments.contains("--glide-benchmark-usage") {
            switch event {
            case .toolFinished(let call, let result, _):
                let tool = session.host.tools.contains(where: { $0.name == call.name }) ? call.name : "unknown"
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
        default:
            break
        }
        onEvent(event)
    }
}
