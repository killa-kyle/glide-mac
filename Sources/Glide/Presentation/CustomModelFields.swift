import SwiftUI

/// Edit a draft during first use, or the current route in model settings.
struct CustomModelFields: View {
    @Binding var route: TaskRoute

    var body: some View {
        Picker("Provider", selection: $route.provider) {
            ForEach(Connection.allCases, id: \.self) { provider in
                Text(provider.rawValue).tag(provider)
            }
        }
        .help(route.provider.url.isEmpty ? "Choose a provider" : route.provider.url)
        .onChange(of: route.provider) { _, provider in
            route.key = ""
            route.custom = ""
            route.desktopEngine = [.openai, .duplex, .chatStream].contains(provider)
            route.model = provider == .openai ? "gpt-4.1-mini" : ""
        }
        if route.provider.url.isEmpty {
            TextField(route.provider == .duplex ? "Streaming URL (wss://)" : "Chat Completions URL", text: $route.custom)
                .onChange(of: route.custom) { _, _ in route.key = "" }
        }
        if route.provider == .chatStream {
            Text("Use HTTPS or local HTTP on 127.0.0.1. Changes on screen can start another billable request.").font(.caption)
        }
        if route.provider == .duplex {
            Text("Use WSS or local ws://127.0.0.1. Glide streams approved observations and action results to your server.")
                .font(.caption)
                .help("For OpenRouter Realtime use wss://openrouter.ai/api/alpha/realtime with a vision model such as microsoft/azure-realtime. MiniCPM-o video uses /v1/realtime?mode=video.")
        }
        if route.provider == .openai {
            Toggle("Let OpenAI plan across apps when Glide selects apps", isOn: $route.desktopEngine)
        }
        TextField("Model ID", text: $route.model)
        SecureField(route.provider.local || route.duplex ? "Optional key" : "API key", text: $route.key)
    }
}
