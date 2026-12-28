import SwiftUI

struct LevatorScapulaeAnimation: View {
    let time: TimeInterval
    let side: StretchSide
    let style: AnimationVisualStyle

    var body: some View {
        let progress = CGFloat(AnimationPalette.holdEnvelope(time: time, period: 5.5))
        let dir: CGFloat = (side == .left) ? 1.0 : -1.0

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
                let guideShoulder = CGPoint(x: cx + dir * 54, y: cy + 19)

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

                let armpitTarget = CGPoint(x: cx + dir * 34, y: cy + 32)
                let targetRing = CGRect(x: armpitTarget.x - 6.5, y: armpitTarget.y - 6.5, width: 13, height: 13)
                context.stroke(
                    Path(ellipseIn: targetRing),
                    with: .color(AnimationPalette.holdGlow.opacity(0.8)),
                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])
                )

                let headPivot = CGPoint(x: cx + dir * 5 * progress, y: cy - 1 + 4 * progress)
                if style == .anatomicalAtlas {
                    for offset in [0.0 as CGFloat, 4.0 as CGFloat] {
                        var levator = Path()
                        levator.move(to: CGPoint(x: headPivot.x - dir * (7 - offset * 0.4), y: headPivot.y - 16 + offset))
                        levator.addQuadCurve(
                            to: CGPoint(x: cx - dir * (31 + offset), y: cy + 16 + 3 * progress),
                            control: CGPoint(x: cx - dir * 18, y: cy - 2 + offset)
                        )
                        context.stroke(
                            levator,
                            with: .color(AnimationPalette.muscleFiber.opacity(0.42 + 0.54 * Double(progress))),
                            style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
                        )
                    }
                }

                let yawAmount = dir * (0.25 + 0.50 * progress)
                let nodAmount = progress
                let diagonalTilt = Double(dir * 0.21 * progress)

                context.drawLayer { headLayer in
                    headLayer.translateBy(x: headPivot.x, y: headPivot.y)
                    headLayer.rotate(by: .radians(diagonalTilt))
                    AnimationPalette.drawAnteriorHead(
                        in: &headLayer,
                        style: style,
                        yaw: yawAmount,
                        nod: nodAmount
                    )
                }

                let raisedElbow = CGPoint(x: cx + dir * 74, y: cy - 24)
                let crownHand = CGPoint(
                    x: headPivot.x + dir * (3 + 8 * progress),
                    y: headPivot.y - 64 + 9 * progress
                )
                var guideArm = Path()
                guideArm.move(to: guideShoulder)
                guideArm.addLine(to: raisedElbow)
                guideArm.addQuadCurve(
                    to: crownHand,
                    control: CGPoint(x: cx + dir * 48, y: cy - 62)
                )
                let guideColor = (style == .biomechanicalJoint)
                    ? AnimationPalette.boneStroke.opacity(0.75)
                    : AnimationPalette.outline.opacity(0.75)
                context.stroke(
                    guideArm,
                    with: .color(guideColor),
                    style: StrokeStyle(lineWidth: style == .editorialFigure ? 4.6 : 2.5, lineCap: .round, lineJoin: .round)
                )

                if style == .biomechanicalJoint {
                    AnimationPalette.drawJointNode(in: &context, at: raisedElbow, radius: 2.8)
                    AnimationPalette.drawJointNode(in: &context, at: crownHand, radius: 2.8)
                }

                AnimationPalette.drawArrow(
                    in: &context,
                    from: CGPoint(x: cx + dir * 13, y: cy + 2),
                    to: CGPoint(x: armpitTarget.x - dir * 5, y: armpitTarget.y - 6),
                    color: AnimationPalette.holdGlow,
                    lineWidth: 2.0,
                    headLength: 5.5
                )
            }

            AnimationStageCaption(
                text: side == .left
                    ? "Left levator: turn 45° right · guide chin toward right armpit"
                    : "Right levator: turn 45° left · guide chin toward left armpit"
            )
        }
    }
}
