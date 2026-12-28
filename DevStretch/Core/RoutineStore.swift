import Combine
import Foundation

@MainActor
final class RoutineStore: ObservableObject {
    static let customRoutineDefaultsKey = "customRoutineDocumentData"

    @Published var routine: RoutineDocument = .fallback {
        didSet {
            persistCustomizations()
        }
    }

    @Published private(set) var disabled: Set<String> = [] {
        didSet { defaults.set(Array(disabled), forKey: "disabledExerciseIDs") }
    }

    var activeRoutine: RoutineDocument {
        var result = routine
        result.exercises.removeAll { disabled.contains($0.id) }
        return result.exercises.isEmpty ? routine : result
    }

    func setEnabled(_ enabled: Bool, id: String) {
        if enabled { disabled.remove(id) }
        else if activeRoutine.exercises.count > 1 { disabled.insert(id) }
    }

    func move(_ id: String, by offset: Int) {
        guard let index = routine.exercises.firstIndex(where: { $0.id == id }),
              routine.exercises.indices.contains(index + offset) else { return }
        var copy = routine
        copy.exercises.swapAt(index, index + offset)
        routine = copy
    }

    private let defaults: UserDefaults
    private var isLoading = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
        let saved = Set(defaults.stringArray(forKey: "disabledExerciseIDs") ?? [])
        if routine.exercises.contains(where: { !saved.contains($0.id) }) { disabled = saved }
    }

    var bundledRoutineURL: URL? {
        if let mainURL = Bundle.main.url(forResource: "routine", withExtension: "json") {
            return mainURL
        }
        #if SWIFT_PACKAGE
        if let moduleURL = Bundle.module.url(forResource: "routine", withExtension: "json") {
            return moduleURL
        }
        #endif
        return nil
    }

    var isCustomized: Bool {
        !disabled.isEmpty || routine != defaultRoutine()
    }

    private lazy var bundled = loadBundledRoutine()

    func defaultRoutine() -> RoutineDocument { bundled }

    private func loadBundledRoutine() -> RoutineDocument {
        if let bundledURL = bundledRoutineURL,
           let data = try? Data(contentsOf: bundledURL),
           let decoded = try? JSONDecoder().decode(RoutineDocument.self, from: data),
           !decoded.exercises.isEmpty, Set(decoded.exercises.map(\.id)).count == decoded.exercises.count {
            return decoded
        }
        return .fallback
    }

    func reload() {
        isLoading = true
        defer { isLoading = false }

        if let savedData = defaults.data(forKey: Self.customRoutineDefaultsKey),
           let decoded = try? JSONDecoder().decode(RoutineDocument.self, from: savedData),
           !decoded.exercises.isEmpty, Set(decoded.exercises.map(\.id)).count == decoded.exercises.count {
            routine = decoded
            return
        }

        routine = defaultRoutine()
    }

    func updateExercise(_ updated: Exercise) {
        guard let idx = routine.exercises.firstIndex(where: { $0.id == updated.id }) else { return }
        var normalized = updated
        normalized.normalizeTiming()
        routine.exercises[idx] = normalized
    }

    func resetToDefaults() {
        isLoading = true
        disabled = []
        defaults.removeObject(forKey: Self.customRoutineDefaultsKey)
        routine = defaultRoutine()
        isLoading = false
    }

    private func persistCustomizations() {
        guard !isLoading else { return }
        if let encoded = try? JSONEncoder().encode(routine) {
            defaults.set(encoded, forKey: Self.customRoutineDefaultsKey)
        }
    }
}
