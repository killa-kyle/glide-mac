import Foundation
import Combine

@MainActor final class TaskPreferences:ObservableObject {
    static let shared = TaskPreferences()
    private let store:UserDefaults
    @Published var mode:ApprovalMode {didSet {store.set(mode.rawValue,forKey:"task.approval")}}
    @Published var allowed:Set<String> {didSet {store.set(Array(allowed),forKey:"task.auto")}}
    @Published var symbolicHotKeys:Bool {didSet {store.set(symbolicHotKeys,forKey:"task.symbolicHotKeys")}}
    @Published var warmCapture:Bool {didSet {store.set(warmCapture,forKey:"task.warmCapture")}}
    @Published var autoTarget:Bool {didSet {store.set(autoTarget,forKey:"task.autoTarget")}}
    @Published var trusted:[String] {didSet {store.set(trusted,forKey:"task.apps")}}
    var workflows:[String:SavedWorkflow] {
        get {
            guard let data = store.data(forKey:"task.workflows") else {return [:]}
            return (try? JSONDecoder().decode([String:SavedWorkflow].self,from:data)) ?? [:]
        }
        set {store.set(try? JSONEncoder().encode(newValue),forKey:"task.workflows")}
    }
    init(store:UserDefaults = .standard) {
        self.store = store
        mode = ApprovalMode(rawValue:store.string(forKey:"task.approval") ?? "") ?? .ask
        allowed = Set(store.stringArray(forKey:"task.auto") ?? [])
        symbolicHotKeys = store.bool(forKey:"task.symbolicHotKeys")
        warmCapture = store.bool(forKey:"task.warmCapture")
        autoTarget = store.object(forKey:"task.autoTarget") as? Bool ?? (store === UserDefaults.standard)
        trusted = store.stringArray(forKey:"task.apps") ?? []
    }
}
