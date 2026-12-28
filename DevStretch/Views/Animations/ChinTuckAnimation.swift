import SwiftUI

struct ChinTuckAnimation: View {
    let time: TimeInterval
    let style: AnimationVisualStyle

    var body: some View {
        let progress = CGFloat(AnimationPalette.holdEnvelope(time: time, period: 5.0))

        VStack(spacing: 4) {
            Canvas { context, size in
                let cx = size.width / 2 - 4
                let cy = size.height / 2 - 4

                let anteriorOffset: CGFloat = 16.0 * (1.0 - progress)
                let axialLift: CGFloat = -3.0 * progress
                let acromion = CGPoint(x: cx - 10, y: cy + 44)

                let fillColor: Color = {
                    switch style {
                    case .anatomicalAtlas: return AnimationPalette.bodyFill
                    case .biomechanicalJoint: return AnimationPalette.xrayFill
                    case .editorialFigure: return AnimationPalette.editorialSkin
                    }
                }()
                let strokeColor: Color = (style == .biomechanicalJoint)
                    ? AnimationPalette.boneStroke.opacity(0.72)
                    : AnimationPalette.outline

                var plumb = Path()
                plumb.move(to: CGPoint(x: acromion.x, y: cy - 76))
                plumb.addLine(to: CGPoint(x: acromion.x, y: cy + 76))
                context.stroke(
                    plumb,
                    with: .color(progress > 0.85 ? AnimationPalette.holdGlow : AnimationPalette.guideLine),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                )

                var thorax = Path()
                thorax.move(to: CGPoint(x: cx - 38, y: cy + 76))
                thorax.addCurve(
                    to: CGPoint(x: cx - 22, y: cy + 28),
                    control1: CGPoint(x: cx - 40, y: cy + 54),
                    control2: CGPoint(x: cx - 34, y: cy + 36)
                )
                thorax.addQuadCurve(
                    to: CGPoint(x: cx + 10, y: cy + 34),
                    control: CGPoint(x: cx - 6, y: cy + 28)
                )
                thorax.addCurve(
                    to: CGPoint(x: cx + 20, y: cy + 76),
                    control1: CGPoint(x: cx + 18, y: cy + 48),
                    control2: CGPoint(x: cx + 20, y: cy + 62)
                )
                thorax.closeSubpath()

                if style == .editorialFigure {
                    context.fill(thorax, with: .color(AnimationPalette.editorialShirt))
                } else {
                    context.fill(thorax, with: .color(fillColor))
                }
                context.stroke(thorax, with: .color(strokeColor), lineWidth: 2.0)

                let deltoid = Path(roundedRect: CGRect(x: acromion.x - 14, y: acromion.y - 8, width: 28, height: 36), cornerRadius: 13)
                context.stroke(deltoid, with: .color(strokeColor.opacity(0.55)), lineWidth: 1.4)

                let headOrigin = CGPoint(x: acromion.x + anteriorOffset, y: cy - 22 + axialLift)
                var neckEnvelope = Path()
                neckEnvelope.move(to: CGPoint(x: cx - 22, y: cy + 28))
                neckEnvelope.addQuadCurve(
                    to: CGPoint(x: headOrigin.x - 14, y: headOrigin.y + 18),
                    control: CGPoint(x: cx - 20 + anteriorOffset * 0.4, y: cy + 8)
                )
                neckEnvelope.addLine(to: CGPoint(x: headOrigin.x + 12, y: headOrigin.y + 24))
                neckEnvelope.addQuadCurve(
                    to: CGPoint(x: cx + 8, y: cy + 34),
                    control: CGPoint(x: cx + 6 + anteriorOffset * 0.5, y: cy + 16)
                )
                if style == .editorialFigure {
                    context.fill(neckEnvelope, with: .color(AnimationPalette.editorialSkin))
                } else {
                    context.fill(neckEnvelope, with: .color(fillColor.opacity(0.7)))
                }
                context.stroke(neckEnvelope, with: .color(strokeColor.opacity(0.75)), lineWidth: 1.6)

                let c7 = CGPoint(x: acromion.x - 3, y: cy + 28)
                let c1 = CGPoint(x: headOrigin.x - 3, y: headOrigin.y + 12)
                let lordosisBow = 8.0 * (1.0 - progress)

                if style == .biomechanicalJoint || style == .anatomicalAtlas {
                    for i in 0...6 {
                        let u = CGFloat(i) / 6.0
                        let oneMinusU = 1.0 - u
                        let ctrl = CGPoint(x: (c7.x + c1.x) / 2 + lordosisBow, y: (c7.y + c1.y) / 2)
                        let vx = oneMinusU * oneMinusU * c7.x + 2 * oneMinusU * u * ctrl.x + u * u * c1.x
                        let vy = oneMinusU * oneMinusU * c7.y + 2 * oneMinusU * u * ctrl.y + u * u * c1.y

                        if style == .biomechanicalJoint {
                            AnimationPalette.drawJointNode(
                                in: &context,
                                at: CGPoint(x: vx, y: vy),
                                radius: 2.5,
                                color: progress > 0.85 ? AnimationPalette.holdGlow : AnimationPalette.boneStroke
                            )
                        } else {
                            let vBlock = CGRect(x: vx - 3.5, y: vy - 2.0, width: 7, height: 4)
                            context.fill(
                                Path(roundedRect: vBlock, cornerRadius: 1.5),
                                with: .color((progress > 0.85 ? AnimationPalette.holdGlow : AnimationPalette.accent).opacity(0.65))
                            )
                        }
                    }
                    if style == .biomechanicalJoint {
                        AnimationPalette.drawJointNode(in: &context, at: acromion, radius: 3.8)
                    }
                }

                if style == .anatomicalAtlas {
                    var suboccipital = Path()
                    suboccipital.move(to: CGPoint(x: headOrigin.x - 16, y: headOrigin.y + 10))
                    suboccipital.addLine(to: CGPoint(x: c7.x - 8, y: c7.y - 6))
                    context.stroke(
                        suboccipital,
                        with: .color(AnimationPalette.muscleFiber.opacity(0.35 + 0.55 * Double(progress))),
                        style: StrokeStyle(lineWidth: 3.2, lineCap: .round)
                    )
                }

                var skull = Path()
                skull.move(to: CGPoint(x: headOrigin.x - 15, y: headOrigin.y + 14))
                skull.addCurve(
                    to: CGPoint(x: headOrigin.x + 2, y: headOrigin.y - 38),
                    control1: CGPoint(x: headOrigin.x - 34, y: headOrigin.y + 2),
                    control2: CGPoint(x: headOrigin.x - 30, y: headOrigin.y - 36)
                )
                skull.addCurve(
                    to: CGPoint(x: headOrigin.x + 30, y: headOrigin.y - 10),
                    control1: CGPoint(x: headOrigin.x + 24, y: headOrigin.y - 38),
                    control2: CGPoint(x: headOrigin.x + 31, y: headOrigin.y - 24)
                )
                skull.addLine(to: CGPoint(x: headOrigin.x + 38, y: headOrigin.y + 1))
                skull.addLine(to: CGPoint(x: headOrigin.x + 31, y: headOrigin.y + 4))
                skull.addCurve(
                    to: CGPoint(x: headOrigin.x + 28, y: headOrigin.y + 22),
                    control1: CGPoint(x: headOrigin.x + 33, y: headOrigin.y + 10),
                    control2: CGPoint(x: headOrigin.x + 33, y: headOrigin.y + 18)
                )
                skull.addQuadCurve(
                    to: CGPoint(x: headOrigin.x - 4, y: headOrigin.y + 18),
                    control: CGPoint(x: headOrigin.x + 12, y: headOrigin.y + 24)
                )
                context.fill(skull, with: .color(fillColor))
                context.stroke(skull, with: .color(strokeColor), lineWidth: 2.0)

                if style == .editorialFigure {
                    var hair = Path()
                    hair.move(to: CGPoint(x: headOrigin.x - 15, y: headOrigin.y + 11))
                    hair.addCurve(
                        to: CGPoint(x: headOrigin.x + 24, y: headOrigin.y - 24),
                        control1: CGPoint(x: headOrigin.x - 36, y: headOrigin.y - 12),
                        control2: CGPoint(x: headOrigin.x - 6, y: headOrigin.y - 46)
                    )
                    hair.addQuadCurve(
                        to: CGPoint(x: headOrigin.x - 4, y: headOrigin.y - 2),
                        control: CGPoint(x: headOrigin.x + 6, y: headOrigin.y - 20)
                    )
                    hair.closeSubpath()
                    context.fill(hair, with: .color(AnimationPalette.editorialHair))
                }

                var ear = Path()
                ear.move(to: CGPoint(x: headOrigin.x - 2, y: headOrigin.y - 4))
                ear.addCurve(
                    to: CGPoint(x: headOrigin.x - 3, y: headOrigin.y + 11),
                    control1: CGPoint(x: headOrigin.x - 11, y: headOrigin.y - 8),
                    control2: CGPoint(x: headOrigin.x - 11, y: headOrigin.y + 12)
                )
                context.stroke(
                    ear,
                    with: .color(progress > 0.85 ? AnimationPalette.holdGlow : strokeColor),
                    lineWidth: 1.7
                )

                let eye = CGPoint(x: headOrigin.x + 24, y: headOrigin.y - 8)
                context.fill(Path(ellipseIn: CGRect(x: eye.x - 2, y: eye.y - 2, width: 4, height: 4)), with: .color(strokeColor))

                var gaze = Path()
                gaze.move(to: CGPoint(x: eye.x + 7, y: eye.y))
                gaze.addLine(to: CGPoint(x: cx + 88, y: eye.y))
                context.stroke(gaze, with: .color(AnimationPalette.guideLine), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))

                AnimationPalette.drawArrow(
                    in: &context,
                    from: CGPoint(x: cx + 72, y: headOrigin.y + 15),
                    to: CGPoint(x: cx + 46, y: headOrigin.y + 15),
                    color: progress > 0.85 ? AnimationPalette.holdGlow : AnimationPalette.accent,
                    lineWidth: 2.1
                )
            }

            AnimationStageCaption(
                text: progress > 0.85
                    ? "Ear aligned over shoulder · hold tall (0° tilt)"
                    : "Glide head straight back · stack cervical spine"
            )
        }
    }
}
