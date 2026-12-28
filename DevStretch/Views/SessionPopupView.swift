import AppKit
import SwiftUI

struct SessionPopupView: View {
    @ObservedObject var stateMachine: AppStateMachine

    var body: some View {
        let routine = stateMachine.sessionRoutine
        let index = stateMachine.currentExerciseIndex
        VStack(spacing: 12) {
            HStack {
                Text("Desk stretch · \(routine.durationLabel)")
                Spacer()
                Text("Step \(index + 1) of \(routine.exercises.count)")
                    .foregroundStyle(Color.accentColor)
            }
            .font(.subheadline.weight(.semibold))
            ProgressView(value: Double(index + 1), total: Double(routine.exercises.count))
                .accessibilityLabel("Exercise progress")
            if routine.exercises.indices.contains(index) {
                ExerciseStep(stateMachine: stateMachine, exercise: routine.exercises[index])
                    .id(index)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(width: 470, height: 610)
    }
}

private struct ExerciseStep: View {
    @ObservedObject var stateMachine: AppStateMachine
    let exercise: Exercise
    @State private var playback: ExercisePlayback
    @AppStorage("exerciseChimes") private var chimes = true
    @AppStorage("autoAdvance") private var autoAdvance = false

    init(stateMachine: AppStateMachine, exercise: Exercise) {
        self.stateMachine = stateMachine
        self.exercise = exercise
        let start = UserDefaults.standard.object(forKey: "autoStartExerciseTimer") as? Bool ?? true
        _playback = State(initialValue: ExercisePlayback(exercise, running: start))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ExerciseAnimationView(kind: exercise.animation, side: playback.side, playbackTime: playback.animationTime)
                .padding(10)
                .frame(height: 236)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))

            Text(exercise.title).font(.system(size: 21, weight: .bold, design: .rounded))
                .lineLimit(2).minimumScaleFactor(0.85)
            ScrollView {
                Text(exercise.displayCue)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            if exercise.bilateral {
                Picker("Exercise side", selection: Binding(
                    get: { playback.side },
                    set: { playback.select($0, at: ProcessInfo.processInfo.systemUptime) }
                )) {
                    Text("Left · \(exercise.perSideDuration)s").tag(StretchSide.left)
                    Text("Right · \(exercise.perSideDuration)s").tag(StretchSide.right)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            timer
            footer
        }
        .task(id: playback.running) {
            guard playback.running else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard stateMachine.state == .inSession,
                      stateMachine.currentExercise?.id == exercise.id, playback.running else { return }
                let previous = playback
                playback.tick(ProcessInfo.processInfo.systemUptime)
                if playback.finished {
                    sound("Glass")
                    if autoAdvance { stateMachine.markCurrentExerciseComplete() }
                    return
                }
                if (!previous.changingSide && playback.changingSide) ||
                    (!previous.changingSide && previous.rep != playback.rep && exercise.timingMode != .timedWithReps) {
                    sound("Tink")
                }
            }
        }
    }

    private var timer: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 5)
                Circle().trim(from: 0, to: playback.progress)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(playback.remaining)s").font(.headline.monospacedDigit()).minimumScaleFactor(0.7)
            }
            .frame(width: 64, height: 64)
            .accessibilityLabel("\(playback.remaining) seconds remaining")
            VStack(alignment: .leading, spacing: 4) {
                Text(playback.description).font(.headline).monospacedDigit()
                Text(playback.finished ? "Ready to continue" : playback.running ? "Timer running" : "Timer paused")
                    .foregroundStyle(.secondary).font(.caption)
            }
            Spacer()
            Button {
                playback.toggle(at: ProcessInfo.processInfo.systemUptime)
            } label: {
                Label(playback.running ? "Pause timer" : "Start timer", systemImage: playback.running ? "pause.fill" : "play.fill")
            }
            .keyboardShortcut(.space, modifiers: [])
            Button {
                playback = ExercisePlayback(exercise, running: false)
            } label: {
                Label("Reset timer", systemImage: "arrow.counterclockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
        }
        .labelStyle(.iconOnly)
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
    }

    private var footer: some View {
        HStack {
            if stateMachine.currentExerciseIndex > 0 {
                Button("Previous") { stateMachine.goToPreviousExercise() }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
            } else if stateMachine.canSnooze {
                Button("Snooze \(stateMachine.snoozeMinutes) min") { stateMachine.snooze() }
                Button("Skip") { stateMachine.skip() }
            } else {
                Button("Not Now") { stateMachine.cancelSessionEarly() }
            }
            Spacer()
            Button(stateMachine.isFinalExercise ? "Finish Session" : "Next Exercise") {
                stateMachine.markCurrentExerciseComplete()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
        .controlSize(.large)
    }

    private func sound(_ name: String) {
        guard chimes, let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = 0.45
        sound.play()
    }
}

struct CompletionView: View {
    @ObservedObject var stateMachine: AppStateMachine
    let close: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(.green)
            Text("Session complete").font(.title2.bold())
            Text("\(stateMachine.sessionRoutine.countLabel) · \(stateMachine.sessionRoutine.durationLabel) routine")
            Text(stateMachine.statusSubtitle).foregroundStyle(.secondary)
            Button("Done", action: close).keyboardShortcut(.defaultAction)
        }
        .frame(width: 360, height: 240)
        .task {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            if stateMachine.state != .inSession { close() }
        }
    }
}
