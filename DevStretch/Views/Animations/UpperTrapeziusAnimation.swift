import SwiftUI

struct UpperTrapeziusAnimation: View {
    let time: TimeInterval
    let side: StretchSide
    let style: AnimationVisualStyle

    var body: some View {
        let progress = CGFloat(AnimationPalette.holdEnvelope(time: time, period: 5.5))
        let dir: CGFloat = (side == .left) ? 1.0 : -1.0
        let tiltRadians = Double(dir * progress * 0.40)

        VStack(spacing: 4) {
            Canvas { context, size in
                let cx = size.width / 2
                let cy = size.height / 2 - 2
                let seatY = cy + 72

                let leftDrop: CGFloat = (side == .left) ? (4.5 * progress) : 0
                let rightDrop: CGFloat = (side == .right) ? (4.5 * progress) : 0

                AnimationPalette.drawAnteriorTorsoAndChair(
                    in: &context,
                    cx: cx,
                    cy: cy,
                    style: style,
                    leftShoulderDrop: leftDrop,
                    rightShoulderDrop: rightDrop
                )

                let anchorShoulder = CGPoint(x: cx - dir * 54, y: cy + 19 + 4.5 * progress)
                let passiveShoulder = CGPoint(x: cx + dir * 54, y: cy + 19)

                let anchorElbow = CGPoint(x: anchorShoulder.x - dir * 3, y: cy + 46)
                let anchorWrist = CGPoint(x: anchorShoulder.x + dir * 2, y: seatY + 2)
                let anchorFingers = CGPoint(x: anchorShoulder.x + dir * 15, y: seatY + 5)

                var anchoredArm = Path()
                anchoredArm.move(to: anchorShoulder)
                anchoredArm.addLine(to: anchorElbow)
                anchoredArm.addLine(to: anchorWrist)
                anchoredArm.addQuadCurve(
                    to: anchorFingers,
                    control: CGPoint(x: anchorWrist.x, y: seatY + 8)
                )
                let armColor = (style == .biomechanicalJoint) ? AnimationPalette.boneStroke : AnimationPalette.accent
                context.stroke(
                    anchoredArm,
                    with: .color(armColor),
                    style: StrokeStyle(lineWidth: style == .editorialFigure ? 5.0 : 3.2, lineCap: .round, lineJoin: .round)
                )

                var passiveArm = Path()
                passiveArm.move(to: passiveShoulder)
                passiveArm.addQuadCurve(
                    to: CGPoint(x: cx + dir * 38, y: seatY - 3),
                    control: CGPoint(x: passiveShoulder.x + dir * 6, y: cy + 48)
                )
                let passiveStroke = (style == .biomechanicalJoint)
                    ? AnimationPalette.boneStroke.opacity(0.55)
                    : AnimationPalette.outline
                context.stroke(
                    passiveArm,
                    with: .color(passiveStroke),
                    style: StrokeStyle(lineWidth: style == .editorialFigure ? 4.8 : 2.3, lineCap: .round)
                )

                if style == .biomechanicalJoint {
                    AnimationPalette.drawJointNode(in: &context, at: anchorElbow, radius: 2.8)
                    AnimationPalette.drawJointNode(in: &context, at: anchorWrist, radius: 3.2, color: AnimationPalette.accent)
                } else {
                    let gripRect = CGRect(x: anchorFingers.x - 4, y: seatY + 2, width: 8, height: 6)
                    context.fill(Path(roundedRect: gripRect, cornerRadius: 3), with: .color(AnimationPalette.accent))
                }

                let headPivot = CGPoint(x: cx, y: cy - 2)
                let occiputInsertion = CGPoint(
                    x: headPivot.x + CGFloat(sin(tiltRadians)) * 18 - dir * 9,
                    y: headPivot.y - CGFloat(cos(tiltRadians)) * 18
                )

                if style == .anatomicalAtlas {
                    for bundleIdx in 0..<3 {
                        let frac = CGFloat(bundleIdx) / 2.0
                        let startPt = CGPoint(
                            x: occiputInsertion.x + dir * (frac * 3),
                            y: occiputInsertion.y + frac * 11
                        )
                        let endPt = CGPoint(
                            x: anchorShoulder.x + dir * (6 + frac * 12),
                            y: anchorShoulder.y - 1
                        )
                        var fiber = Path()
                        fiber.move(to: startPt)
                        fiber.addQuadCurve(
                            to: endPt,
                            control: CGPoint(
                                x: cx - dir * (18 + frac * 5),
                                y: cy + 4 + frac * 4
                            )
                        )
                        context.stroke(
                            fiber,
                            with: .color(AnimationPalette.muscleFiber.opacity(0.38 + 0.56 * Double(progress))),
                            style: StrokeStyle(lineWidth: 2.3, lineCap: .round)
                        )
                    }
                } else if style == .editorialFigure {
                    var stretchRibbon = Path()
                    stretchRibbon.move(to: occiputInsertion)
                    stretchRibbon.addQuadCurve(
                        to: CGPoint(x: anchorShoulder.x + dir * 10, y: anchorShoulder.y),
                        control: CGPoint(x: cx - dir * 20, y: cy + 6)
                    )
                    context.stroke(
                        stretchRibbon,
                        with: .color(AnimationPalette.muscleFiber.opacity(0.45 * Double(progress))),
                        style: StrokeStyle(lineWidth: 5.0, lineCap: .round)
                    )
                }

                if style == .biomechanicalJoint {
                    for i in 0...4 {
                        let u = CGFloat(i) / 4.0
                        let vx = headPivot.x + CGFloat(sin(tiltRadians * Double(u))) * (u * 14)
                        let vy = headPivot.y + 8 - u * 16
                        AnimationPalette.drawJointNode(in: &context, at: CGPoint(x: vx, y: vy), radius: 2.2)
                    }
                }

                context.drawLayer { headLayer in
                    headLayer.translateBy(x: headPivot.x, y: headPivot.y)
                    headLayer.rotate(by: .radians(tiltRadians))
                    AnimationPalette.drawAnteriorHead(in: &headLayer, style: style)
                }

                let arcStart = CGPoint(x: cx - dir * 4, y: cy - 80)
                let arcEnd = CGPoint(x: cx + dir * 28, y: cy - 71)
                AnimationPalette.drawArrow(
                    in: &context,
                    from: arcStart,
                    to: arcEnd,
                    color: AnimationPalette.accent,
                    lineWidth: 1.9,
                    headLength: 5.5
                )
            }

            AnimationStageCaption(
                text: side == .left
                    ? "Left upper trap: anchor left hand · tilt right ear to shoulder"
                    : "Right upper trap: anchor right hand · tilt left ear to shoulder"
            )
        }
    }
}
