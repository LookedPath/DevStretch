import Foundation

enum ExerciseAnimationKind: String, Codable, CaseIterable, Sendable {
    case jawUnload
    case chinTucks
    case upperTrapezius
    case levatorScapulae
    case shoulderBladeReset
}

enum AnimationVisualStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case anatomicalAtlas
    case biomechanicalJoint
    case editorialFigure

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anatomicalAtlas:
            return "Anatomical"
        case .biomechanicalJoint:
            return "X-Ray"
        case .editorialFigure:
            return "Coach"
        }
    }

    var subtitle: String {
        switch self {
        case .anatomicalAtlas:
            return "Sculpted human contours with highlighted target muscle fibers & anatomical landmarks"
        case .biomechanicalJoint:
            return "Articulated skeletal joints, cervical C1–C7 alignment chain, and degree/glide vectors"
        case .editorialFigure:
            return "Warm shaded character illustration with natural posture proportions and clean motion guides"
        }
    }
}

enum StretchSide: String, Sendable {
    case left = "Left Side"
    case right = "Right Side"
}

enum ExerciseTimingMode: String, Codable, Equatable, Sendable {
    case timedWithReps
    case holdAndReps
    case bilateralHold
}

struct Exercise: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var cue: String
    var timingMode: ExerciseTimingMode
    var durationSeconds: Int
    var holdSeconds: Int
    var reps: Int
    var bilateral: Bool
    let animation: ExerciseAnimationKind

    init(
        id: String,
        title: String,
        cue: String,
        timingMode: ExerciseTimingMode,
        durationSeconds: Int,
        holdSeconds: Int,
        reps: Int,
        bilateral: Bool,
        animation: ExerciseAnimationKind
    ) {
        self.id = id
        self.title = title
        self.cue = cue
        self.timingMode = timingMode
        self.durationSeconds = durationSeconds
        self.holdSeconds = holdSeconds
        self.reps = reps
        self.bilateral = bilateral
        self.animation = animation
        normalizeTiming()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        cue = try container.decode(String.self, forKey: .cue)
        bilateral = try container.decodeIfPresent(Bool.self, forKey: .bilateral) ?? false
        animation = try container.decode(ExerciseAnimationKind.self, forKey: .animation)

        let rawDuration = try container.decodeIfPresent(Int.self, forKey: .durationSeconds) ?? 20
        if let decodedMode = try container.decodeIfPresent(ExerciseTimingMode.self, forKey: .timingMode) {
            timingMode = decodedMode
        } else if bilateral {
            timingMode = .bilateralHold
        } else if id == "jaw_unload" {
            timingMode = .timedWithReps
        } else {
            timingMode = .holdAndReps
        }

        switch timingMode {
        case .timedWithReps:
            durationSeconds = max(5, rawDuration)
            holdSeconds = try container.decodeIfPresent(Int.self, forKey: .holdSeconds) ?? 5
            reps = try container.decodeIfPresent(Int.self, forKey: .reps) ?? 4
        case .holdAndReps:
            let defaultHold = try container.decodeIfPresent(Int.self, forKey: .holdSeconds) ?? 5
            let defaultReps = try container.decodeIfPresent(Int.self, forKey: .reps) ?? max(1, rawDuration / max(1, defaultHold))
            holdSeconds = max(2, defaultHold)
            reps = max(1, defaultReps)
            durationSeconds = 0
        case .bilateralHold:
            let defaultReps = try container.decodeIfPresent(Int.self, forKey: .reps) ?? 1
            let defaultHold = try container.decodeIfPresent(Int.self, forKey: .holdSeconds) ?? max(5, rawDuration / (max(1, min(30, defaultReps)) * 2))
            holdSeconds = max(5, defaultHold)
            reps = max(1, defaultReps)
            durationSeconds = 0
        }
        normalizeTiming()
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, cue, timingMode, durationSeconds, holdSeconds, reps, bilateral, animation
    }

    mutating func normalizeTiming() {
        reps = max(1, min(30, reps))
        switch timingMode {
        case .timedWithReps:
            durationSeconds = max(10, min(300, durationSeconds))
            bilateral = false
        case .holdAndReps:
            holdSeconds = max(2, min(60, holdSeconds))
            durationSeconds = holdSeconds * reps
            bilateral = false
        case .bilateralHold:
            holdSeconds = max(5, min(120, holdSeconds))
            durationSeconds = holdSeconds * reps * 2
            bilateral = true
        }
    }

    var perSideDuration: Int {
        bilateral ? max(1, durationSeconds / 2) : durationSeconds
    }

    var displayCue: String {
        if id == "jaw_unload" {
            return "Tongue tip behind upper front teeth (\"N\" spot), lips closed, teeth slightly apart. Do \(reps) slow, small jaw \(reps == 1 ? "hinge" : "hinges"), then gently massage cheeks (masseters) and temples."
        }
        return cue
    }

    var repsSummary: String {
        switch timingMode {
        case .timedWithReps:
            return "\(reps) slow \(reps == 1 ? "hinge" : "hinges") + gentle massage"
        case .holdAndReps:
            return "Hold \(holdSeconds)s × \(reps) \(reps == 1 ? "rep" : "reps")"
        case .bilateralHold:
            if reps == 1 {
                return "\(holdSeconds)s left · \(holdSeconds)s right"
            }
            return "\(holdSeconds)s × \(reps) left · \(holdSeconds)s × \(reps) right"
        }
    }

    var formattedDurationLabel: String {
        if bilateral {
            let half = perSideDuration
            return "\(durationSeconds)s — \(half)s left / \(half)s right"
        }
        return "\(durationSeconds)s"
    }
}

struct RoutineDocument: Codable, Equatable, Sendable {
    var routineTitle: String
    var exercises: [Exercise]

    var countLabel: String {
        exercises.count == 1 ? "1 exercise" : "\(exercises.count) exercises"
    }

    var durationLabel: String {
        let seconds = exercises.reduce(0) { $0 + $1.durationSeconds }
        if seconds < 60 { return "\(seconds)s" }
        return seconds % 60 == 0 ? "\(seconds / 60) min" : "\(seconds / 60)m \(seconds % 60)s"
    }

    static let fallback = RoutineDocument(
        routineTitle: "2-Minute Desk Stretch & Jaw Reset",
        exercises: [
            Exercise(
                id: "jaw_unload",
                title: "Jaw Unload",
                cue: "Tongue tip behind upper front teeth (\"N\" spot), lips closed, teeth slightly apart.",
                timingMode: .timedWithReps,
                durationSeconds: 20,
                holdSeconds: 5,
                reps: 4,
                bilateral: false,
                animation: .jawUnload
            ),
            Exercise(
                id: "chin_tucks",
                title: "Chin Tucks",
                cue: "Sit tall, look straight ahead, glide chin straight back (no tilting).",
                timingMode: .holdAndReps,
                durationSeconds: 20,
                holdSeconds: 5,
                reps: 4,
                bilateral: false,
                animation: .chinTucks
            ),
            Exercise(
                id: "upper_trapezius",
                title: "Upper Trapezius Stretch",
                cue: "Anchor one hand under the chair edge, gently tilt ear toward the opposite shoulder. Keep tension mild (3–4/10).",
                timingMode: .bilateralHold,
                durationSeconds: 30,
                holdSeconds: 15,
                reps: 1,
                bilateral: true,
                animation: .upperTrapezius
            ),
            Exercise(
                id: "levator_scapulae",
                title: "Seated Levator Scapulae Stretch",
                cue: "Anchor one hand under the chair, turn head 45°, gently guide chin down toward the opposite armpit.",
                timingMode: .bilateralHold,
                durationSeconds: 30,
                holdSeconds: 15,
                reps: 1,
                bilateral: true,
                animation: .levatorScapulae
            ),
            Exercise(
                id: "shoulder_blade_reset",
                title: "Shoulder Blade Reset",
                cue: "Draw shoulder blades back and down (away from ears).",
                timingMode: .holdAndReps,
                durationSeconds: 20,
                holdSeconds: 5,
                reps: 4,
                bilateral: false,
                animation: .shoulderBladeReset
            )
        ]
    )
}

/// Elapsed time includes the side change. Exercise duration counts only active movement.
struct ExercisePlayback {
    let exercise: Exercise
    private(set) var elapsed: TimeInterval = 0
    private(set) var running: Bool
    private var lastTick: TimeInterval
    static let switchDuration: TimeInterval = 2

    init(_ exercise: Exercise, running: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.exercise = exercise
        self.running = running
        lastTick = now
    }

    private var midpoint: Double { Double(exercise.perSideDuration) }
    private var secondStart: Double { midpoint + Self.switchDuration }
    var changingSide: Bool { exercise.bilateral && elapsed >= midpoint && elapsed < secondStart }
    var side: StretchSide { exercise.bilateral && elapsed >= secondStart ? .right : .left }
    var activeTime: Double {
        guard exercise.bilateral, elapsed >= midpoint else { return elapsed }
        return max(midpoint, elapsed - Self.switchDuration)
    }
    var remaining: Int { max(0, Int(ceil(Double(exercise.durationSeconds) - activeTime))) }
    var finished: Bool { remaining == 0 }
    var progress: Double { activeTime / Double(exercise.durationSeconds) }
    var rep: Int {
        let local = activeTime - (side == .right ? midpoint : 0)
        return min(exercise.reps, Int(local) / max(1, exercise.holdSeconds) + 1)
    }
    var animationTime: Double {
        if exercise.timingMode == .timedWithReps {
            if progress >= 0.5 { return min(7.99, progress * 8) }
            return (progress * 2 * Double(exercise.reps)).truncatingRemainder(dividingBy: 1) * 2
        }
        let phase = activeTime.truncatingRemainder(dividingBy: Double(exercise.holdSeconds))
        return phase / Double(exercise.holdSeconds) * (exercise.bilateral ? 5.5 : 5)
    }
    var description: String {
        if finished { return "Step complete" }
        if changingSide { return "Switch to the right" }
        if exercise.timingMode == .timedWithReps {
            return progress >= 0.5 ? "Gentle massage" : "Hinge \(Int(progress * 2 * Double(exercise.reps)) + 1) of \(exercise.reps)"
        }
        let prefix = exercise.bilateral ? (side == .left ? "Left" : "Right") : "Rep"
        let hold = exercise.holdSeconds - Int(activeTime) % exercise.holdSeconds
        if exercise.reps == 1 { return "\(exercise.bilateral ? prefix : "Hold") · \(hold)s" }
        return "\(prefix) \(rep) of \(exercise.reps) · \(hold)s"
    }

    mutating func tick(_ now: TimeInterval) {
        guard running else { return }
        elapsed += max(0, now - lastTick)
        lastTick = now
        if finished { running = false }
    }

    mutating func toggle(at now: TimeInterval) {
        if finished { elapsed = 0 }
        running.toggle()
        lastTick = now
    }

    mutating func select(_ side: StretchSide, at now: TimeInterval) {
        guard exercise.bilateral else { return }
        elapsed = side == .left ? 0 : secondStart
        lastTick = now
    }
}
