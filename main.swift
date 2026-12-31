// NotchCrab — a tiny crab that hangs from your MacBook's notch and reminds you
// to drink water every 25–30 minutes.
//
// Debug flags:
//   --demo            first reminder after 3s, then every ~12s
//   --snapshot <dir>  render a few PNG frames of the animation and exit

import AppKit
import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

extension Notification.Name {
    static let toggleCrab = Notification.Name("NotchCrabToggle")
    static let turnOffCrab = Notification.Name("NotchCrabTurnOff")
}

// MARK: - State

enum Phase { case idle, alert, drinking, happy }

enum Animal: String, CaseIterable {
    case crab, fish, dog, pig, frog
    var name: String { self == .dog ? "Goldendoodle" : rawValue.capitalized }
    var word: String { self == .dog ? "pup" : rawValue }
}

struct SceneState {
    var phase: Phase
    var expanded: Bool
    var elapsed: Double          // seconds spent in the current phase
    var notchW: CGFloat
    var notchH: CGFloat
    var nextMinutes: Int
    var animal = Animal.crab
}

@MainActor
final class CrabModel: ObservableObject {
    @Published var phase: Phase = .idle
    @Published var expanded = false
    @Published var notchW: CGFloat = 0
    @Published var notchH: CGFloat = 24
    @Published var paused = false
    @Published var animal = Animal(rawValue: UserDefaults.standard.string(forKey: "animal") ?? "") ?? .crab {
        didSet { UserDefaults.standard.set(animal.rawValue, forKey: "animal") }
    }
    @Published var hidden = UserDefaults.standard.bool(forKey: "crabHidden") {
        didSet { UserDefaults.standard.set(hidden, forKey: "crabHidden") }
    }
    private(set) var phaseStart = Date()
    private(set) var nextReminder: Date?

    var onInteractive: ((Bool) -> Void)?
    private var timer: Timer?
    private var token = 0
    private let demo: Bool

    init(demo: Bool) { self.demo = demo }

    var nextMinutes: Int {
        guard let n = nextReminder else { return 0 }
        return max(1, Int((n.timeIntervalSinceNow / 60).rounded()))
    }

    // MARK: scheduling

    private func randomInterval() -> TimeInterval {
        demo ? 12 : .random(in: 25 * 60 ... 30 * 60)
    }

    func scheduleNext(after interval: TimeInterval? = nil) {
        timer?.invalidate()
        paused = false
        let d = interval ?? randomInterval()
        nextReminder = Date().addingTimeInterval(d)
        let t = Timer(timeInterval: d, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.remind() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func pause(hours: Double = 1) {
        timer?.invalidate()
        nextReminder = nil
        paused = true
        let t = Timer(timeInterval: hours * 3600, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleNext() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func resume() { scheduleNext() }

    func didWake() {
        guard !paused, let n = nextReminder, n < Date() else { return }
        scheduleNext(after: 8)
    }

    // MARK: phases

    private func set(_ p: Phase) {
        phaseStart = Date()
        phase = p
    }

    private func after(_ seconds: Double, _ tk: Int, _ f: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.token == tk else { return }
                f()
            }
        }
    }

    func remind() {
        guard phase == .idle else { return }
        token += 1
        let tk = token
        set(.alert)
        expanded = true
        onInteractive?(true)
        NSSound(named: "Glass")?.play()
        // Nobody answered: retreat and try again in 5 minutes.
        after(90, tk) { [weak self] in self?.later() }
    }

    func drink() {
        guard phase == .alert else { return }
        token += 1
        let tk = token
        scheduleNext()
        set(.drinking)
        after(2.9, tk) { [weak self] in
            self?.set(.happy)
            self?.after(2.4, tk) { self?.retreat() }
        }
    }

    func later() {
        guard phase == .alert else { return }
        token += 1
        scheduleNext(after: 5 * 60)
        retreat()
    }

    private func retreat() {
        expanded = false
        onInteractive?(false)
        set(.idle)
    }

    /// Menu: "I just drank" — resets the countdown without any ceremony.
    func resetTimer() {
        if phase == .alert { drink() } else { scheduleNext() }
    }
}

// MARK: - Notch geometry

struct NotchGeometry {
    var screen: NSScreen
    var width: CGFloat
    var height: CGFloat

    static func current() -> NotchGeometry {
        let screens = NSScreen.screens
        if let s = screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            let l = s.auxiliaryTopLeftArea?.width ?? 0
            let r = s.auxiliaryTopRightArea?.width ?? 0
            let w = (l > 0 && r > 0) ? s.frame.width - l - r : 190
            return NotchGeometry(screen: s, width: w, height: s.safeAreaInsets.top)
        }
        let s = NSScreen.main ?? screens[0]
        let bar = max(24, s.frame.maxY - s.visibleFrame.maxY)
        return NotchGeometry(screen: s, width: 0, height: bar)   // no notch: the crab hangs off the menu bar
    }
}

// MARK: - Shapes

struct NotchShape: Shape {
    var topR: CGFloat
    var bottomR: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topR, bottomR) }
        set { topR = newValue.first; bottomR = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + topR, y: r.minY + topR),
                       control: CGPoint(x: r.minX + topR, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + topR, y: r.maxY - bottomR))
        p.addQuadCurve(to: CGPoint(x: r.minX + topR + bottomR, y: r.maxY),
                       control: CGPoint(x: r.minX + topR, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - topR - bottomR, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - topR, y: r.maxY - bottomR),
                       control: CGPoint(x: r.maxX - topR, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - topR, y: r.minY + topR))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY),
                       control: CGPoint(x: r.maxX - topR, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - The crab

struct CrabPose {
    var bounce = 0.0, tilt = 0.0, pivotY = 30.0, squash = 1.0
    var leftClaw = CGPoint.zero, rightClaw = CGPoint.zero
    var snapL = 0.3, snapR = 0.3
    var legAmp = 0.0, legFreq = 10.0
    var eyeOpen = 1.0, look = CGPoint.zero, happyEyes = false
    var mouthOpen = 0.0
    var glass = false, glassTilt = 0.0, glassLevel = 1.0
}

private func sstep(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }
private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
    CGPoint(x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t))
}

/// Claw centre for an arm raised `theta` radians above horizontal (crab coords, 64x48 space).
private func clawPos(_ side: Double, _ theta: Double, _ len: Double = 13) -> CGPoint {
    CGPoint(x: 32 + side * 16.5 + side * len * cos(theta), y: 27 - len * sin(theta))
}

func makePose(_ s: SceneState, _ t: Double) -> CrabPose {
    var p = CrabPose()
    let e = s.elapsed
    switch s.phase {
    case .idle:
        // Hanging from the notch by both claws, blinking, occasionally waving.
        p.pivotY = 12
        p.tilt = sin(t * 1.4) * 0.06
        let cyc = t.truncatingRemainder(dividingBy: 9.0)
        let wave = (cyc > 6.0 && cyc < 7.6) ? sin((cyc - 6.0) / 1.6 * .pi) : 0
        p.leftClaw = clawPos(-1, 1.3 + 0.04 * sin(t * 2))
        p.rightClaw = clawPos(1, 1.3 - 0.45 * wave + 0.3 * wave * sin(t * 15))
        p.snapL = 0.25 + 0.1 * sin(t * 3)
        p.snapR = wave > 0 ? 0.5 + 0.5 * sin(t * 15) : 0.25
        p.legAmp = 1.2; p.legFreq = 2.2
        if s.animal != .crab {
            p.leftClaw = clawPos(-1, -0.7, 8)
            p.rightClaw = clawPos(1, -0.7 + 1.5 * wave + 0.25 * wave * sin(t * 15), 8 + 2 * wave)
        }
        let b = (t + 1.3).truncatingRemainder(dividingBy: 4.2)
        p.eyeOpen = b > 4.0 ? max(0.08, 1 - sin((b - 4.0) / 0.2 * .pi)) : 1
        p.look = CGPoint(x: sin(t * 0.6) * 0.9, y: 0.25)

    case .alert:
        let hop = abs(sin(e * 5.5))
        p.bounce = -hop * 4
        p.squash = 0.94 + 0.08 * hop
        p.tilt = sin(e * 2.75) * 0.07
        p.leftClaw = clawPos(-1, 1.0 + 0.45 * sin(e * 10))
        p.snapL = 0.5 + 0.5 * sin(e * 10)
        p.rightClaw = clawPos(1, 0.7 + 0.05 * sin(e * 3))
        p.glass = true; p.glassTilt = 0.08 * sin(e * 5); p.glassLevel = 1
        p.legAmp = 3.2; p.legFreq = 16
        p.look = CGPoint(x: 0, y: 0.45)
        p.mouthOpen = 0.55 + 0.3 * sin(e * 5.5)

    case .drinking:
        let up = sstep(e / 0.6) * (1 - sstep((e - 2.6) / 0.4))
        p.rightClaw = lerp(clawPos(1, 0.7), CGPoint(x: 45, y: 31), up)
        p.glass = true
        p.glassTilt = 1.25 * sstep((e - 0.3) / 0.7) * (1 - sstep((e - 2.6) / 0.4))
        p.glassLevel = 1 - 0.97 * sstep((e - 0.9) / 1.5)
        p.leftClaw = clawPos(-1, 0.15, 11)         // one claw on the hip
        p.squash = 1 + 0.02 * sin(e * 18)           // gulp
        p.legAmp = 0.4; p.legFreq = 6
        p.happyEyes = e > 0.7 && e < 2.7
        p.look = CGPoint(x: 0, y: 0.3)

    case .happy:
        let hop = abs(sin(e * 6.5))
        p.bounce = -hop * 5
        p.squash = 0.94 + 0.08 * hop
        p.leftClaw = clawPos(-1, 1.25 + 0.22 * sin(e * 11))
        p.rightClaw = clawPos(1, 1.25 + 0.22 * sin(e * 11 + 1.5))
        p.snapL = 0.5 + 0.5 * sin(e * 11); p.snapR = 0.5 + 0.5 * sin(e * 11 + 1.5)
        p.happyEyes = true
        p.mouthOpen = 0.9
        p.legAmp = 3; p.legFreq = 18
    }
    return p
}

private let shell = Color(red: 0.80, green: 0.16, blue: 0.14)
private let shellLight = Color(red: 0.92, green: 0.32, blue: 0.27)
private let shellDark = Color(red: 0.58, green: 0.10, blue: 0.10)
private let ink = Color(red: 0.16, green: 0.08, blue: 0.10)
private let water = Color(red: 0.38, green: 0.78, blue: 1.0)

/// Draws the crab in a 84x60 canvas (the 64x48 crab sits at +10,+6 so claws can swing wide).
func drawCrab(_ ctx: inout GraphicsContext, _ p: CrabPose, _ t: Double) {
    var c = ctx
    c.translateBy(x: 10, y: 6)
    c.translateBy(x: 0, y: p.bounce)
    c.translateBy(x: 32, y: p.pivotY)
    c.rotate(by: .radians(p.tilt))
    c.translateBy(x: -32, y: -p.pivotY)
    c.translateBy(x: 32, y: 45)
    c.scaleBy(x: 1 + (1 - p.squash) * 0.6, y: p.squash)
    c.translateBy(x: -32, y: -45)

    let round = StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)

    // Legs
    for side in [-1.0, 1.0] {
        for i in 0..<3 {
            let ph = t * p.legFreq + Double(i) * 1.3 + (side > 0 ? .pi : 0)
            let w = sin(ph) * p.legAmp
            let sx = 32 + side * (9 + Double(i) * 3.5), sy = 35.0 + Double(i) * 1.2
            let kx = sx + side * (6 + w * 0.4), ky = sy + 3 - abs(w) * 0.3
            let ex = kx + side * 2.5, ey = 45.5 + w * 0.6
            var leg = Path()
            leg.move(to: CGPoint(x: sx, y: sy))
            leg.addLine(to: CGPoint(x: kx, y: ky))
            leg.addLine(to: CGPoint(x: ex, y: ey))
            c.stroke(leg, with: .color(shellDark), style: round)
        }
    }

    // Eye stalks
    for ex in [25.0, 39.0] {
        var st = Path()
        st.move(to: CGPoint(x: ex, y: 20)); st.addLine(to: CGPoint(x: ex, y: 14))
        c.stroke(st, with: .color(shellDark), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
    }

    // Arms
    for (side, claw) in [(-1.0, p.leftClaw), (1.0, p.rightClaw)] {
        var arm = Path()
        arm.move(to: CGPoint(x: 32 + side * 16.5, y: 27))
        arm.addLine(to: claw)
        c.stroke(arm, with: .color(shell), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
    }

    // Body
    let body = Path(ellipseIn: CGRect(x: 13, y: 17, width: 38, height: 24))
    c.fill(body, with: .linearGradient(Gradient(colors: [shellLight, shell, shellDark]),
                                       startPoint: CGPoint(x: 32, y: 17), endPoint: CGPoint(x: 32, y: 41)))
    c.fill(Path(ellipseIn: CGRect(x: 18, y: 19, width: 13, height: 5)), with: .color(.white.opacity(0.3)))

    // Eyes
    for ex in [25.0, 39.0] {
        let cy = 12.5, r = 4.4
        if p.happyEyes {
            c.fill(Path(ellipseIn: CGRect(x: ex - r, y: cy - r, width: 2 * r, height: 2 * r)), with: .color(.white))
            var a = Path()
            a.move(to: CGPoint(x: ex - 3.0, y: cy + 1.5))
            a.addQuadCurve(to: CGPoint(x: ex + 3.0, y: cy + 1.5), control: CGPoint(x: ex, y: cy - 3.8))
            c.stroke(a, with: .color(ink), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
        } else {
            let h = 2 * r * p.eyeOpen
            c.fill(Path(ellipseIn: CGRect(x: ex - r, y: cy - h / 2, width: 2 * r, height: h)), with: .color(.white))
            let pr = 2.2, ph = 2 * pr * p.eyeOpen
            let px = ex + p.look.x * 1.5, py = cy + p.look.y * 1.2
            c.fill(Path(ellipseIn: CGRect(x: px - pr, y: py - ph / 2, width: 2 * pr, height: ph)), with: .color(ink))
            if p.eyeOpen > 0.5 {
                c.fill(Path(ellipseIn: CGRect(x: px - 0.2, y: py - 1.4, width: 1.2, height: 1.2)), with: .color(.white))
            }
        }
    }

    // Face
    c.fill(Path(ellipseIn: CGRect(x: 17.5, y: 29, width: 5.5, height: 3.2)), with: .color(Color(red: 1, green: 0.55, blue: 0.62).opacity(0.7)))
    c.fill(Path(ellipseIn: CGRect(x: 41, y: 29, width: 5.5, height: 3.2)), with: .color(Color(red: 1, green: 0.55, blue: 0.62).opacity(0.7)))
    if p.mouthOpen > 0.15 {
        let h = 4.6 * p.mouthOpen
        c.fill(Path(ellipseIn: CGRect(x: 29.2, y: 28.4, width: 5.6, height: h)), with: .color(ink))
        c.fill(Path(ellipseIn: CGRect(x: 30.4, y: 28.4 + h * 0.5, width: 3.2, height: h * 0.5)),
               with: .color(Color(red: 1, green: 0.5, blue: 0.55)))
    } else {
        var m = Path()
        m.move(to: CGPoint(x: 29.0, y: 29.6))
        m.addQuadCurve(to: CGPoint(x: 35.0, y: 29.6), control: CGPoint(x: 32, y: 33))
        c.stroke(m, with: .color(ink), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
    }

    drawGlass(&c, p)

    // Claws (pac-man style pincers, mouth pointing away from the shoulder)
    for (side, claw, snap) in [(-1.0, p.leftClaw, p.snapL), (1.0, p.rightClaw, p.snapR)] {
        let sh = CGPoint(x: 32 + side * 16.5, y: 27)
        let dir = atan2(claw.y - sh.y, claw.x - sh.x)
        let gap = 0.28 + 0.45 * snap
        let r = 6.2, n = 14
        var path = Path()
        path.move(to: claw)
        for k in 0...n {
            let a = dir + gap + (2 * .pi - 2 * gap) * Double(k) / Double(n)
            path.addLine(to: CGPoint(x: claw.x + r * cos(a), y: claw.y + r * sin(a)))
        }
        path.closeSubpath()
        c.fill(path, with: .linearGradient(Gradient(colors: [shellLight, shell]),
                                           startPoint: CGPoint(x: claw.x, y: claw.y - r),
                                           endPoint: CGPoint(x: claw.x, y: claw.y + r)))
        c.stroke(path, with: .color(shellDark), style: StrokeStyle(lineWidth: 0.9, lineJoin: .round))
    }
}

/// The glass, held at the right hand.
func drawGlass(_ c: inout GraphicsContext, _ p: CrabPose) {
    guard p.glass else { return }
    let pos = p.rightClaw
    c.drawLayer { g in
        g.translateBy(x: pos.x, y: pos.y)
        g.rotate(by: .radians(-p.glassTilt))
        var glass = Path()
        glass.move(to: CGPoint(x: -5.2, y: -12.5)); glass.addLine(to: CGPoint(x: 5.2, y: -12.5))
        glass.addLine(to: CGPoint(x: 3.9, y: 0)); glass.addLine(to: CGPoint(x: -3.9, y: 0))
        glass.closeSubpath()
        g.fill(glass, with: .color(.white.opacity(0.2)))
        if p.glassLevel > 0.02 {
            g.drawLayer { w in
                w.clip(to: glass)
                w.translateBy(x: 0, y: -12.5 * p.glassLevel)
                w.rotate(by: .radians(p.glassTilt))
                w.fill(Path(CGRect(x: -30, y: 0, width: 60, height: 60)), with: .color(water))
            }
        }
        g.stroke(glass, with: .color(.white.opacity(0.92)), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
    }
}

// MARK: - The other animals

private func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Path {
    Path(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h))   // centre + size
}

private func drawEyes(_ c: inout GraphicsContext, _ p: CrabPose, y: Double, dx: Double, r: Double, white: Bool) {
    for ex in [32 - dx, 32 + dx] {
        if white { c.fill(oval(ex, y, 2 * r, 2 * r * (p.happyEyes ? 1 : p.eyeOpen)), with: .color(.white)) }
        if p.happyEyes {
            var a = Path()
            a.move(to: CGPoint(x: ex - r * 0.7, y: y + 1))
            a.addQuadCurve(to: CGPoint(x: ex + r * 0.7, y: y + 1), control: CGPoint(x: ex, y: y - r))
            c.stroke(a, with: .color(ink), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        } else {
            let pr = white ? r * 0.55 : r
            let px = ex + p.look.x, py = y + p.look.y * 0.8
            c.fill(oval(px, py, 2 * pr, 2 * pr * p.eyeOpen), with: .color(ink))
            if p.eyeOpen > 0.5 { c.fill(oval(px + 0.6, py - 0.8, 1.2, 1.2), with: .color(.white)) }
        }
    }
}

private func drawMouth(_ c: inout GraphicsContext, _ p: CrabPose, y: Double, w: Double) {
    if p.mouthOpen > 0.15 {
        let h = 5 * p.mouthOpen
        c.fill(oval(32, y + h / 2, 5.6, h), with: .color(ink))
        c.fill(oval(32, y + h * 0.75, 3.4, h * 0.5), with: .color(Color(red: 1, green: 0.5, blue: 0.55)))
    } else {
        var m = Path()
        m.move(to: CGPoint(x: 32 - w / 2, y: y))
        m.addQuadCurve(to: CGPoint(x: 32 + w / 2, y: y), control: CGPoint(x: 32, y: y + 3.4))
        c.stroke(m, with: .color(ink), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
    }
}

private func drawBlush(_ c: inout GraphicsContext, y: Double, dx: Double) {
    for side in [-1.0, 1.0] {
        c.fill(oval(32 + side * dx, y, 5.5, 3.2), with: .color(Color(red: 1, green: 0.45, blue: 0.55).opacity(0.55)))
    }
}

private func drawFeet(_ c: inout GraphicsContext, _ p: CrabPose, _ t: Double, color: Color, tip: Color) {
    for side in [-1.0, 1.0] {
        let w = sin(t * p.legFreq + (side > 0 ? .pi : 0)) * p.legAmp * 0.5
        c.fill(Path(roundedRect: CGRect(x: 32 + side * 9 - 3.5, y: 36, width: 7, height: 10 + w), cornerRadius: 3.5),
               with: .color(color))
        c.fill(oval(32 + side * 9, 44.5 + w, 8, 4), with: .color(tip))
    }
}

/// Arms reach to the same hand positions the crab uses, so every animal waves and drinks alike.
private func drawArms(_ c: inout GraphicsContext, _ p: CrabPose, color: Color, tip: Color) {
    drawGlass(&c, p)
    for (side, hand) in [(-1.0, p.leftClaw), (1.0, p.rightClaw)] {
        var arm = Path()
        arm.move(to: CGPoint(x: 32 + side * 12, y: 32)); arm.addLine(to: hand)
        c.stroke(arm, with: .color(color), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        c.fill(oval(hand.x, hand.y, 7.5, 7.5), with: .color(tip))
    }
}

private func drawFish(_ c: inout GraphicsContext, _ p: CrabPose, _ t: Double) {
    let body = Color(red: 1.0, green: 0.60, blue: 0.14), fin = Color(red: 0.93, green: 0.40, blue: 0.08)
    let swish = sin(t * max(p.legFreq, 2) * 0.5) * 3
    var tail = Path()
    tail.move(to: CGPoint(x: 32, y: 36))
    tail.addQuadCurve(to: CGPoint(x: 21 + swish, y: 50), control: CGPoint(x: 24, y: 40))
    tail.addQuadCurve(to: CGPoint(x: 43 + swish, y: 50), control: CGPoint(x: 32 + swish, y: 43))
    tail.addQuadCurve(to: CGPoint(x: 32, y: 36), control: CGPoint(x: 40, y: 40))
    c.fill(tail, with: .color(fin))
    var top = Path()
    top.move(to: CGPoint(x: 22, y: 14))
    top.addQuadCurve(to: CGPoint(x: 40, y: 12), control: CGPoint(x: 34, y: -1))
    c.fill(top, with: .color(fin))
    c.fill(oval(32, 25, 38, 30), with: .color(body))
    c.fill(oval(32, 33, 26, 12), with: .color(Color(red: 1.0, green: 0.82, blue: 0.45)))
    c.fill(oval(25, 14.5, 11, 4), with: .color(.white.opacity(0.35)))
    drawEyes(&c, p, y: 21, dx: 8, r: 4.8, white: true)
    drawBlush(&c, y: 28, dx: 13)
    drawMouth(&c, p, y: 29, w: 5)
    drawGlass(&c, p)
    // Side fins, fanning out to the same spots the others use for hands
    for (side, hand) in [(-1.0, p.leftClaw), (1.0, p.rightClaw)] {
        let root = CGPoint(x: 32 + side * 17, y: 29)
        let a = atan2(hand.y - root.y, hand.x - root.x)
        let len = max(8, hypot(hand.x - root.x, hand.y - root.y) + 2)
        func at(_ d: Double, _ turn: Double) -> CGPoint { CGPoint(x: root.x + d * cos(a + turn), y: root.y + d * sin(a + turn)) }
        var f = Path()
        f.move(to: root)
        f.addQuadCurve(to: at(len, -0.3), control: at(len * 0.55, -0.55))
        f.addQuadCurve(to: at(len, 0.3), control: at(len * 1.2, 0))
        f.addQuadCurve(to: root, control: at(len * 0.55, 0.55))
        c.fill(f, with: .color(fin))
    }
}

private func drawDog(_ c: inout GraphicsContext, _ p: CrabPose, _ t: Double) {
    let fur = Color(red: 0.89, green: 0.66, blue: 0.36), dark = Color(red: 0.76, green: 0.51, blue: 0.24)
    let cream = Color(red: 0.98, green: 0.86, blue: 0.62)
    let wag = sin(t * max(p.legFreq, 3)) * 3
    for (x, y, d) in [(46.0, 37.0, 7.0), (50 + wag * 0.5, 33, 6), (52 + wag, 29, 7)] { c.fill(oval(x, y, d, d), with: .color(dark)) }
    drawFeet(&c, p, t, color: fur, tip: cream)
    c.fill(oval(32, 36, 24, 16), with: .color(fur))
    // Curly head: a round base with puffs around the edge
    c.fill(oval(32, 22, 29, 27), with: .color(fur))
    for i in 0..<12 {
        let a = Double(i) / 12 * 2 * .pi
        c.fill(oval(32 + cos(a) * 13.5, 22 + sin(a) * 12.5, 8, 8), with: .color(fur))
    }
    for (x, y) in [(28.0, 9.0), (33, 7.5), (37, 10)] { c.fill(oval(x, y, 8, 8), with: .color(fur)) }
    // Floppy curly ears
    let flop = p.bounce * -0.3
    for side in [-1.0, 1.0] {
        for (x, y, d) in [(14.0, 17.0, 9.0), (17, 22, 10), (18, 28, 11), (17, 33, 9)] {
            c.fill(oval(32 + side * x, y + flop, d, d), with: .color(dark))
        }
    }
    c.fill(oval(32, 28, 17, 13), with: .color(cream))
    drawEyes(&c, p, y: 19.5, dx: 7, r: 2.8, white: false)
    c.fill(oval(32, 25.5, 6.5, 4.6), with: .color(ink))
    c.fill(oval(31, 24.6, 2, 1.2), with: .color(.white.opacity(0.7)))
    drawMouth(&c, p, y: 29, w: 7)
    drawBlush(&c, y: 26, dx: 12)
    drawArms(&c, p, color: fur, tip: cream)
}

private func drawPig(_ c: inout GraphicsContext, _ p: CrabPose, _ t: Double) {
    let skin = Color(red: 1.0, green: 0.67, blue: 0.73), deep = Color(red: 0.91, green: 0.45, blue: 0.56)
    var curl = Path()
    curl.move(to: CGPoint(x: 45, y: 36))
    curl.addCurve(to: CGPoint(x: 55, y: 30), control1: CGPoint(x: 60, y: 39), control2: CGPoint(x: 47, y: 27))
    c.stroke(curl, with: .color(deep), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    drawFeet(&c, p, t, color: skin, tip: deep)
    for side in [-1.0, 1.0] {
        var ear = Path()
        ear.move(to: CGPoint(x: 32 + side * 6, y: 11))
        ear.addQuadCurve(to: CGPoint(x: 32 + side * 19, y: 4), control: CGPoint(x: 32 + side * 10, y: 2))
        ear.addQuadCurve(to: CGPoint(x: 32 + side * 17, y: 19), control: CGPoint(x: 32 + side * 21, y: 12))
        c.fill(ear, with: .color(deep))
    }
    c.fill(oval(32, 25, 37, 32), with: .color(skin))
    c.fill(oval(25, 14, 10, 4), with: .color(.white.opacity(0.35)))
    drawEyes(&c, p, y: 19, dx: 9, r: 2.6, white: false)
    c.fill(oval(32, 26, 14, 9.5), with: .color(deep))
    for side in [-1.0, 1.0] { c.fill(oval(32 + side * 3, 26, 2.6, 4), with: .color(ink.opacity(0.75))) }
    drawBlush(&c, y: 28, dx: 13)
    drawMouth(&c, p, y: 33, w: 6)
    drawArms(&c, p, color: skin, tip: deep)
}

private func drawFrog(_ c: inout GraphicsContext, _ p: CrabPose, _ t: Double) {
    let green = Color(red: 0.42, green: 0.76, blue: 0.28), dark = Color(red: 0.26, green: 0.58, blue: 0.20)
    drawFeet(&c, p, t, color: dark, tip: dark)
    for ex in [23.0, 41.0] { c.fill(oval(ex, 15, 15, 15), with: .color(green)) }
    c.fill(oval(32, 29, 39, 27), with: .color(green))
    c.fill(oval(32, 36, 24, 11), with: .color(Color(red: 0.87, green: 0.95, blue: 0.62)))
    drawEyes(&c, p, y: 14, dx: 9, r: 5, white: true)
    drawBlush(&c, y: 28, dx: 13)
    drawMouth(&c, p, y: 26, w: 15)
    drawArms(&c, p, color: green, tip: dark)
}

/// Draws whichever animal was picked, with the same bounce, tilt and squash.
func drawAnimal(_ ctx: inout GraphicsContext, _ animal: Animal, _ p: CrabPose, _ t: Double) {
    if animal == .crab { drawCrab(&ctx, p, t); return }
    var c = ctx
    c.translateBy(x: 10, y: 6 + p.bounce)
    c.translateBy(x: 32, y: p.pivotY)
    c.rotate(by: .radians(p.tilt))
    c.translateBy(x: -32, y: -p.pivotY)
    c.translateBy(x: 32, y: 45)
    c.scaleBy(x: 1 + (1 - p.squash) * 0.6, y: p.squash)
    c.translateBy(x: -32, y: -45)
    switch animal {
    case .fish: drawFish(&c, p, t)
    case .dog: drawDog(&c, p, t)
    case .pig: drawPig(&c, p, t)
    case .frog: drawFrog(&c, p, t)
    case .crab: break
    }
}

struct CrabView: View {
    var animal = Animal.crab
    let pose: CrabPose
    let t: Double
    var body: some View {
        Canvas { ctx, _ in drawAnimal(&ctx, animal, pose, t) }
            .frame(width: 84, height: 60)
    }
}

// MARK: - Scene

struct NotchScene: View {
    let s: SceneState
    let t: Double
    var onDrink: () -> Void = {}
    var onLater: () -> Void = {}

    static let size = CGSize(width: 400, height: 220)

    var body: some View {
        let pillW = max(s.notchW + 130, 330)
        let pillH = s.notchH + 92
        let w = s.expanded ? pillW : s.notchW
        let h = s.expanded ? pillH : s.notchH
        let cx = Self.size.width / 2
        let crabX = s.expanded ? cx - pillW / 2 + 14 + 54 : cx
        let crabY = s.expanded ? s.notchH + 43 : s.notchH / 2 - 1
        let pose = makePose(s, t)

        ZStack(alignment: .top) {
            NotchShape(topR: s.expanded ? 14 : 0, bottomR: s.expanded ? 26 : 8)
                .fill(Color.black)
                .frame(width: w, height: h)

            // Water drops floating up while the crab is asking
            if s.phase == .alert { drops }
            if s.phase == .happy { hearts }

            CrabView(animal: s.animal, pose: pose, t: t)
                .scaleEffect(s.expanded ? 1.25 : 0.62)
                .opacity(s.expanded ? 1 : 0)   // only shows up for reminders
                .position(x: crabX, y: crabY)

            textBlock(pillW: pillW)
                .frame(width: 190, alignment: .leading)
                .position(x: cx - pillW / 2 + 14 + 54 + 46 + 95, y: s.notchH + 46)
                .opacity(s.expanded ? 1 : 0)
                .animation(.easeOut(duration: 0.25).delay(s.expanded ? 0.25 : 0), value: s.expanded)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .animation(.spring(response: 0.55, dampingFraction: 0.68), value: s.expanded)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func textBlock(pillW: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            switch s.phase {
            case .alert, .idle:
                Text("Sip time!")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Your \(s.animal.word) is parched 💧")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                HStack(spacing: 8) {
                    Button(action: onDrink) {
                        Text("I drank 💧")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(water))
                    }
                    .buttonStyle(.plain)
                    Button(action: onLater) {
                        Text("Later")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 6)
            case .drinking:
                Text("Glug glug…")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Look at that hydration")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
            case .happy:
                Text("Ahh, nice! 💙")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Next sip in ~\(s.nextMinutes) min")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .id(s.phase == .idle ? Phase.alert : s.phase)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.2), value: s.phase)
    }

    private var drops: some View {
        let cx = Self.size.width / 2
        let base = max(s.notchW + 130, 330) / 2
        return ZStack {
            ForEach(0..<3, id: \.self) { i in
                let ph = (t * 0.9 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                Image(systemName: "drop.fill")
                    .font(.system(size: 8 + CGFloat(i) * 1.5))
                    .foregroundStyle(water.opacity(sin(ph * .pi)))
                    .position(x: cx - base + 14 + 54 + CGFloat(i - 1) * 26 + 6,
                              y: s.notchH + 14 - CGFloat(ph) * 6)
            }
        }
        .opacity(s.expanded ? 1 : 0)
    }

    private var hearts: some View {
        let cx = Self.size.width / 2
        let base = max(s.notchW + 130, 330) / 2
        return ZStack {
            ForEach(0..<4, id: \.self) { i in
                let ph = min(1, max(0, (s.elapsed - Double(i) * 0.25) / 1.4))
                Image(systemName: "heart.fill")
                    .font(.system(size: 9 + CGFloat(i % 2) * 3))
                    .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.55).opacity(sin(ph * .pi)))
                    .position(x: cx - base + 14 + 54 + CGFloat(i - 2) * 16 + 8,
                              y: s.notchH + 28 - CGFloat(ph) * 26)
            }
        }
    }
}

struct LiveNotch: View {
    @ObservedObject var model: CrabModel
    var body: some View {
        // Calm 20 fps while the crab is just hanging out; full speed while it's performing.
        TimelineView(.animation(minimumInterval: (model.phase == .idle && !model.expanded) ? 1.0 / 20 : nil)) { tl in
            NotchScene(
                s: SceneState(phase: model.phase, expanded: model.expanded,
                              elapsed: tl.date.timeIntervalSince(model.phaseStart),
                              notchW: model.notchW, notchH: model.notchH,
                              nextMinutes: model.nextMinutes, animal: model.animal),
                t: tl.date.timeIntervalSinceReferenceDate,
                onDrink: { model.drink() },
                onLater: { model.later() })
        }
    }
}

// MARK: - Window

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Allow the window to sit over the menu bar / notch region.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var panel: NotchPanel!
    private var model: CrabModel!
    private var statusItem: NSStatusItem!
    private let animalMenu = NSMenu()
    private let nextItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "Pause for 1 hour", action: #selector(togglePause), keyEquivalent: "")
    private let hideItem = NSMenuItem(title: "Hide crab", action: #selector(toggleHidden), keyEquivalent: "")
    private var hotKeyRef: EventHotKeyRef?
    private var offKeyRef: EventHotKeyRef?
    private let loginItem = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_ n: Notification) {
        let demo = CommandLine.arguments.contains("--demo")
        model = CrabModel(demo: demo)

        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        let hv = FirstMouseHostingView(rootView: LiveNotch(model: model))
        if #available(macOS 13.3, *) { hv.safeAreaRegions = [] }
        panel.contentView = hv
        model.onInteractive = { [weak self] on in self?.panel.ignoresMouseEvents = !on }
        layoutPanel()
        panel.orderFrontRegardless()

        buildStatusItem()
        NotificationCenter.default.addObserver(forName: .toggleCrab, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleHidden() }
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        NotificationCenter.default.addObserver(forName: .turnOffCrab, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.turnOff() }
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var key = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            let name: Notification.Name = key.id == 2 ? .turnOffCrab : .toggleCrab
            DispatchQueue.main.async { NotificationCenter.default.post(name: name, object: nil) }
            return noErr
        }, 1, &spec, nil, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_C), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x43524142), id: 1),
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        RegisterEventHotKey(UInt32(kVK_ANSI_Q), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x43524142), id: 2),
                            GetApplicationEventTarget(), 0, &offKeyRef)

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutPanel() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.didWake() }
        }

        model.scheduleNext(after: demo ? 3 : nil)
    }

    private func layoutPanel() {
        let g = NotchGeometry.current()
        model.notchW = g.width
        model.notchH = g.height
        let sz = NotchScene.size
        panel.setFrame(NSRect(x: g.screen.frame.midX - sz.width / 2,
                              y: g.screen.frame.maxY - sz.height,
                              width: sz.width, height: sz.height), display: true)
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: 32)
        statusItem.button?.title = "🦀"
        updateStatusIcon()
        let iconTimer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusIcon() }
        }
        RunLoop.main.add(iconTimer, forMode: .common)
        let menu = NSMenu()
        menu.delegate = self
        nextItem.isEnabled = false
        menu.addItem(nextItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Remind me now", action: #selector(remindNow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "I just drank — reset timer", action: #selector(justDrank), keyEquivalent: "").target = self
        pauseItem.target = self
        menu.addItem(pauseItem)
        hideItem.target = self
        menu.addItem(hideItem)
        let choose = NSMenuItem(title: "Choose animal", action: nil, keyEquivalent: "")
        for a in Animal.allCases {
            let item = animalMenu.addItem(withTitle: a.name, action: #selector(pickAnimal), keyEquivalent: "")
            item.target = self
            item.representedObject = a.rawValue
        }
        choose.submenu = animalMenu
        menu.addItem(choose)
        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(withTitle: "Turn off NotchCrab  (⌃⌥Q)", action: #selector(turnOff), keyEquivalent: "").target = self
        statusItem.menu = menu
    }

    private func updateStatusIcon() {
        statusItem.isVisible = !model.hidden
        let st = SceneState(phase: model.phase == .alert ? .alert : .idle, expanded: false,
                            elapsed: Date().timeIntervalSince(model.phaseStart),
                            notchW: 0, notchH: 0, nextMinutes: 0, animal: model.animal)
        var pose = makePose(st, Date().timeIntervalSinceReferenceDate)
        pose.tilt *= 0.5
        // Snug while resting; wider only during reminders so raised arms aren't cut off.
        let width: CGFloat = st.phase == .alert ? 36 : 32
        if statusItem.length != width { statusItem.length = width }
        let r = ImageRenderer(content: CrabView(animal: model.animal, pose: pose, t: Date().timeIntervalSinceReferenceDate)
            .scaleEffect(0.5).offset(x: st.phase == .alert ? 0 : -1).frame(width: width, height: 30))
        r.scale = 2
        if let img = r.nsImage, img.size.width > 0 {
            img.isTemplate = false
            statusItem.button?.image = img
            statusItem.button?.title = ""
        } else { NSLog("NotchCrab: status icon render failed") }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        nextItem.title = model.paused ? "Paused" : "Next sip in ~\(model.nextMinutes) min"
        pauseItem.title = model.paused ? "Resume reminders" : "Pause for 1 hour"
        hideItem.title = "\(model.hidden ? "Show" : "Hide") \(model.animal.word)  (⌃⌥C)"
        for item in animalMenu.items { item.state = item.representedObject as? String == model.animal.rawValue ? .on : .off }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleHidden() { model.hidden.toggle() }
    @objc private func pickAnimal(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let a = Animal(rawValue: raw) { model.animal = a }
    }
    /// Quits completely. The crab is visible again the next time the app is opened.
    @objc private func turnOff() {
        model.hidden = false
        NSApp.terminate(nil)
    }
    /// Opening the app again (Finder/Spotlight) also toggles the crab.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.hidden.toggle(); return false
    }
    @objc private func remindNow() { model.remind() }
    @objc private func justDrank() { model.resetTimer() }
    @objc private func togglePause() { model.paused ? model.resume() : model.pause() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("NotchCrab: login item change failed: \(error)") }
    }
}

// MARK: - Snapshot mode (for checking the artwork without a screen)

struct SnapshotFrame: View {
    let s: SceneState
    let t: Double
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.55, green: 0.68, blue: 0.85), Color(red: 0.85, green: 0.78, blue: 0.9)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Rectangle().fill(.white.opacity(0.25)).frame(height: s.notchH).frame(maxHeight: .infinity, alignment: .top)
            NotchShape(topR: 0, bottomR: 10).fill(.black).frame(width: s.notchW, height: s.notchH)
            NotchScene(s: s, t: t)
        }
        .frame(width: NotchScene.size.width, height: NotchScene.size.height)
    }
}

@MainActor
func runSnapshots(to dir: String) {
    let sheet = VStack(spacing: 0) {
        ForEach(Animal.allCases, id: \.self) { a in
            HStack(spacing: 0) {
                ForEach(Array([(Phase.idle, 1.0), (.idle, 6.8), (.alert, 0.35), (.drinking, 1.6), (.happy, 0.6)].enumerated()), id: \.offset) { _, c in
                    CrabView(animal: a, pose: makePose(SceneState(phase: c.0, expanded: false, elapsed: c.1, notchW: 0, notchH: 0,
                                                                  nextMinutes: 0, animal: a), c.0 == .idle ? c.1 : 3), t: c.0 == .idle ? c.1 : 3)
                }
            }
        }
    }.background(Color.black)
    let sr = ImageRenderer(content: sheet)
    sr.scale = 4
    if let cg = sr.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(dir)/animals.png"))
    }
    func st(_ p: Phase, _ ex: Bool, _ e: Double) -> SceneState {
        SceneState(phase: p, expanded: ex, elapsed: e, notchW: 190, notchH: 32, nextMinutes: 27)
    }
    let cases: [(String, SceneState, Double)] = [
        ("1-idle", st(.idle, false, 0), 1.0),
        ("2-idle-wave", st(.idle, false, 0), 6.8),
        ("3-alert", st(.alert, true, 0.35), 3.0),
        ("4-alert-hop", st(.alert, true, 0.7), 3.0),
        ("5-drinking", st(.drinking, true, 1.6), 3.0),
        ("6-happy", st(.happy, true, 0.6), 3.0),
    ]
    for (name, s, t) in cases {
        let r = ImageRenderer(content: SnapshotFrame(s: s, t: t))
        r.scale = 3
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { continue }
        try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
}

// MARK: - App icon (build.sh turns this PNG into AppIcon.icns)

struct AppIconView: View {
    var body: some View {
        var pose = CrabPose()
        pose.leftClaw = clawPos(-1, 1.05)
        pose.rightClaw = clawPos(1, 0.7)
        pose.glass = true
        pose.mouthOpen = 0.6
        pose.look = CGPoint(x: 0, y: 0.3)
        return ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.72, green: 0.90, blue: 1.0), Color(red: 0.36, green: 0.68, blue: 0.95)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
            CrabView(pose: pose, t: 0).scaleEffect(10.5)
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor
func writeAppIcon(to path: String) -> Bool {
    let r = ImageRenderer(content: AppIconView())
    r.scale = 1
    guard let cg = r.cgImage,
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: path))) != nil
}

// MARK: - Entry

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    MainActor.assumeIsolated { runSnapshots(to: args[i + 1]) }
    exit(0)
}

if let i = args.firstIndex(of: "--icon"), i + 1 < args.count {
    exit(MainActor.assumeIsolated { writeAppIcon(to: args[i + 1]) } ? 0 : 1)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
