import SwiftUI

struct JawUnloadAnimation: View {
    let time: TimeInterval
    let style: AnimationVisualStyle

    var body: some View {
        let cycle = time.truncatingRemainder(dividingBy: 8.0)
        let isMassagePhase = cycle >= 4.0
        let hingeProgress: CGFloat = isMassagePhase
            ? 0.18
            : CGFloat(0.5 - 0.5 * cos(cycle * .pi))
        let jawAngle = Double(hingeProgress * 0.11)

        VStack(spacing: 4) {
            Canvas { context, size in
                let cx = size.width / 2 - 4
                let cy = size.height / 2 - 6

                let fillColor: Color = {
                    switch style {
                    case .anatomicalAtlas: return AnimationPalette.bodyFill
                    case .biomechanicalJoint: return AnimationPalette.xrayFill
                    case .editorialFigure: return AnimationPalette.editorialSkin
                    }
                }()
                let strokeColor: Color = (style == .biomechanicalJoint)
                    ? AnimationPalette.boneStroke.opacity(0.75)
                    : AnimationPalette.outline

                let tmjPivot = CGPoint(x: cx + 2, y: cy + 2)

                var neck = Path()
                neck.move(to: CGPoint(x: cx - 34, y: cy + 78))
                neck.addCurve(
                    to: CGPoint(x: cx - 24, y: cy + 20),
                    control1: CGPoint(x: cx - 30, y: cy + 56),
                    control2: CGPoint(x: cx - 24, y: cy + 36)
                )
                neck.move(to: CGPoint(x: cx + 8, y: cy + 36))
                neck.addCurve(
                    to: CGPoint(x: cx + 22, y: cy + 78),
                    control1: CGPoint(x: cx + 10, y: cy + 54),
                    control2: CGPoint(x: cx + 16, y: cy + 68)
                )
                context.stroke(neck, with: .color(strokeColor), lineWidth: 2.0)

                var skull = Path()
                skull.move(to: CGPoint(x: cx - 24, y: cy + 20))
                skull.addCurve(
                    to: CGPoint(x: cx - 6, y: cy - 66),
                    control1: CGPoint(x: cx - 50, y: cy + 2),
                    control2: CGPoint(x: cx - 48, y: cy - 62)
                )
                skull.addCurve(
                    to: CGPoint(x: cx + 42, y: cy - 22),
                    control1: CGPoint(x: cx + 26, y: cy - 68),
                    control2: CGPoint(x: cx + 44, y: cy - 46)
                )
                skull.addLine(to: CGPoint(x: cx + 53, y: cy - 4))
                skull.addQuadCurve(
                    to: CGPoint(x: cx + 43, y: cy + 1),
                    control: CGPoint(x: cx + 51, y: cy + 2)
                )
                skull.addQuadCurve(
                    to: CGPoint(x: cx + 45, y: cy + 12),
                    control: CGPoint(x: cx + 46, y: cy + 7)
                )
                skull.addQuadCurve(
                    to: tmjPivot,
                    control: CGPoint(x: cx + 24, y: cy + 10)
                )
                context.fill(skull, with: .color(fillColor))
                context.stroke(skull, with: .color(strokeColor), lineWidth: 2.0)

                if style == .editorialFigure {
                    var hair = Path()
                    hair.move(to: CGPoint(x: cx - 24, y: cy + 16))
                    hair.addCurve(
                        to: CGPoint(x: cx + 36, y: cy - 42),
                        control1: CGPoint(x: cx - 54, y: cy - 26),
                        control2: CGPoint(x: cx - 10, y: cy - 78)
                    )
                    hair.addQuadCurve(
                        to: CGPoint(x: cx - 10, y: cy - 6),
                        control: CGPoint(x: cx + 6, y: cy - 36)
                    )
                    hair.closeSubpath()
                    context.fill(hair, with: .color(AnimationPalette.editorialHair))

                    var calmEye = Path()
                    calmEye.move(to: CGPoint(x: cx + 28, y: cy - 20))
                    calmEye.addQuadCurve(
                        to: CGPoint(x: cx + 37, y: cy - 20),
                        control: CGPoint(x: cx + 32.5, y: cy - 17.5)
                    )
                    context.stroke(calmEye, with: .color(AnimationPalette.outline), lineWidth: 1.5)
                }

                var ear = Path()
                ear.move(to: CGPoint(x: cx - 8, y: cy - 10))
                ear.addCurve(
                    to: CGPoint(x: cx - 10, y: cy + 14),
                    control1: CGPoint(x: cx - 22, y: cy - 16),
                    control2: CGPoint(x: cx - 22, y: cy + 16)
                )
                context.stroke(ear, with: .color(strokeColor.opacity(0.8)), lineWidth: 1.7)

                context.drawLayer { jawLayer in
                    jawLayer.translateBy(x: tmjPivot.x, y: tmjPivot.y)
                    jawLayer.rotate(by: .radians(jawAngle))

                    var mandible = Path()
                    mandible.move(to: .zero)
                    mandible.addLine(to: CGPoint(x: -3, y: 26))
                    mandible.addCurve(
                        to: CGPoint(x: 41, y: 31),
                        control1: CGPoint(x: 8, y: 34),
                        control2: CGPoint(x: 34, y: 38)
                    )
                    mandible.addQuadCurve(
                        to: CGPoint(x: 42, y: 12),
                        control: CGPoint(x: 44, y: 21)
                    )
                    mandible.addQuadCurve(
                        to: .zero,
                        control: CGPoint(x: 20, y: 13)
                    )
                    mandible.closeSubpath()

                    jawLayer.fill(mandible, with: .color(fillColor))
                    jawLayer.stroke(mandible, with: .color(strokeColor), lineWidth: 2.0)

                    if style == .biomechanicalJoint {
                        var lever = Path()
                        lever.move(to: .zero)
                        lever.addLine(to: CGPoint(x: -2, y: 25))
                        lever.addLine(to: CGPoint(x: 40, y: 30))
                        jawLayer.stroke(lever, with: .color(AnimationPalette.boneStroke), lineWidth: 2.0)
                    }
                }

                let nSpotCenter = CGPoint(x: cx + 36, y: cy + 9)
                var tongue = Path()
                tongue.move(to: CGPoint(x: cx + 12, y: cy + 20))
                tongue.addCurve(
                    to: nSpotCenter,
                    control1: CGPoint(x: cx + 22, y: cy + 20),
                    control2: CGPoint(x: cx + 31, y: cy + 16)
                )
                context.stroke(
                    tongue,
                    with: .color(AnimationPalette.holdGlow.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
                )
                let nDot = CGRect(x: nSpotCenter.x - 3.8, y: nSpotCenter.y - 3.8, width: 7.6, height: 7.6)
                context.fill(Path(ellipseIn: nDot), with: .color(AnimationPalette.holdGlow))

                if style == .anatomicalAtlas {
                    let fiberOpacity = isMassagePhase ? 0.72 : 0.30
                    for offset in [-14.0, -7.0, 0.0, 7.0] {
                        var tempFiber = Path()
                        tempFiber.move(to: CGPoint(x: cx - 4 + CGFloat(offset), y: cy - 38))
                        tempFiber.addQuadCurve(
                            to: CGPoint(x: cx + 6, y: cy - 4),
                            control: CGPoint(x: cx + CGFloat(offset) * 0.6, y: cy - 20)
                        )
                        context.stroke(
                            tempFiber,
                            with: .color(AnimationPalette.muscleFiber.opacity(fiberOpacity)),
                            lineWidth: 1.5
                        )
                    }
                    for offset in [-4.0, 1.5, 7.0] {
                        var massFiber = Path()
                        massFiber.move(to: CGPoint(x: cx + 8 + CGFloat(offset), y: cy + 3))
                        massFiber.addLine(to: CGPoint(x: cx + 1 + CGFloat(offset), y: cy + 27 + hingeProgress * 2.5))
                        context.stroke(
                            massFiber,
                            with: .color(AnimationPalette.muscleFiber.opacity(fiberOpacity)),
                            lineWidth: 1.8
                        )
                    }
                } else if style == .biomechanicalJoint {
                    AnimationPalette.drawJointNode(in: &context, at: tmjPivot, radius: 4.0)
                }

                if !isMassagePhase {
                    let chinArcStart = CGPoint(x: cx + 57, y: cy + 24)
                    let chinArcEnd = CGPoint(x: cx + 55, y: cy + 39)
                    AnimationPalette.drawArrow(
                        in: &context,
                        from: chinArcStart,
                        to: chinArcEnd,
                        color: AnimationPalette.accent,
                        lineWidth: 1.9,
                        headLength: 5.5
                    )
                } else {
                    let angle = CGFloat(time * 4.0)
                    let orbit = CGPoint(x: cos(angle) * 2.8, y: sin(angle) * 2.8)
                    let pulse = CGFloat(0.88 + 0.16 * sin(time * 5.0))

                    let massageZones = [
                        CGPoint(x: cx + 1, y: cy - 24),
                        CGPoint(x: cx + 10, y: cy + 16)
                    ]
                    for zone in massageZones {
                        let c = CGPoint(x: zone.x + orbit.x, y: zone.y + orbit.y)
                        let r = 10.5 * pulse
                        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                        context.fill(Path(ellipseIn: rect), with: .color(AnimationPalette.accent.opacity(0.18)))
                        context.stroke(Path(ellipseIn: rect), with: .color(AnimationPalette.accent), lineWidth: 1.7)
                    }
                }
            }

            AnimationStageCaption(
                text: isMassagePhase
                    ? "2. Massage masseter (cheek) & temporalis (temple)"
                    : "1. Tongue on \"N\" spot · gentle TMJ micro-hinges"
            )
        }
    }
}
