import SwiftUI

struct ShoulderBladeResetAnimation: View {
    let time: TimeInterval
    let style: AnimationVisualStyle

    var body: some View {
        let progress = CGFloat(AnimationPalette.holdEnvelope(time: time, period: 5.0))

        VStack(spacing: 4) {
            Canvas { context, size in
                let cx = size.width / 2
                let cy = size.height / 2 - 2

                let shoulderDrop = progress * 7.5

                let fillColor: Color = {
                    switch style {
                    case .anatomicalAtlas: return AnimationPalette.bodyFill
                    case .biomechanicalJoint: return AnimationPalette.xrayFill
                    case .editorialFigure: return AnimationPalette.editorialShirt
                    }
                }()
                let strokeColor: Color = (style == .biomechanicalJoint)
                    ? AnimationPalette.boneStroke.opacity(0.65)
                    : AnimationPalette.outline

                let headCenterY = cy - 54
                for sign in [-1.0 as CGFloat, 1.0 as CGFloat] {
                    let earRect = CGRect(x: cx + sign * 21 - 2.5, y: headCenterY - 3, width: 5, height: 12)
                    context.stroke(Path(roundedRect: earRect, cornerRadius: 2.5), with: .color(strokeColor), lineWidth: 1.4)
                }

                let skullRect = CGRect(x: cx - 21, y: cy - 78, width: 42, height: 46)
                let skullPath = Path(roundedRect: skullRect, cornerRadius: 20)
                if style == .editorialFigure {
                    context.fill(skullPath, with: .color(AnimationPalette.editorialHair))
                } else {
                    context.fill(skullPath, with: .color(fillColor))
                }
                context.stroke(skullPath, with: .color(strokeColor), lineWidth: 1.9)

                var back = Path()
                back.move(to: CGPoint(x: cx - 48, y: cy + 74))
                back.addCurve(
                    to: CGPoint(x: cx - 64, y: cy + 4 + shoulderDrop),
                    control1: CGPoint(x: cx - 52, y: cy + 48),
                    control2: CGPoint(x: cx - 68, y: cy + 24 + shoulderDrop)
                )
                back.addCurve(
                    to: CGPoint(x: cx - 12, y: cy - 24 + shoulderDrop * 0.35),
                    control1: CGPoint(x: cx - 56, y: cy - 12 + shoulderDrop),
                    control2: CGPoint(x: cx - 28, y: cy - 18 + shoulderDrop * 0.5)
                )
                back.addLine(to: CGPoint(x: cx - 11, y: cy - 34))
                back.addLine(to: CGPoint(x: cx + 11, y: cy - 34))
                back.addLine(to: CGPoint(x: cx + 12, y: cy - 24 + shoulderDrop * 0.35))
                back.addCurve(
                    to: CGPoint(x: cx + 64, y: cy + 4 + shoulderDrop),
                    control1: CGPoint(x: cx + 28, y: cy - 18 + shoulderDrop * 0.5),
                    control2: CGPoint(x: cx + 56, y: cy - 12 + shoulderDrop)
                )
                back.addCurve(
                    to: CGPoint(x: cx + 48, y: cy + 74),
                    control1: CGPoint(x: cx + 68, y: cy + 24 + shoulderDrop),
                    control2: CGPoint(x: cx + 52, y: cy + 48)
                )
                back.closeSubpath()

                context.fill(back, with: .color(fillColor))
                context.stroke(back, with: .color(strokeColor), lineWidth: 2.0)

                for idx in 0...8 {
                    let vy = cy - 22 + CGFloat(idx) * 11
                    if style == .biomechanicalJoint {
                        AnimationPalette.drawJointNode(in: &context, at: CGPoint(x: cx, y: vy), radius: 2.1)
                    } else {
                        let dot = CGRect(x: cx - 1.6, y: vy - 2.2, width: 3.2, height: 4.4)
                        context.fill(Path(roundedRect: dot, cornerRadius: 1.2), with: .color(AnimationPalette.guideLine))
                    }
                }

                let inward = progress * 10.5
                let downward = progress * 9.5
                let activeColor = progress > 0.85 ? AnimationPalette.holdGlow : AnimationPalette.accent

                if style == .anatomicalAtlas {
                    for sign in [-1.0 as CGFloat, 1.0 as CGFloat] {
                        let medialX = cx + sign * (27 - inward)
                        for r in 0..<3 {
                            let ry = cy - 6 + CGFloat(r) * 11
                            var rhomboid = Path()
                            rhomboid.move(to: CGPoint(x: cx + sign * 2, y: ry))
                            rhomboid.addLine(to: CGPoint(x: medialX, y: ry + 8 + downward))
                            context.stroke(
                                rhomboid,
                                with: .color(AnimationPalette.holdGlow.opacity(0.25 + 0.60 * Double(progress))),
                                lineWidth: 2.0
                            )
                        }
                        var lowerTrap = Path()
                        lowerTrap.move(to: CGPoint(x: medialX + sign * 6, y: cy + 10 + downward))
                        lowerTrap.addLine(to: CGPoint(x: cx + sign * 2, y: cy + 58))
                        context.stroke(
                            lowerTrap,
                            with: .color(AnimationPalette.holdGlow.opacity(0.22 + 0.58 * Double(progress))),
                            lineWidth: 2.0
                        )
                    }
                }

                for sign in [-1.0 as CGFloat, 1.0 as CGFloat] {
                    let supMedial = CGPoint(x: cx + sign * (26 - inward), y: cy - 3 + downward)
                    let acromionTip = CGPoint(x: cx + sign * (55 - inward * 0.7), y: cy + 1 + downward)
                    let infAngle = CGPoint(x: cx + sign * (28 - inward * 1.05), y: cy + 43 + downward)

                    var scapula = Path()
                    scapula.move(to: supMedial)
                    scapula.addLine(to: acromionTip)
                    scapula.addQuadCurve(
                        to: infAngle,
                        control: CGPoint(x: cx + sign * (47 - inward * 0.85), y: cy + 28 + downward)
                    )
                    scapula.addQuadCurve(
                        to: supMedial,
                        control: CGPoint(x: cx + sign * (24 - inward), y: cy + 20 + downward)
                    )
                    scapula.closeSubpath()

                    context.fill(scapula, with: .color(activeColor.opacity(style == .editorialFigure ? 0.14 : 0.20)))
                    context.stroke(scapula, with: .color(activeColor), lineWidth: 2.2)

                    var scapularSpine = Path()
                    scapularSpine.move(to: CGPoint(x: cx + sign * (26 - inward), y: cy + 7 + downward))
                    scapularSpine.addLine(to: acromionTip)
                    context.stroke(scapularSpine, with: .color(activeColor.opacity(0.8)), lineWidth: 1.8)

                    if style == .biomechanicalJoint {
                        AnimationPalette.drawJointNode(in: &context, at: supMedial, radius: 2.5, color: activeColor)
                        AnimationPalette.drawJointNode(in: &context, at: acromionTip, radius: 3.0, color: activeColor)
                        AnimationPalette.drawJointNode(in: &context, at: infAngle, radius: 2.8, color: activeColor)
                    }

                    AnimationPalette.drawArrow(
                        in: &context,
                        from: CGPoint(x: cx + sign * 42, y: cy + 50),
                        to: CGPoint(x: cx + sign * 20, y: cy + 65),
                        color: activeColor,
                        lineWidth: 2.0,
                        headLength: 5.5
                    )
                }
            }

            AnimationStageCaption(
                text: progress > 0.85
                    ? "Hold blades back & down · lower traps & rhomboids active"
                    : "Retract & depress scapulae away from ears"
            )
        }
    }
}
