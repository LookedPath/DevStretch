import Combine
import Foundation

@MainActor
final class RoutineStore: ObservableObject {
    static let customRoutineDefaultsKey = "customRoutineDocumentData"
    static let overridesDefaultsKey = "customRoutineOverrides.v1"

    private struct RoutineOverrides: Codable, Equatable {
        struct Timing: Codable, Equatable {
            var durationSeconds: Int
            var holdSeconds: Int
            var reps: Int
        }
        var order: [String]
        var timings: [String: Timing]
    }

    @Published private(set) var routine: RoutineDocument = .fallback {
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
    private let baseRoutineOverride: RoutineDocument?
    private var isLoading = false

    init(defaults: UserDefaults = .standard, baseRoutine: RoutineDocument? = nil) {
        self.defaults = defaults
        self.baseRoutineOverride = baseRoutine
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

    func defaultRoutine() -> RoutineDocument { baseRoutineOverride ?? bundled }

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

        let base = defaultRoutine()
        if let data = defaults.data(forKey: Self.overridesDefaultsKey),
           let overrides = try? JSONDecoder().decode(RoutineOverrides.self, from: data) {
            routine = apply(overrides, to: base)
            return
        }

        if let savedData = defaults.data(forKey: Self.customRoutineDefaultsKey),
           let decoded = try? JSONDecoder().decode(RoutineDocument.self, from: savedData),
           !decoded.exercises.isEmpty, Set(decoded.exercises.map(\.id)).count == decoded.exercises.count {
            let overrides = makeOverrides(for: decoded, relativeTo: base)
            if overrides.order != base.exercises.map(\.id) || !overrides.timings.isEmpty,
               let encoded = try? JSONEncoder().encode(overrides) {
                defaults.set(encoded, forKey: Self.overridesDefaultsKey)
            } else {
                defaults.removeObject(forKey: Self.overridesDefaultsKey)
            }
            defaults.removeObject(forKey: Self.customRoutineDefaultsKey)
            routine = apply(overrides, to: base)
            return
        }

        routine = base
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
        defaults.removeObject(forKey: Self.overridesDefaultsKey)
        defaults.removeObject(forKey: Self.customRoutineDefaultsKey)
        routine = defaultRoutine()
        isLoading = false
    }

    private func makeOverrides(for current: RoutineDocument, relativeTo base: RoutineDocument) -> RoutineOverrides {
        let baseByID = Dictionary(uniqueKeysWithValues: base.exercises.map { ($0.id, $0) })
        var timings: [String: RoutineOverrides.Timing] = [:]
        for exercise in current.exercises {
            guard let baseExercise = baseByID[exercise.id] else { continue }
            if exercise.durationSeconds != baseExercise.durationSeconds
                || exercise.holdSeconds != baseExercise.holdSeconds
                || exercise.reps != baseExercise.reps {
                timings[exercise.id] = RoutineOverrides.Timing(
                    durationSeconds: exercise.durationSeconds,
                    holdSeconds: exercise.holdSeconds,
                    reps: exercise.reps
                )
            }
        }
        return RoutineOverrides(order: current.exercises.map(\.id), timings: timings)
    }

    private func apply(_ overrides: RoutineOverrides, to base: RoutineDocument) -> RoutineDocument {
        var byID = Dictionary(uniqueKeysWithValues: base.exercises.map { ($0.id, $0) })
        for (id, timing) in overrides.timings {
            guard var exercise = byID[id] else { continue }
            exercise.durationSeconds = timing.durationSeconds
            exercise.holdSeconds = timing.holdSeconds
            exercise.reps = timing.reps
            exercise.normalizeTiming()
            byID[id] = exercise
        }

        var ordered: [Exercise] = []
        var seen = Set<String>()
        for id in overrides.order {
            guard let exercise = byID[id], seen.insert(id).inserted else { continue }
            ordered.append(exercise)
        }
        for exercise in base.exercises where seen.insert(exercise.id).inserted {
            if let updated = byID[exercise.id] {
                ordered.append(updated)
            }
        }
        var result = base
        result.exercises = ordered.isEmpty ? base.exercises : ordered
        return result
    }

    private func persistCustomizations() {
        guard !isLoading else { return }
        let base = defaultRoutine()
        guard routine != base else {
            defaults.removeObject(forKey: Self.overridesDefaultsKey)
            return
        }
        let overrides = makeOverrides(for: routine, relativeTo: base)
        if let encoded = try? JSONEncoder().encode(overrides) {
            defaults.set(encoded, forKey: Self.overridesDefaultsKey)
        }
    }
}
