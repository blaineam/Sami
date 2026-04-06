import SwiftUI

/// Top-down aerial drone view of sharks circling with bait fish that morph around them
/// Uses TimelineView + Canvas for smooth 60fps animation
struct SharkAnimationView: View {
    // External cursor tracking (for when used as background in main app)
    var externalCursorPosition: Binding<CGPoint>?
    var externalCursorInWindow: Binding<Bool>?

    @State private var sharks: [Shark] = []
    @State private var baitFish: [BaitFish] = []
    @State private var caustics: [Caustic] = []
    @State private var viewSize: CGSize = .zero
    @State private var internalCursorPosition: CGPoint = .zero
    @State private var internalCursorInWindow: Bool = false
    @State private var attackingSharkIndex: Int? = nil
    @State private var attackStartTime: Double = 0
    @State private var lastAttackTime: Double = -100  // Initialize to allow attacks after 10 seconds

    // Use external cursor if provided, otherwise use internal
    private var cursorPosition: CGPoint {
        externalCursorPosition?.wrappedValue ?? internalCursorPosition
    }

    private var isCursorInWindow: Bool {
        externalCursorInWindow?.wrappedValue ?? internalCursorInWindow
    }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let size = geo.size

                Canvas { context, size in
                    // Only draw if we have valid data
                    guard !sharks.isEmpty, !baitFish.isEmpty else { return }

                    drawOceanBackground(context: &context, size: size, time: time)

                    // Compute shark positions first (needed for fish repulsion)
                    let sharkData = computeSharkPositions(time: time, size: size)

                    // Draw bait fish behind sharks (deeper in water)
                    drawBaitSchool(context: &context, size: size, time: time, sharkData: sharkData)

                    // Draw sharks on top
                    drawAllSharks(context: &context, size: size, time: time, sharkData: sharkData)
                }
                .task(id: size) {
                    // Initialize whenever size changes
                    guard size.width > 0, size.height > 0 else { return }
                    guard viewSize != size else { return }
                    viewSize = size
                    initializeAll(in: size)
                }
            }
            #if os(macOS)
            .onContinuousHover { phase in
                // Only use internal tracking if no external tracking provided
                guard externalCursorPosition == nil else { return }
                switch phase {
                case .active(let location):
                    internalCursorPosition = location
                    internalCursorInWindow = true
                case .ended:
                    internalCursorInWindow = false
                }
            }
            #endif
            .task {
                // Shark attack manager - runs periodically to trigger attacks (iOS + macOS)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(0.1))  // Check 10 times per second

                    guard !sharks.isEmpty else { continue }

                    let currentTime = Date.timeIntervalSinceReferenceDate

                    // Attack when cursor is in window
                    if isCursorInWindow {
                        // iOS: attack on every tap, macOS: enforce 10+ second cooldown
                        #if os(iOS)
                        let canAttack = attackingSharkIndex == nil
                        #else
                        let canAttack = attackingSharkIndex == nil && currentTime - lastAttackTime > 10.0
                        #endif

                        if canAttack {
                            #if DEBUG
                            print("🦈 Shark attack! Time since last: \(currentTime - lastAttackTime)s")
                            #endif
                            attackingSharkIndex = Int.random(in: 0..<sharks.count)
                            attackStartTime = currentTime
                            lastAttackTime = currentTime
                        }
                    }

                    // End attack after 2 seconds - shark continues from cursor position
                    if let attackIndex = attackingSharkIndex, currentTime - attackStartTime > 2.0 {
                        #if DEBUG
                        print("🦈 Attack complete, continuing from cursor position")
                        #endif

                        // Adjust shark's orbit to pass through cursor position
                        let shark = sharks[attackIndex]
                        let center = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)

                        // Calculate distance from center to cursor (new orbit radius)
                        let dx = cursorPosition.x - center.x
                        let dy = cursorPosition.y - center.y
                        let newRadius = sqrt(dx * dx + dy * dy)

                        // Calculate angle from center to cursor
                        let angleFromCenter = atan2(dy, dx)

                        // Calculate new phase offset so shark is at this angle at current time
                        // Formula: angle = time * speed + phaseOffset
                        // Therefore: phaseOffset = angle - time * speed
                        let newPhaseOffset = angleFromCenter - (currentTime * shark.orbitSpeed)

                        // Update the shark with new orbit radius AND phase offset
                        var updatedSharks = sharks
                        updatedSharks[attackIndex] = Shark(
                            orbitRadius: newRadius,  // New orbit at cursor distance
                            orbitSpeed: shark.orbitSpeed,
                            phaseOffset: newPhaseOffset,  // New phase at cursor angle
                            bodyLength: shark.bodyLength,
                            bodyWidth: shark.bodyWidth,
                            opacity: shark.opacity,
                            wobbleAmplitude: shark.wobbleAmplitude,
                            wobbleFrequency: shark.wobbleFrequency,
                            tailFrequency: shark.tailFrequency,
                            isCrossing: shark.isCrossing,
                            crossingPhaseOffset: shark.crossingPhaseOffset,
                            depthTint: shark.depthTint
                        )
                        sharks = updatedSharks

                        attackingSharkIndex = nil
                    }
                }
            }
        }
    }

    // MARK: - Data Models

    struct Shark {
        let orbitRadius: CGFloat
        let orbitSpeed: Double
        let phaseOffset: Double
        let bodyLength: CGFloat
        let bodyWidth: CGFloat  // body half-width (not including fins)
        let opacity: Double
        let wobbleAmplitude: CGFloat
        let wobbleFrequency: Double
        let tailFrequency: Double
        let isCrossing: Bool
        let crossingPhaseOffset: Double
        let depthTint: Double
    }

    struct BaitFish {
        let homeX: CGFloat  // normalized 0-1
        let homeY: CGFloat  // normalized 0-1
        let size: CGFloat
        let flickerSpeed: Double
        let flickerPhase: Double
        let schoolPhase: Double
    }

    struct Caustic {
        let baseX: CGFloat
        let baseY: CGFloat
        let radius: CGFloat
        let speed: Double
        let phase: Double
        let opacity: Double
    }

    // MARK: - Initialization

    private func initializeAll(in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }

        let scale = min(size.width, size.height) / 400.0

        // 3 orbiting sharks - sleek torpedo bodies (L:W ratio ~6.5:1)
        var newSharks: [Shark] = []
        let configs: [(r: CGFloat, spd: Double, len: CGFloat, w: CGFloat)] = [
            (0.30, 0.20, 90, 14),
            (0.23, 0.28, 78, 12),
            (0.35, 0.16, 85, 13),
        ]
        for (i, c) in configs.enumerated() {
            newSharks.append(Shark(
                orbitRadius: c.r * min(size.width, size.height),
                orbitSpeed: c.spd,
                phaseOffset: Double(i) * (.pi * 2.0 / 5.0),
                bodyLength: c.len * scale,
                bodyWidth: c.w * scale,
                opacity: Double.random(in: 0.70...0.90),
                wobbleAmplitude: CGFloat.random(in: 3...6) * scale,
                wobbleFrequency: Double.random(in: 1.5...2.5),
                tailFrequency: Double.random(in: 3.0...4.5),
                isCrossing: false,
                crossingPhaseOffset: 0,
                depthTint: Double.random(in: 0.3...0.7)
            ))
        }
        // 1 crossing shark
        newSharks.append(Shark(
            orbitRadius: 0.38 * min(size.width, size.height),
            orbitSpeed: 0.14,
            phaseOffset: 0,
            bodyLength: 72 * scale,
            bodyWidth: 11 * scale,
            opacity: Double.random(in: 0.75...0.90),
            wobbleAmplitude: CGFloat.random(in: 2...4) * scale,
            wobbleFrequency: Double.random(in: 1.0...1.8),
            tailFrequency: Double.random(in: 3.5...4.5),
            isCrossing: true,
            crossingPhaseOffset: 0,
            depthTint: Double.random(in: 0.35...0.65)
        ))
        sharks = newSharks

        // Bait fish - spread across the screen, dense enough to form visible mass
        baitFish = (0..<350).map { _ in
            BaitFish(
                homeX: CGFloat.random(in: 0.08...0.92),
                homeY: CGFloat.random(in: 0.08...0.92),
                size: CGFloat.random(in: 1.2...2.5) * scale,
                flickerSpeed: Double.random(in: 2.0...5.0),
                flickerPhase: Double.random(in: 0...(.pi * 2)),
                schoolPhase: Double.random(in: 0...(.pi * 2))
            )
        }

        // Caustics
        caustics = (0..<16).map { _ in
            Caustic(
                baseX: CGFloat.random(in: 0...size.width),
                baseY: CGFloat.random(in: 0...size.height),
                radius: CGFloat.random(in: 25...55),
                speed: Double.random(in: 0.15...0.35),
                phase: Double.random(in: 0...(.pi * 2)),
                opacity: Double.random(in: 0.015...0.035)
            )
        }
    }

    // MARK: - Shark Position Computation

    private func computeSharkPositions(time: Double, size: CGSize) -> [(pos: CGPoint, angle: CGFloat, shark: Shark)] {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return sharks.enumerated().map { (index, shark) in
            let (pos, angle) = sharkPosition(shark, time: time, center: center, index: index)
            return (pos, angle, shark)
        }
    }

    private func sharkPosition(_ shark: Shark, time: Double, center: CGPoint, index: Int) -> (CGPoint, CGFloat) {
        // Check if this shark is attacking
        if let attackIndex = attackingSharkIndex, attackIndex == index {
            // Attack mode: aggressively target cursor position
            let attackProgress = min((time - attackStartTime) / 1.5, 1.0)  // Faster attack (1.5s instead of 2s)
            let (normalPosPoint, normalAngle) = calculateNormalPosition(shark: shark, time: time, center: center)

            // Interpolate between normal position and cursor (stop AT cursor, not past it)
            let targetX = normalPosPoint.x + (cursorPosition.x - normalPosPoint.x) * attackProgress
            let targetY = normalPosPoint.y + (cursorPosition.y - normalPosPoint.y) * attackProgress

            // Calculate angle pointing toward cursor
            let dx = cursorPosition.x - targetX
            let dy = cursorPosition.y - targetY
            let distanceToCursor = sqrt(dx * dx + dy * dy)

            // Use smooth angle transition - only point toward cursor if we're still far away
            let angle: Double
            if distanceToCursor > 50 {
                // Still far from cursor - point toward it
                angle = atan2(Double(dy), Double(dx))
            } else {
                // Close to cursor - maintain current angle to avoid flip
                angle = normalAngle
            }

            // Add aggressive zigzag movement (reduces as we get closer)
            let zigzag = sin(time * 15) * 15 * (1.0 - attackProgress)
            let perpX = -sin(angle) * zigzag
            let perpY = cos(angle) * zigzag

            let finalPos = CGPoint(x: targetX + perpX, y: targetY + perpY)

            return (finalPos, angle)
        }

        // Normal swimming behavior (includes post-attack continuation)
        return calculateNormalPosition(shark: shark, time: time, center: center)
    }

    // Smooth easing function for transitions
    private func easeInOutCubic(_ t: Double) -> Double {
        if t < 0.5 {
            return 4 * t * t * t
        } else {
            let f = 2 * t - 2
            return 1 + f * f * f / 2
        }
    }

    private func calculateNormalPosition(shark: Shark, time: Double, center: CGPoint) -> (CGPoint, CGFloat) {
        let t = time * shark.orbitSpeed + shark.phaseOffset

        if shark.isCrossing {
            let ct = t + shark.crossingPhaseOffset
            let rx = shark.orbitRadius * 1.3
            let ry = shark.orbitRadius * 0.35
            let w = shark.wobbleAmplitude * CGFloat(sin(time * shark.wobbleFrequency))
            let x = center.x + rx * CGFloat(cos(ct)) + w
            let y = center.y + ry * CGFloat(sin(ct))
            let dt: Double = 0.02
            let nx = center.x + rx * CGFloat(cos(ct + dt))
            let ny = center.y + ry * CGFloat(sin(ct + dt))
            return (CGPoint(x: x, y: y), atan2(ny - y, nx - x))
        } else {
            let wobbleR = shark.wobbleAmplitude * CGFloat(sin(time * shark.wobbleFrequency))
            let r = shark.orbitRadius + wobbleR
            let x = center.x + r * CGFloat(cos(t))
            let y = center.y + r * CGFloat(sin(t))
            let dt: Double = 0.02
            let wobbleR2 = shark.wobbleAmplitude * CGFloat(sin((time + dt) * shark.wobbleFrequency))
            let r2 = shark.orbitRadius + wobbleR2
            let t2 = t + dt * shark.orbitSpeed
            let nx = center.x + r2 * CGFloat(cos(t2))
            let ny = center.y + r2 * CGFloat(sin(t2))
            return (CGPoint(x: x, y: y), atan2(ny - y, nx - x))
        }
    }

    // MARK: - Drawing: Ocean Background

    private func drawOceanBackground(context: inout GraphicsContext, size: CGSize, time: Double) {
        for caustic in caustics {
            let phase = time * caustic.speed + caustic.phase
            let x = caustic.baseX + 20 * CGFloat(sin(phase * 0.7))
            let y = caustic.baseY + 15 * CGFloat(cos(phase * 0.5))
            let r = caustic.radius + 10 * CGFloat(sin(phase * 0.9))
            let o = caustic.opacity + 0.012 * sin(phase * 1.1)

            context.fill(
                Ellipse().path(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                with: .color(.white.opacity(o))
            )
        }

        // Light rays
        for i in 0..<5 {
            let phase = time * 0.1 + Double(i) * 1.4
            let x1 = size.width * CGFloat(0.1 + 0.18 * Double(i)) + 25 * CGFloat(sin(phase))
            let x2 = x1 + 35 * CGFloat(sin(phase * 0.4))
            var p = Path()
            p.move(to: CGPoint(x: x1, y: -10))
            p.addLine(to: CGPoint(x: x2, y: size.height + 10))
            context.stroke(p, with: .color(.white.opacity(0.015)), lineWidth: 1.5)
        }
    }

    // MARK: - Drawing: Bait Fish School (morphs around sharks)

    private func drawBaitSchool(
        context: inout GraphicsContext, size: CGSize, time: Double,
        sharkData: [(pos: CGPoint, angle: CGFloat, shark: Shark)]
    ) {
        let scale = min(size.width, size.height) / 400.0

        for fish in baitFish {
            // Base position from home coordinates
            var x = fish.homeX * size.width
            var y = fish.homeY * size.height

            // Subtle school drift - all fish move together slowly
            x += 10 * CGFloat(sin(time * 0.22 + fish.schoolPhase)) * scale
            y += 7 * CGFloat(cos(time * 0.18 + fish.schoolPhase * 1.4)) * scale

            // Individual jitter
            x += CGFloat(sin(time * fish.flickerSpeed + fish.flickerPhase)) * 3 * scale
            y += CGFloat(cos(time * fish.flickerSpeed * 0.7 + fish.flickerPhase)) * 3 * scale

            // Repulsion from sharks - fish part around shark positions
            for (sharkPos, sharkAngle, shark) in sharkData {
                let dx = x - sharkPos.x
                let dy = y - sharkPos.y
                let dist = sqrt(dx * dx + dy * dy)
                let repulsionRadius = shark.bodyLength * 2.2

                if dist < repulsionRadius && dist > 1 {
                    let normalizedDist = dist / repulsionRadius
                    // Stronger repulsion closer to shark (quadratic falloff)
                    let strength = pow(1 - normalizedDist, 1.8) * repulsionRadius * 0.7

                    // Bias repulsion slightly forward (fish flee ahead of shark)
                    let forwardBias: CGFloat = 0.3
                    let biasX = cos(sharkAngle) * forwardBias * strength * (1 - normalizedDist)
                    let biasY = sin(sharkAngle) * forwardBias * strength * (1 - normalizedDist)

                    x += (dx / dist) * strength + biasX
                    y += (dy / dist) * strength + biasY
                }
            }

            // Don't draw if pushed off screen
            guard x > -20 && x < size.width + 20 && y > -20 && y < size.height + 20 else { continue }

            // Flash/shimmer effect
            let flash = sin(time * fish.flickerSpeed * 2.0 + fish.flickerPhase * 3)
            let opacity = flash > 0.85 ? 0.45 : (0.08 + 0.10 * max(0, flash))

            let s = fish.size
            // Tiny elongated ellipse oriented roughly with school direction
            context.fill(
                Ellipse().path(in: CGRect(x: x - s, y: y - s * 0.4, width: s * 2, height: s * 0.8)),
                with: .color(Color(white: 0.75).opacity(opacity))
            )
        }
    }

    // MARK: - Drawing: All Sharks

    private func drawAllSharks(
        context: inout GraphicsContext, size: CGSize, time: Double,
        sharkData: [(pos: CGPoint, angle: CGFloat, shark: Shark)]
    ) {
        for (pos, angle, shark) in sharkData {
            drawSharkBody(context: &context, pos: pos, angle: angle, shark: shark, time: time)
        }
    }

    // MARK: - Shark Body (realistic top-down torpedo silhouette)

    private func drawSharkBody(
        context: inout GraphicsContext, pos: CGPoint, angle: CGFloat,
        shark: Shark, time: Double
    ) {
        let L = shark.bodyLength
        let W = shark.bodyWidth
        let tailSwing = CGFloat(sin(time * shark.tailFrequency)) * W * 0.35

        // Transform helper: local space → world space
        func pt(_ lx: CGFloat, _ ly: CGFloat) -> CGPoint {
            let rx = lx * cos(angle) - ly * sin(angle)
            let ry = lx * sin(angle) + ly * cos(angle)
            return CGPoint(x: rx + pos.x, y: ry + pos.y)
        }

        // Draw main body (without pectoral fins for now)
        var path = Path()

        // -- SNOUT (pointed, streamlined like real shark from above) --
        let nose = pt(L * 0.50, 0)
        path.move(to: nose)

        // -- RIGHT HEAD: sleek, pointed curve from nose to shoulder --
        path.addCurve(
            to: pt(L * 0.15, W * 0.88),        // shoulder (body attachment point)
            control1: pt(L * 0.46, W * 0.18),   // snout pointed and streamlined
            control2: pt(L * 0.32, W * 0.75)    // gradual widening into torpedo shape
        )

        // -- RIGHT BODY (smooth curve to caudal peduncle, skipping fin) --
        path.addCurve(
            to: pt(-L * 0.36, W * 0.12),          // caudal peduncle (very narrow)
            control1: pt(L * 0.05, W * 0.88),      // maintain width briefly
            control2: pt(-L * 0.20, W * 0.50)      // mid-body taper
        )

        // -- TAIL RIGHT LOBE (crescent caudal fin) --
        path.addCurve(
            to: pt(-L * 0.50, W * 0.65 + tailSwing),
            control1: pt(-L * 0.38, W * 0.12),
            control2: pt(-L * 0.47, W * 0.28 + tailSwing * 0.4)
        )

        // -- TAIL NOTCH --
        path.addQuadCurve(
            to: pt(-L * 0.44, tailSwing * 0.2),
            control: pt(-L * 0.49, W * 0.22 + tailSwing * 0.5)
        )

        // -- TAIL LEFT LOBE --
        path.addQuadCurve(
            to: pt(-L * 0.50, -W * 0.65 + tailSwing),
            control: pt(-L * 0.49, -W * 0.22 + tailSwing * 0.5)
        )

        // -- BACK UP TO LEFT PEDUNCLE --
        path.addCurve(
            to: pt(-L * 0.36, -W * 0.12),
            control1: pt(-L * 0.47, -W * 0.28 + tailSwing * 0.4),
            control2: pt(-L * 0.38, -W * 0.12)
        )

        // -- LEFT BODY (mirror, smooth curve back) --
        path.addCurve(
            to: pt(L * 0.15, -W * 0.88),          // shoulder left
            control1: pt(-L * 0.20, -W * 0.50),    // mid-body taper
            control2: pt(L * 0.05, -W * 0.88)      // maintain width briefly
        )

        // -- LEFT HEAD (back to nose) --
        path.addCurve(
            to: nose,
            control1: pt(L * 0.32, -W * 0.75),
            control2: pt(L * 0.46, -W * 0.18)
        )

        path.closeSubpath()

        // -- FILL BODY --
        let base = 0.30 + shark.depthTint * 0.20
        let sharkColor = Color(red: base * 0.78, green: base * 0.85, blue: base * 1.0)
        context.fill(path, with: .color(sharkColor.opacity(shark.opacity)))

        // -- PECTORAL FINS (drawn separately with darker color for distinction) --
        let finColor = Color(red: base * 0.60, green: base * 0.68, blue: base * 0.82)

        // RIGHT PECTORAL FIN - sleek swept-back triangle (medium width)
        var rightFin = Path()
        rightFin.move(to: pt(L * 0.14, W * 0.86))   // forward attachment point
        rightFin.addCurve(
            to: pt(-L * 0.06, W * 1.50),            // fin tip - extends well out from body
            control1: pt(L * 0.09, W * 1.12),        // leading edge curves out smoothly
            control2: pt(-L * 0.01, W * 1.48)        // approaching tip
        )
        rightFin.addCurve(
            to: pt(-L * 0.02, W * 0.80),            // rear attachment point (moderate base)
            control1: pt(-L * 0.08, W * 1.22),       // trailing edge sweeps back
            control2: pt(-L * 0.04, W * 0.92)        // curves back to body
        )
        rightFin.closeSubpath()
        context.fill(rightFin, with: .color(finColor.opacity(shark.opacity * 0.85)))

        // LEFT PECTORAL FIN - mirror
        var leftFin = Path()
        leftFin.move(to: pt(L * 0.14, -W * 0.86))
        leftFin.addCurve(
            to: pt(-L * 0.06, -W * 1.50),
            control1: pt(L * 0.09, -W * 1.12),
            control2: pt(-L * 0.01, -W * 1.48)
        )
        leftFin.addCurve(
            to: pt(-L * 0.02, -W * 0.80),
            control1: pt(-L * 0.08, -W * 1.22),
            control2: pt(-L * 0.04, -W * 0.92)
        )
        leftFin.closeSubpath()
        context.fill(leftFin, with: .color(finColor.opacity(shark.opacity * 0.85)))

        // -- DORSAL FIN (sleek triangle on centerline, offset slightly for 3D depth) --
        var dorsal = Path()
        dorsal.move(to: pt(L * 0.10, 0))
        dorsal.addCurve(
            to: pt(-L * 0.04, W * 0.35),
            control1: pt(L * 0.04, W * 0.08),
            control2: pt(-L * 0.00, W * 0.34)
        )
        dorsal.addCurve(
            to: pt(-L * 0.14, 0),
            control1: pt(-L * 0.08, W * 0.28),
            control2: pt(-L * 0.12, W * 0.06)
        )
        dorsal.closeSubpath()
        context.fill(dorsal, with: .color(Color(white: base * 0.50).opacity(shark.opacity * 0.65)))

        // -- DORSAL RIDGE (dark center stripe running length of body) --
        var ridge = Path()
        let rw = W * 0.08
        ridge.move(to: pt(L * 0.35, 0))
        ridge.addCurve(
            to: pt(-L * 0.30, rw),
            control1: pt(L * 0.10, rw * 1.2),
            control2: pt(-L * 0.10, rw * 1.0)
        )
        ridge.addLine(to: pt(-L * 0.30, -rw))
        ridge.addCurve(
            to: pt(L * 0.35, 0),
            control1: pt(-L * 0.10, -rw * 1.0),
            control2: pt(L * 0.10, -rw * 1.2)
        )
        ridge.closeSubpath()
        context.fill(ridge, with: .color(Color(white: base * 0.60).opacity(shark.opacity * 0.3)))

        // -- LIGHTER BELLY HINT (thin center highlight) --
        var belly = Path()
        let bw = W * 0.06
        belly.move(to: pt(L * 0.32, 0))
        belly.addLine(to: pt(L * 0.08, bw))
        belly.addLine(to: pt(-L * 0.10, bw * 0.5))
        belly.addLine(to: pt(-L * 0.10, -bw * 0.5))
        belly.addLine(to: pt(L * 0.08, -bw))
        belly.closeSubpath()
        context.fill(belly, with: .color(Color(white: base + 0.10).opacity(shark.opacity * 0.25)))
    }

}

#Preview {
    SharkAnimationView()
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.02, green: 0.06, blue: 0.15),
                    Color(red: 0.03, green: 0.12, blue: 0.25),
                    Color(red: 0.05, green: 0.18, blue: 0.32)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .ignoresSafeArea()
}
