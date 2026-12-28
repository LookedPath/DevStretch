import SwiftUI

struct ExerciseAnimationView: View {
    let kind: ExerciseAnimationKind
    let side: StretchSide
    var playbackTime: TimeInterval? = nil
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage("reduceMotion") private var reduceMotion = false
    var styleOverride: AnimationVisualStyle? = nil

    @AppStorage("animationVisualStyle") private var storedStyleRaw: String = AnimationVisualStyle.anatomicalAtlas.rawValue

    private var activeStyle: AnimationVisualStyle {
        if let styleOverride {
            return styleOverride
        }
        return AnimationVisualStyle(rawValue: storedStyleRaw) ?? .anatomicalAtlas
    }

    var body: some View {
        let still = systemReduceMotion || reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: still || playbackTime != nil)) { timeline in
            let t = still ? (kind == .jawUnload ? ((playbackTime ?? 0) >= 4 ? 5.0 : 1.0) : 2.0)
                : (playbackTime ?? timeline.date.timeIntervalSinceReferenceDate)
            ZStack(alignment: .bottom) {
                switch kind {
                case .jawUnload:
                    JawUnloadAnimation(time: t, style: activeStyle)
                case .chinTucks:
                    ChinTuckAnimation(time: t, style: activeStyle)
                case .upperTrapezius:
                    UpperTrapeziusAnimation(time: t, side: side, style: activeStyle)
                case .levatorScapulae:
                    LevatorScapulaeAnimation(time: t, side: side, style: activeStyle)
                case .shoulderBladeReset:
                    ShoulderBladeResetAnimation(time: t, style: activeStyle)
                }
            }
        }
    }
}

enum AnimationPalette {
    static let outline = Color.primary.opacity(0.78)
    static let softOutline = Color.primary.opacity(0.45)
    static let bodyFill = Color.primary.opacity(0.07)
    static let xrayFill = Color.cyan.opacity(0.07)
    static let boneStroke = Color.cyan
    static let editorialSkin = Color(red: 0.93, green: 0.76, blue: 0.65).opacity(0.48)
    static let editorialHair = Color.primary.opacity(0.68)
    static let editorialShirt = Color.accentColor.opacity(0.22)
    static let guideLine = Color.secondary.opacity(0.42)
    static let accent = Color.accentColor
    static let muscleFiber = Color(red: 0.95, green: 0.42, blue: 0.28)
    static let holdGlow = Color.green

    /// Smooth 0 -> 1 -> 0 hold envelope: ease in, hold plateau, ease out, brief rest.
    static func holdEnvelope(time: TimeInterval, period: TimeInterval) -> Double {
        let phase = (time.truncatingRemainder(dividingBy: period)) / period
        switch phase {
        case 0.0..<0.22:
            let u = phase / 0.22
            return 0.5 - 0.5 * cos(.pi * u)
        case 0.22..<0.68:
            return 1.0
        case 0.68..<0.88:
            let u = (phase - 0.68) / 0.20
            return 0.5 + 0.5 * cos(.pi * u)
        default:
            return 0.0
        }
    }

    static func drawArrow(
        in context: inout GraphicsContext,
        from start: CGPoint,
        to end: CGPoint,
        color: Color,
        lineWidth: CGFloat = 2.0,
        headLength: CGFloat = 6.5
    ) {
        var line = Path()
        line.move(to: start)
        line.addLine(to: end)
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

        let angle = atan2(end.y - start.y, end.x - start.x)
        let wing1 = CGPoint(
            x: end.x - headLength * cos(angle - .pi / 6),
            y: end.y - headLength * sin(angle - .pi / 6)
        )
        let wing2 = CGPoint(
            x: end.x - headLength * cos(angle + .pi / 6),
            y: end.y - headLength * sin(angle + .pi / 6)
        )
        var head = Path()
        head.move(to: wing1)
        head.addLine(to: end)
        head.addLine(to: wing2)
        context.stroke(
            head,
            with: .color(color),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    static func drawJointNode(
        in context: inout GraphicsContext,
        at point: CGPoint,
        radius: CGFloat = 3.6,
        color: Color = AnimationPalette.boneStroke
    ) {
        let outer = CGRect(x: point.x - radius - 2, y: point.y - radius - 2, width: (radius + 2) * 2, height: (radius + 2) * 2)
        let inner = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: outer), with: .color(color.opacity(0.20)))
        context.fill(Path(ellipseIn: inner), with: .color(color))
    }

    /// Draws an anatomically proportioned human cranium, jawline, ears, and style-specific details
    /// centered horizontally at x=0 with cervical pivot at (0, 0).
    static func drawAnteriorHead(
        in layer: inout GraphicsContext,
        style: AnimationVisualStyle,
        yaw: CGFloat = 0,     // -1...+1 (e.g. ±0.65 for 45° head turn)
        nod: CGFloat = 0      // 0...+1 downward chin nod
    ) {
        let nodOffset = nod * 7.0
        let craniumTop: CGFloat = -70 + nodOffset * 0.5
        let chinY: CGFloat = -11 + nodOffset
        let cheekY: CGFloat = -36 + nodOffset * 0.6

        let leftEarScale = max(0.25, 1.0 + yaw * 0.55)
        let rightEarScale = max(0.25, 1.0 - yaw * 0.55)
        let earBaseY: CGFloat = -42 + nodOffset * 0.55

        let leftEarRect = CGRect(x: -24.5 - 4.5 * leftEarScale, y: earBaseY - 7, width: 5.5 * leftEarScale, height: 14)
        let rightEarRect = CGRect(x: 24.5 - 1.0 * rightEarScale, y: earBaseY - 7, width: 5.5 * rightEarScale, height: 14)

        let fillStyle: Color = {
            switch style {
            case .anatomicalAtlas: return bodyFill
            case .biomechanicalJoint: return xrayFill
            case .editorialFigure: return editorialSkin
            }
        }()
        let strokeColor: Color = (style == .biomechanicalJoint) ? boneStroke.opacity(0.65) : outline

        for earRect in [leftEarRect, rightEarRect] where earRect.width > 1.6 {
            let earPath = Path(roundedRect: earRect, cornerRadius: 3)
            layer.fill(earPath, with: .color(fillStyle))
            layer.stroke(earPath, with: .color(strokeColor), lineWidth: 1.5)
        }

        let chinX = yaw * 6.5
        var skull = Path()
        skull.move(to: CGPoint(x: 0, y: craniumTop))
        skull.addCurve(
            to: CGPoint(x: 24.5, y: cheekY),
            control1: CGPoint(x: 17, y: craniumTop),
            control2: CGPoint(x: 26, y: craniumTop + 16)
        )
        skull.addCurve(
            to: CGPoint(x: chinX, y: chinY),
            control1: CGPoint(x: 23.5, y: cheekY + 13),
            control2: CGPoint(x: 13 + chinX * 0.5, y: chinY + 0.5)
        )
        skull.addCurve(
            to: CGPoint(x: -24.5, y: cheekY),
            control1: CGPoint(x: -13 + chinX * 0.5, y: chinY + 0.5),
            control2: CGPoint(x: -23.5, y: cheekY + 13)
        )
        skull.addCurve(
            to: CGPoint(x: 0, y: craniumTop),
            control1: CGPoint(x: -26, y: craniumTop + 16),
            control2: CGPoint(x: -17, y: craniumTop)
        )
        skull.closeSubpath()

        layer.fill(skull, with: .color(fillStyle))
        layer.stroke(skull, with: .color(strokeColor), lineWidth: 2.0)

        let featureX = yaw * 9.5
        let eyeY = -43 + nodOffset * 0.8

        switch style {
        case .anatomicalAtlas:
            var nose = Path()
            nose.move(to: CGPoint(x: featureX, y: eyeY - 3))
            nose.addLine(to: CGPoint(x: featureX + yaw * 2.2, y: eyeY + 11))
            nose.addLine(to: CGPoint(x: featureX, y: eyeY + 12.5))
            layer.stroke(nose, with: .color(softOutline), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))

            for sideSign in [-1.0 as CGFloat, 1.0 as CGFloat] {
                let ex = featureX + sideSign * 9.5 * (1.0 - abs(yaw) * 0.18)
                var brow = Path()
                brow.move(to: CGPoint(x: ex - 4, y: eyeY - 3))
                brow.addQuadCurve(to: CGPoint(x: ex + 4, y: eyeY - 3), control: CGPoint(x: ex, y: eyeY - 5))
                layer.stroke(brow, with: .color(softOutline), lineWidth: 1.3)
            }

        case .biomechanicalJoint:
            var vAxis = Path()
            vAxis.move(to: CGPoint(x: featureX * 0.7, y: craniumTop + 6))
            vAxis.addQuadCurve(
                to: CGPoint(x: chinX, y: chinY - 3),
                control: CGPoint(x: featureX, y: (craniumTop + chinY) / 2)
            )
            var hAxis = Path()
            hAxis.move(to: CGPoint(x: -21, y: eyeY))
            hAxis.addQuadCurve(
                to: CGPoint(x: 21, y: eyeY),
                control: CGPoint(x: featureX, y: eyeY + nod * 4)
            )
            layer.stroke(vAxis, with: .color(boneStroke.opacity(0.6)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
            layer.stroke(hAxis, with: .color(boneStroke.opacity(0.6)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
            drawJointNode(in: &layer, at: CGPoint(x: 0, y: -12), radius: 3.2)

        case .editorialFigure:
            var hair = Path()
            hair.move(to: CGPoint(x: -24, y: cheekY - 6))
            hair.addCurve(
                to: CGPoint(x: 24, y: cheekY - 6),
                control1: CGPoint(x: -25, y: craniumTop - 5),
                control2: CGPoint(x: 25, y: craniumTop - 5)
            )
            hair.addQuadCurve(
                to: CGPoint(x: -24, y: cheekY - 6),
                control: CGPoint(x: featureX * 0.5, y: craniumTop + 17)
            )
            layer.fill(hair, with: .color(editorialHair))

            for sideSign in [-1.0 as CGFloat, 1.0 as CGFloat] {
                let ex = featureX + sideSign * 9.0 * (1.0 - abs(yaw) * 0.2)
                var calmEye = Path()
                calmEye.move(to: CGPoint(x: ex - 3.5, y: eyeY + 1))
                calmEye.addQuadCurve(to: CGPoint(x: ex + 3.5, y: eyeY + 1), control: CGPoint(x: ex, y: eyeY + 3.2))
                layer.stroke(calmEye, with: .color(outline), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }

            var smile = Path()
            smile.move(to: CGPoint(x: featureX - 4.5, y: eyeY + 18))
            smile.addQuadCurve(to: CGPoint(x: featureX + 4.5, y: eyeY + 18), control: CGPoint(x: featureX, y: eyeY + 20))
            layer.stroke(smile, with: .color(softOutline), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }
    }

    /// Draws anatomically contoured shoulders, clavicles, sternal notch, torso, and chair seat edge.
    static func drawAnteriorTorsoAndChair(
        in context: inout GraphicsContext,
        cx: CGFloat,
        cy: CGFloat,
        style: AnimationVisualStyle,
        leftShoulderDrop: CGFloat = 0,
        rightShoulderDrop: CGFloat = 0
    ) {
        let seatY = cy + 72
        let leftShoulder = CGPoint(x: cx - 54, y: cy + 19 + leftShoulderDrop)
        let rightShoulder = CGPoint(x: cx + 54, y: cy + 19 + rightShoulderDrop)
        let neckLeft = CGPoint(x: cx - 12, y: cy + 3)
        let neckRight = CGPoint(x: cx + 12, y: cy + 3)
        let sternalNotch = CGPoint(x: cx, y: cy + 17)

        let chairRect = CGRect(x: cx - 86, y: seatY, width: 172, height: 7)
        let chairPath = Path(roundedRect: chairRect, cornerRadius: 3.5)
        context.fill(chairPath, with: .color(guideLine.opacity(0.45)))
        context.stroke(chairPath, with: .color(guideLine), lineWidth: 1.4)

        var torso = Path()
        torso.move(to: CGPoint(x: cx - 44, y: seatY))
        torso.addCurve(
            to: leftShoulder,
            control1: CGPoint(x: cx - 46, y: cy + 48),
            control2: CGPoint(x: cx - 60, y: cy + 31 + leftShoulderDrop)
        )
        torso.addCurve(
            to: neckLeft,
            control1: CGPoint(x: cx - 38, y: cy + 12 + leftShoulderDrop * 0.5),
            control2: CGPoint(x: cx - 22, y: cy + 9)
        )
        torso.addLine(to: CGPoint(x: cx - 11, y: cy - 8))
        torso.addLine(to: CGPoint(x: cx + 11, y: cy - 8))
        torso.addLine(to: neckRight)
        torso.addCurve(
            to: rightShoulder,
            control1: CGPoint(x: cx + 22, y: cy + 9),
            control2: CGPoint(x: cx + 38, y: cy + 12 + rightShoulderDrop * 0.5)
        )
        torso.addCurve(
            to: CGPoint(x: cx + 44, y: seatY),
            control1: CGPoint(x: cx + 60, y: cy + 31 + rightShoulderDrop),
            control2: CGPoint(x: cx + 46, y: cy + 48)
        )
        torso.closeSubpath()

        switch style {
        case .anatomicalAtlas:
            context.fill(torso, with: .color(bodyFill))
            context.stroke(torso, with: .color(outline), lineWidth: 2.0)

            var clavicles = Path()
            clavicles.move(to: CGPoint(x: leftShoulder.x + 6, y: leftShoulder.y + 2))
            clavicles.addQuadCurve(
                to: CGPoint(x: cx - 4, y: sternalNotch.y),
                control: CGPoint(x: cx - 26, y: cy + 13 + leftShoulderDrop * 0.5)
            )
            clavicles.addQuadCurve(
                to: CGPoint(x: cx + 4, y: sternalNotch.y),
                control: CGPoint(x: cx, y: sternalNotch.y + 3.5)
            )
            clavicles.addQuadCurve(
                to: CGPoint(x: rightShoulder.x - 6, y: rightShoulder.y + 2),
                control: CGPoint(x: cx + 26, y: cy + 13 + rightShoulderDrop * 0.5)
            )
            context.stroke(clavicles, with: .color(softOutline), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            var scm = Path()
            scm.move(to: CGPoint(x: cx - 10, y: cy - 6))
            scm.addLine(to: CGPoint(x: cx - 3, y: sternalNotch.y))
            scm.move(to: CGPoint(x: cx + 10, y: cy - 6))
            scm.addLine(to: CGPoint(x: cx + 3, y: sternalNotch.y))
            context.stroke(scm, with: .color(softOutline.opacity(0.6)), lineWidth: 1.1)

        case .biomechanicalJoint:
            context.fill(torso, with: .color(xrayFill))
            context.stroke(torso, with: .color(boneStroke.opacity(0.55)), lineWidth: 1.6)

            var skeleton = Path()
            skeleton.move(to: leftShoulder)
            skeleton.addLine(to: sternalNotch)
            skeleton.addLine(to: rightShoulder)
            skeleton.move(to: sternalNotch)
            skeleton.addLine(to: CGPoint(x: cx, y: seatY - 4))
            context.stroke(skeleton, with: .color(boneStroke.opacity(0.75)), lineWidth: 2.0)

            drawJointNode(in: &context, at: leftShoulder)
            drawJointNode(in: &context, at: rightShoulder)
            drawJointNode(in: &context, at: sternalNotch, radius: 3.0)

        case .editorialFigure:
            let neckPatch = Path(roundedRect: CGRect(x: cx - 12, y: cy - 10, width: 24, height: 28), cornerRadius: 6)
            context.fill(neckPatch, with: .color(editorialSkin))

            var shirt = Path()
            shirt.move(to: CGPoint(x: cx - 44, y: seatY))
            shirt.addCurve(
                to: leftShoulder,
                control1: CGPoint(x: cx - 46, y: cy + 48),
                control2: CGPoint(x: cx - 60, y: cy + 31 + leftShoulderDrop)
            )
            shirt.addQuadCurve(
                to: CGPoint(x: cx - 15, y: cy + 12),
                control: CGPoint(x: cx - 34, y: cy + 13 + leftShoulderDrop * 0.5)
            )
            shirt.addQuadCurve(
                to: CGPoint(x: cx + 15, y: cy + 12),
                control: CGPoint(x: cx, y: cy + 23)
            )
            shirt.addQuadCurve(
                to: rightShoulder,
                control: CGPoint(x: cx + 34, y: cy + 13 + rightShoulderDrop * 0.5)
            )
            shirt.addCurve(
                to: CGPoint(x: cx + 44, y: seatY),
                control1: CGPoint(x: cx + 60, y: cy + 31 + rightShoulderDrop),
                control2: CGPoint(x: cx + 46, y: cy + 48)
            )
            shirt.closeSubpath()

            context.fill(shirt, with: .color(editorialShirt))
            context.stroke(torso, with: .color(outline), lineWidth: 1.9)

            var collar = Path()
            collar.move(to: CGPoint(x: cx - 15, y: cy + 12))
            collar.addQuadCurve(to: CGPoint(x: cx + 15, y: cy + 12), control: CGPoint(x: cx, y: cy + 23))
            context.stroke(collar, with: .color(outline.opacity(0.7)), lineWidth: 1.7)
        }
    }
}

struct AnimationStageCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
    }
}
