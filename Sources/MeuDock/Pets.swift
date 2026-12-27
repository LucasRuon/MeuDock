import AppKit
import SwiftUI

// Pets (F8.3): a creature that walks on top of the dock bar. Own drawing in layers, animated by
// Core Animation; the app only wakes up to choose what the creature does next.

enum PetKind: String, CaseIterable, Identifiable {
    case none, cat, drone, santa

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return String(localized: "None")
        case .cat: return String(localized: "Cat")
        case .drone: return String(localized: "Drone")
        case .santa: return String(localized: "Santa")
        }
    }
}

/// What the pet is doing.
private enum PetAct: String {
    case walk, sit, groom, sleep, stretch, wave, scan
}

private enum PetMode {
    /// Dock hidden or covered: nothing moves and the creature doesn't appear.
    case hidden
    /// "Reduce motion": appears standing still.
    case still
    /// Mac idle: sleeps.
    case asleep
    case active
}

/// A dock's stage: the strip just above the bar, as long as the bar. Coordinates with the origin at the top
/// left of the strip; the floor (the top of the bar) is `y == height`.
final class PetStage {
    static let height: CGFloat = 44
    /// How far below the contour the panel still hides: the tail and paws go down a little into the
    /// bar, and the panel only enters it by one point.
    private static let underPanel: CGFloat = 12
    /// Testing without touching the mouse (with `MEUDOCK_DEBUG`): object "click" or the name of an act.
    static let debugCommand = Notification.Name("MeuDock.pet")

    let view = PetView()
    private let pet = CALayer()
    private let flip = CALayer()
    private var poses: [PetAct: CALayer] = [:]

    private var kind = PetKind.none
    private var mode = PetMode.hidden
    /// What the dock and the Mac ask for; with the window covered, `.hidden` applies.
    private var wanted = PetMode.hidden
    private var covered = false
    private var act = PetAct.sit
    private var width: CGFloat = 0
    private var x: CGFloat = -1
    private var next: DispatchWorkItem?
    private var awayUntil: Date?
    /// Reacting to a click: the pointer doesn't change what it is doing.
    private var struck = false
    private var scootedAt = Date.distantPast
    private var observer: NSObjectProtocol?
    /// The panel contour and the bar of the clip in use, so it isn't redone at every mouse pass.
    private var covering: (contour: CGPath, bar: CGRect)?

    /// Slack at the ends, so the creature doesn't go past the bar.
    private let margin: CGFloat = 22

    init() {
        view.layer?.addSublayer(pet)
        view.onCover = { [weak self] covered in
            self?.covered = covered
            self?.update()
        }
        pet.anchorPoint = CGPoint(x: 0.5, y: 1)
        pet.addSublayer(flip)
        if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil {
            observer = NotificationCenter.default.addObserver(forName: Self.debugCommand, object: nil, queue: .main) { [weak self] note in
                guard let self, let command = note.object as? String else { return }
                if command == "click" { self.strike(); return }
                guard let act = PetAct(rawValue: command), self.kind != .none else { return }
                if act == .walk { self.walk() } else { self.perform(act, lasting: 30) }
            }
        }
    }

    deinit {
        next?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// The pet is showing and can be clicked.
    private var present: Bool { kind != .none && mode != .hidden && awayUntil == nil }

    /// Where the creature is now (in the middle of a walk, the on-screen position).
    private var currentX: CGFloat { pet.presentation()?.position.x ?? x }

    /// Clickable area, in stage coordinates.
    var hitRect: CGRect {
        guard present else { return .null }
        let size = box
        return CGRect(x: currentX - size.width / 2, y: Self.height - lift - size.height, width: size.width, height: size.height)
    }

    // MARK: Under the panel

    /// What stays showing with a panel joined on top, in stage coordinates (y downward, floor at `height`):
    /// everything except the contour and the strip just below it. `contour` and `bar` come from the screen.
    static func uncovered(by contour: CGPath, bar: CGRect) -> CGPath {
        var toStage = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -bar.minX, ty: height + bar.maxY)
        let panel = contour.copy(using: &toStage) ?? contour
        let box = panel.boundingBoxOfPath
        let everything = CGPath(rect: CGRect(x: -2000, y: -2000, width: bar.width + 4000, height: 4000), transform: nil)
        guard !box.isNull else { return everything }
        // One point above the contour, so no thread is left between the two clips.
        let below = CGPath(rect: CGRect(x: box.minX, y: box.maxY - 1, width: box.width, height: underPanel), transform: nil)
        return everything.subtracting(panel).subtracting(below)
    }

    /// Clips the stage by the open panel; nil brings back the whole pet.
    func cover(_ contour: CGPath?, bar: CGRect) {
        if let contour {
            if let covering, covering.contour == contour, covering.bar == bar { return }
            covering = (contour, bar)
        } else {
            guard covering != nil else { return }
            covering = nil
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.mask = contour.map { contour in
            let mask = CAShapeLayer()
            mask.path = Self.uncovered(by: contour, bar: bar)
            return mask
        }
        CATransaction.commit()
    }

    // MARK: State

    func sync(kind: PetKind, revealed: Bool, asleep: Bool, still: Bool) {
        wanted = !revealed ? .hidden : still ? .still : asleep ? .asleep : .active
        if kind != self.kind {
            self.kind = kind
            awayUntil = nil
            build()
            apply(covered ? .hidden : wanted, waking: false)
        } else {
            update()
        }
    }

    private func update() {
        let mode = covered ? .hidden : wanted
        if mode != self.mode { apply(mode, waking: self.mode == .asleep && mode == .active) }
    }

    /// Bar length (changes with magnification and with the items).
    func resize(_ width: CGFloat) {
        guard width != self.width, width > 0 else { return }
        self.width = width
        if x < 0 { x = width * 0.7 }
        // In the middle of a walk (or leaving the scene) magnification doesn't pull it back.
        if pet.animation(forKey: "walk") == nil, awayUntil == nil, !struck { x = onBar(x) }
        place()
    }

    private func onBar(_ position: CGFloat) -> CGFloat { min(max(position, margin), max(width - margin, margin)) }

    func stop() { sync(kind: .none, revealed: false, asleep: false, still: false) }

    private func apply(_ mode: PetMode, waking: Bool) {
        self.mode = mode
        next?.cancel()
        next = nil
        struck = false
        // When stopped there is no return by animation: one that had left the scene reappears on the bar.
        if mode == .still { awayUntil = nil }
        halt()
        if awayUntil == nil, width > 0 { x = onBar(x); place() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pet.isHidden = !present
        CATransaction.commit()
        guard kind != .none else { return }
        switch mode {
        case .hidden: break
        case .still: show(.sit, animated: false)
        case .asleep: show(.sleep, animated: false)
        case .active:
            if let awayUntil { comeBack(after: max(awayUntil.timeIntervalSinceNow, 0.1)); return }
            if waking { perform(.stretch, lasting: 1.8) } else { perform(.sit, lasting: 1.5) }
        }
    }

    /// Stops wherever it is.
    private func halt() {
        if pet.animation(forKey: "walk") != nil { x = currentX }
        pet.removeAnimation(forKey: "walk")
        place()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pet.position = CGPoint(x: x, y: Self.height - lift)
        CATransaction.commit()
    }

    private func face(_ right: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flip.transform = CATransform3DMakeScale(right ? 1 : -1, 1, 1)
        CATransaction.commit()
    }

    // MARK: What to do

    private func chooseNext() {
        guard mode == .active, awayUntil == nil else { return }
        let roll = Double.random(in: 0..<1)
        switch kind {
        case .none: return
        case .cat:
            if roll < 0.45 { walk() }
            else if roll < 0.7 { perform(.sit, lasting: .random(in: 3...7)) }
            else if roll < 0.86 { perform(.groom, lasting: .random(in: 3...5)) }
            else { perform(.sleep, lasting: .random(in: 8...16)) }
        case .drone:
            if roll < 0.55 { walk() }
            else if roll < 0.75 { perform(.sit, lasting: .random(in: 2...5)) }
            else { perform(.scan, lasting: .random(in: 3...5)) }
        case .santa:
            if roll < 0.6 { walk() }
            else if roll < 0.8 { perform(.wave, lasting: 2.4) }
            else { perform(.sit, lasting: .random(in: 3...6)) }
        }
    }

    private func perform(_ act: PetAct, lasting seconds: TimeInterval) {
        halt()
        show(act, animated: true)
        schedule(after: seconds) { [weak self] in self?.chooseNext() }
    }

    private func schedule(after seconds: TimeInterval, _ work: @escaping () -> Void) {
        next?.cancel()
        let item = DispatchWorkItem(block: work)
        next = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private var speed: CGFloat {
        switch kind {
        case .drone: return 42
        case .santa: return 22
        default: return 28
        }
    }

    /// Walks to a point on the bar (random, if none is given).
    private func walk(to target: CGFloat? = nil, speed: CGFloat? = nil, then: (() -> Void)? = nil) {
        halt()
        let destination = target ?? .random(in: margin...max(width - margin, margin))
        let distance = abs(destination - x)
        guard distance > 6 else {
            if let then { then() } else { perform(.sit, lasting: 2) }
            return
        }
        face(destination > x)
        show(.walk, animated: true)
        let animation = CABasicAnimation(keyPath: "position.x")
        animation.fromValue = x
        animation.toValue = destination
        animation.duration = Double(distance / (speed ?? self.speed))
        x = destination
        place()
        add(animation, to: pet, key: "walk")
        schedule(after: animation.duration) { [weak self] in
            if let then { then() } else { self?.perform(.sit, lasting: .random(in: 0.8...2.5)) }
        }
    }

    // MARK: Pointer and click

    /// `point` in stage coordinates. With the pointer on the bar near it, the creature gets out of the way of
    /// the magnified icons; with the pointer near it from above, it turns to look.
    func pointerMoved(_ point: CGPoint) {
        guard present, mode == .active, !struck else { return }
        let here = currentX
        let offset = point.x - here
        if point.y >= Self.height, abs(offset) < 70 {
            guard Date().timeIntervalSince(scootedAt) > 1.2 else { return }
            scootedAt = Date()
            // To the side opposite the pointer; at the end of the bar, moves to the other side.
            var target = point.x + (offset > 0 ? -150 : 150)
            if target < margin { target = point.x + 150 }
            if target > width - margin { target = point.x - 150 }
            walk(to: onBar(target), speed: 170)
        } else if point.y > 0, point.y < Self.height, abs(offset) > box.width / 2, abs(offset) < 60, act == .sit {
            face(offset > 0)
        }
    }

    /// Click on the creature: the cat and Santa run off the dock and come back later; the drone falls and
    /// goes up again (in Neon Rain, it blacks out the city).
    func strike() {
        guard present, mode == .active, !struck else { return }
        struck = true
        halt()
        if kind == .drone {
            show(.sleep, animated: true)
            let fall = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            fall.values = [0, 0.7, -0.5, 0.25, 0]
            fall.duration = 0.8
            add(fall, to: flip, key: "struck")
            SceneActivity.shared.blackoutCity()
            schedule(after: 2.5) { [weak self] in
                self?.struck = false
                self?.perform(.sit, lasting: 2)
            }
            return
        }
        let hop = CAKeyframeAnimation(keyPath: "transform.translation.y")
        hop.values = [0, -14, 0]
        hop.duration = 0.35
        add(hop, to: flip, key: "struck")
        let exit: CGFloat = x > width / 2 ? width + 40 : -40
        walk(to: exit, speed: 220) { [weak self] in
            guard let self else { return }
            let seconds: TimeInterval = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil ? 6 : 30
            self.awayUntil = Date().addingTimeInterval(seconds)
            self.pet.isHidden = true
            self.comeBack(after: seconds)
        }
    }

    private func comeBack(after seconds: TimeInterval) {
        schedule(after: seconds) { [weak self] in
            guard let self, self.mode == .active else { return }
            self.awayUntil = nil
            self.struck = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.pet.isHidden = false
            CATransaction.commit()
            // Enters through the end it left by.
            let target = self.x > self.width / 2 ? self.width * 0.7 : self.width * 0.3
            self.walk(to: target)
        }
    }

    // MARK: Drawing

    private var box: CGSize {
        switch kind {
        case .santa: return CGSize(width: 30, height: 34)
        case .drone: return CGSize(width: 34, height: 22)
        default: return CGSize(width: 36, height: 26)
        }
    }

    /// Height above the floor: the drone flies; when sleeping, it lands.
    private var lift: CGFloat { kind == .drone && act != .sleep ? 14 : 0 }

    private func build() {
        halt()
        poses.values.forEach { $0.removeFromSuperlayer() }
        poses = [:]
        guard kind != .none else { pet.isHidden = true; return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pet.bounds = CGRect(origin: .zero, size: box)
        flip.bounds = pet.bounds
        flip.position = CGPoint(x: box.width / 2, y: box.height / 2)
        CATransaction.commit()
        place()
    }

    /// Shows the act's pose, building it on the spot: that way only the pose on view is animated.
    private func show(_ act: PetAct, animated: Bool) {
        self.act = act
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        poses.values.forEach { $0.removeFromSuperlayer() }
        flip.removeAnimation(forKey: "struck")
        let pose: CALayer
        switch kind {
        case .none: CATransaction.commit(); return
        case .cat: pose = cat(act, animated: animated)
        case .drone: pose = drone(act, animated: animated)
        case .santa: pose = santa(act, animated: animated)
        }
        poses = [act: pose]
        flip.addSublayer(pose)
        CATransaction.commit()
        place()
    }

    // MARK: Cat

    private func cat(_ act: PetAct, animated: Bool) -> CALayer {
        let fur: UInt32 = 0xF09A3E, dark: UInt32 = 0xB4611C, line: UInt32 = 0x4A2A14
        let pose = CALayer()
        pose.frame = CGRect(origin: .zero, size: box)

        func tail(_ a: (CGFloat, CGFloat), _ control: (CGFloat, CGFloat), _ tip: (CGFloat, CGFloat), sway: CGFloat) {
            let path = { (shift: CGFloat) -> CGPath in
                let p = CGMutablePath()
                p.move(to: CGPoint(x: a.0, y: a.1))
                p.addQuadCurve(to: CGPoint(x: tip.0 + shift, y: tip.1), control: CGPoint(x: control.0, y: control.1))
                return p
            }
            for (width, hex) in [(CGFloat(5), line), (3.4, fur)] {
                let layer = shape(path(0), stroke: hex, width: width)
                layer.lineCap = .round
                pose.addSublayer(layer)
                if animated, sway != 0 { loop(layer, "path", [path(0), path(sway), path(0)], duration: 1.6) }
            }
        }
        func leg(_ x: CGFloat, _ y: CGFloat, _ length: CGFloat, phase: Double?) {
            let layer = shape(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 4, height: length), cornerWidth: 2, cornerHeight: 2, transform: nil),
                              fill: fur, stroke: line, width: 0.8)
            layer.bounds = CGRect(x: 0, y: 0, width: 4, height: length)
            layer.anchorPoint = CGPoint(x: 0.5, y: 0)
            layer.position = CGPoint(x: x, y: y)
            pose.addSublayer(layer)
            if animated, let phase { loop(layer, "transform.rotation.z", [0.5, -0.5, 0.5], duration: 0.5, offset: phase) }
        }
        func body(_ rect: CGRect) {
            pose.addSublayer(shape(CGPath(ellipseIn: rect, transform: nil), fill: fur, stroke: line, width: 0.9))
            let stripes = CGMutablePath()
            for i in 0..<3 {
                let x = rect.minX + rect.width * (0.28 + CGFloat(i) * 0.17)
                stripes.move(to: CGPoint(x: x, y: rect.minY + 1.2))
                stripes.addLine(to: CGPoint(x: x - 1, y: rect.minY + rect.height * 0.42))
            }
            let layer = shape(stripes, stroke: dark, width: 1.6)
            layer.lineCap = .round
            pose.addSublayer(layer)
        }
        /// Head centered at `center`.
        func head(_ center: CGPoint, eyesClosed: Bool, nod: Bool = false) {
            let head = CALayer()
            head.bounds = CGRect(x: 0, y: 0, width: 14, height: 14)
            head.position = center
            let ears = CGMutablePath()
            for (a, b, c) in [((1.5, 6.0), (2.5, 0.0), (6.5, 3.5)), ((7.5, 3.5), (11.5, 0.0), (12.5, 6.0))] {
                ears.move(to: CGPoint(x: a.0, y: a.1))
                ears.addLine(to: CGPoint(x: b.0, y: b.1))
                ears.addLine(to: CGPoint(x: c.0, y: c.1))
                ears.closeSubpath()
            }
            head.addSublayer(shape(ears, fill: fur, stroke: line, width: 0.9))
            head.addSublayer(shape(CGPath(ellipseIn: CGRect(x: 0.5, y: 2, width: 13, height: 11.5), transform: nil),
                                   fill: fur, stroke: line, width: 0.9))
            let eyes = CGMutablePath()
            for x in [CGFloat(5.6), 10.2] {
                if eyesClosed {
                    eyes.move(to: CGPoint(x: x - 1.4, y: 7.4))
                    eyes.addQuadCurve(to: CGPoint(x: x + 1.4, y: 7.4), control: CGPoint(x: x, y: 8.8))
                } else {
                    eyes.addEllipse(in: CGRect(x: x - 0.9, y: 5.8, width: 1.8, height: 2.6))
                }
            }
            let eyeLayer = eyesClosed ? shape(eyes, stroke: line, width: 0.9) : shape(eyes, fill: 0x1C2B12)
            head.addSublayer(eyeLayer)
            if animated, !eyesClosed { loop(eyeLayer, "opacity", [1, 1, 0, 1], duration: 4.2, offset: 0) }
            head.addSublayer(shape(CGPath(ellipseIn: CGRect(x: 7, y: 9, width: 2.2, height: 1.6), transform: nil), fill: 0xE4607A))
            pose.addSublayer(head)
            if animated, nod {
                loop(head, "transform.translation.y", [0, 3, 0, 3, 0], duration: 1.4)
                loop(head, "transform.rotation.z", [0, 0.25, 0.1, 0.25, 0], duration: 1.4)
            }
        }

        switch act {
        case .walk:
            tail((7, 16), (0, 14), (3, 4), sway: 3)
            leg(10, 18, 8, phase: 0); leg(22, 18, 8, phase: 0.25)
            body(CGRect(x: 5, y: 11, width: 22, height: 11))
            leg(13, 18, 8, phase: 0.25); leg(25, 18, 8, phase: 0)
            head(CGPoint(x: 27, y: 10), eyesClosed: false)
            if animated { loop(pose, "transform.translation.y", [0, -1, 0], duration: 0.25) }
        case .sit, .groom, .wave, .scan:
            tail((13, 23), (1, 27), (3, 17), sway: -2)
            body(CGRect(x: 10, y: 10, width: 14, height: 16))
            leg(19, 18, 8, phase: nil); leg(23.5, 18, 8, phase: nil)
            head(CGPoint(x: 21, y: 8), eyesClosed: act == .groom, nod: act == .groom)
        case .stretch:
            // Rear up, front paws stretched out.
            tail((8, 13), (2, 8), (7, 1), sway: 2)
            leg(10, 17, 9, phase: nil); leg(13, 17, 9, phase: nil)
            let back = shape(CGPath(ellipseIn: CGRect(x: -11, y: -5.5, width: 22, height: 11), transform: nil), fill: fur, stroke: line, width: 0.9)
            back.position = CGPoint(x: 17, y: 17)
            back.setAffineTransform(CGAffineTransform(rotationAngle: 0.32))
            pose.addSublayer(back)
            pose.addSublayer(shape(CGPath(roundedRect: CGRect(x: 22, y: 22.5, width: 13, height: 3.5), cornerWidth: 1.7, cornerHeight: 1.7, transform: nil),
                                   fill: fur, stroke: line, width: 0.8))
            head(CGPoint(x: 27, y: 17), eyesClosed: true)
        case .sleep:
            body(CGRect(x: 6, y: 14, width: 24, height: 12))
            head(CGPoint(x: 26, y: 19), eyesClosed: true)
            tail((7, 22), (8, 29), (20, 24), sway: 0)
            pose.addSublayer(zzz(at: CGPoint(x: 27, y: 2), color: 0x8E93A8, animated: animated))
        }
        return pose
    }

    // MARK: Drone

    private func drone(_ act: PetAct, animated: Bool) -> CALayer {
        let pose = CALayer()
        pose.frame = CGRect(origin: .zero, size: box)
        let flying = act != .sleep

        if act == .scan {
            let beam = CGMutablePath()
            beam.addLines(between: [CGPoint(x: 15, y: 17), CGPoint(x: 19, y: 17), CGPoint(x: 28, y: 36), CGPoint(x: 6, y: 36)])
            beam.closeSubpath()
            let light = shape(beam, fill: 0x7DF4FF)
            light.opacity = 0.35
            pose.addSublayer(light)
            if animated { loop(light, "opacity", [0.1, 0.45, 0.1], duration: 1.2) }
        }

        let arms = CGMutablePath()
        arms.move(to: CGPoint(x: 4, y: 5)); arms.addLine(to: CGPoint(x: 12, y: 11))
        arms.move(to: CGPoint(x: 30, y: 5)); arms.addLine(to: CGPoint(x: 22, y: 11))
        arms.move(to: CGPoint(x: 4, y: 5)); arms.addLine(to: CGPoint(x: 4, y: 2))
        arms.move(to: CGPoint(x: 30, y: 5)); arms.addLine(to: CGPoint(x: 30, y: 2))
        // Feet, for landing.
        arms.move(to: CGPoint(x: 13, y: 16)); arms.addLine(to: CGPoint(x: 10, y: 21.5))
        arms.move(to: CGPoint(x: 21, y: 16)); arms.addLine(to: CGPoint(x: 24, y: 21.5))
        pose.addSublayer(shape(arms, stroke: 0x6D7690, width: 1.6))

        for x in [CGFloat(4), 30] {
            let rotor = CALayer()
            rotor.bounds = CGRect(x: 0, y: 0, width: 12, height: 2.4)
            rotor.position = CGPoint(x: x, y: 2)
            rotor.addSublayer(shape(CGPath(ellipseIn: rotor.bounds, transform: nil), fill: 0xAAB4CC))
            pose.addSublayer(rotor)
            if animated, flying { loop(rotor, "transform.scale.x", [1, 0.15, 1], duration: 0.14) }
        }

        pose.addSublayer(shape(CGPath(roundedRect: CGRect(x: 9, y: 8, width: 16, height: 10), cornerWidth: 5, cornerHeight: 5, transform: nil),
                               fill: 0x252B40, stroke: 0x00E5FF, width: 1))
        let eye = shape(CGPath(ellipseIn: CGRect(x: 19, y: 10.5, width: 4.5, height: 4.5), transform: nil), fill: flying ? 0xFF2E97 : 0x6A2A52)
        if flying {
            eye.shadowColor = color(0xFF2E97)
            eye.shadowOpacity = 1
            eye.shadowRadius = 4
            eye.shadowOffset = .zero
            if animated { loop(eye, "opacity", [1, 0.5, 1], duration: 1.8) }
        }
        pose.addSublayer(eye)

        if act == .sleep, !struck { pose.addSublayer(zzz(at: CGPoint(x: 24, y: -6), color: 0x7DA8C4, animated: animated)) }
        if animated, flying { loop(pose, "transform.translation.y", [0, -3, 0], duration: act == .walk ? 0.9 : 1.8) }
        return pose
    }

    // MARK: Santa Claus

    private func santa(_ act: PetAct, animated: Bool) -> CALayer {
        let red: UInt32 = 0xD8332F, white: UInt32 = 0xFFFFFF, black: UInt32 = 0x23161A, line: UInt32 = 0x5A1512
        let pose = CALayer()
        pose.frame = CGRect(origin: .zero, size: box)
        /// Sitting (sleeping), the body goes down and the legs go forward.
        let sitting = act == .sleep
        let drop: CGFloat = sitting ? 5 : 0
        let oval = { (rect: CGRect) in CGPath(ellipseIn: rect, transform: nil) }
        let rounded = { (rect: CGRect, r: CGFloat) in CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil) }

        // Sack of presents on the back.
        pose.addSublayer(shape(oval(CGRect(x: 1, y: 13 + drop, width: 13, height: 14)), fill: 0x8A5A2B, stroke: 0x4A2E14, width: 0.9))

        for (index, x) in [CGFloat(12), 18].enumerated() {
            let boot = CALayer()
            boot.bounds = CGRect(x: 0, y: 0, width: 5, height: 7)
            boot.anchorPoint = CGPoint(x: 0.5, y: 0)
            boot.position = sitting ? CGPoint(x: x + 7, y: 28) : CGPoint(x: x + 2, y: 27)
            // Light outline: the black boot vanished on a dark background.
            boot.addSublayer(shape(rounded(CGRect(x: 0, y: 0, width: 5, height: 7), 2), fill: black, stroke: 0x9A868C, width: 0.8))
            if sitting { boot.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2)) }
            pose.addSublayer(boot)
            if animated, act == .walk { loop(boot, "transform.rotation.z", [0.45, -0.45, 0.45], duration: 0.6, offset: Double(index) * 0.3) }
        }

        pose.addSublayer(shape(rounded(CGRect(x: 8, y: 16 + drop, width: 17, height: 13), 5), fill: red, stroke: line, width: 0.9))
        pose.addSublayer(shape(rounded(CGRect(x: 8, y: 22 + drop, width: 17, height: 3), 1), fill: black))
        pose.addSublayer(shape(rounded(CGRect(x: 17.5, y: 21.6 + drop, width: 4, height: 3.8), 1), stroke: 0xFFD166, width: 1.1))

        // Face, beard and hat.
        pose.addSublayer(shape(oval(CGRect(x: 12, y: 7 + drop, width: 11, height: 10)), fill: 0xF4BE9C))
        let beard = CGMutablePath()
        beard.addEllipse(in: CGRect(x: 12, y: 13 + drop, width: 13, height: 8))
        beard.addEllipse(in: CGRect(x: 14, y: 16 + drop, width: 8, height: 7))
        pose.addSublayer(shape(beard, fill: white))
        let eyes = CGMutablePath()
        for x in [CGFloat(17), 21] {
            if sitting {
                eyes.move(to: CGPoint(x: x - 1.2, y: 11.5 + drop)); eyes.addLine(to: CGPoint(x: x + 1.2, y: 11.5 + drop))
            } else {
                eyes.addEllipse(in: CGRect(x: x - 0.8, y: 10.4 + drop, width: 1.6, height: 2))
            }
        }
        pose.addSublayer(sitting ? shape(eyes, stroke: black, width: 0.9) : shape(eyes, fill: black))
        pose.addSublayer(shape(oval(CGRect(x: 18, y: 12.2 + drop, width: 3, height: 2.6)), fill: 0xE0736A))
        let hat = CGMutablePath()
        hat.move(to: CGPoint(x: 11.5, y: 9 + drop))
        hat.addQuadCurve(to: CGPoint(x: 6, y: 6 + drop), control: CGPoint(x: 13, y: -3 + drop))
        hat.addQuadCurve(to: CGPoint(x: 23.5, y: 9 + drop), control: CGPoint(x: 19, y: drop))
        hat.closeSubpath()
        pose.addSublayer(shape(hat, fill: red, stroke: line, width: 0.9))
        pose.addSublayer(shape(rounded(CGRect(x: 10.5, y: 7.2 + drop, width: 14, height: 3), 1.5), fill: white))
        pose.addSublayer(shape(oval(CGRect(x: 3.5, y: 4 + drop, width: 5, height: 5)), fill: white))

        // Arm: when waving, goes up and swings.
        let arm = CALayer()
        arm.bounds = CGRect(x: 0, y: 0, width: 5, height: 10)
        arm.anchorPoint = CGPoint(x: 0.5, y: 0.1)
        arm.position = CGPoint(x: act == .wave ? 24 : 17, y: 18 + drop)
        arm.addSublayer(shape(rounded(CGRect(x: 0, y: 0, width: 5, height: 9), 2.5), fill: red, stroke: line, width: 0.8))
        arm.addSublayer(shape(oval(CGRect(x: 0.3, y: 7.4, width: 4.4, height: 4)), fill: black))
        if act == .wave { arm.setAffineTransform(CGAffineTransform(rotationAngle: -2.5)) }
        pose.addSublayer(arm)
        if animated {
            if act == .wave { loop(arm, "transform.rotation.z", [-2.2, -2.9, -2.2], duration: 0.6) }
            if act == .walk { loop(arm, "transform.rotation.z", [0.35, -0.35, 0.35], duration: 0.6) }
            if act == .walk { loop(pose, "transform.translation.y", [0, -1.2, 0], duration: 0.3) }
        }
        if act == .stretch, animated { loop(pose, "transform.scale.y", [1, 1.1, 1], duration: 1.2) }
        if sitting { pose.addSublayer(zzz(at: CGPoint(x: 23, y: 0), color: 0xBFD0E8, animated: animated)) }
        return pose
    }

    // MARK: Parts

    /// The "Z z" of a sleeper.
    private func zzz(at origin: CGPoint, color hex: UInt32, animated: Bool) -> CALayer {
        let path = CGMutablePath()
        for (x, y, side) in [(CGFloat(0), CGFloat(6), CGFloat(3.5)), (4.5, 0, 5)] {
            path.addLines(between: [CGPoint(x: x, y: y), CGPoint(x: x + side, y: y),
                                    CGPoint(x: x, y: y + side), CGPoint(x: x + side, y: y + side)])
        }
        let layer = shape(path, stroke: hex, width: 1.3)
        layer.position = origin
        layer.lineCap = .round
        layer.lineJoin = .round
        if animated {
            loop(layer, "opacity", [0, 1, 0], duration: 2.8)
            loop(layer, "transform.translation.y", [3, -4], duration: 2.8)
        }
        return layer
    }

    private func color(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private func shape(_ path: CGPath, fill: UInt32? = nil, stroke: UInt32? = nil, width: CGFloat = 1) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path
        layer.fillColor = fill.map { color($0) }
        layer.strokeColor = stroke.map { color($0) }
        layer.lineWidth = width
        layer.contentsScale = view.window?.backingScaleFactor ?? 2
        return layer
    }

    private func loop(_ layer: CALayer, _ keyPath: String, _ values: [Any], duration: Double, offset: Double = 0) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.duration = duration
        animation.timeOffset = offset
        animation.repeatCount = .infinity
        add(animation, to: layer, key: keyPath)
    }

    /// As in the scenes: 30 frames per second are enough and spare the WindowServer.
    private func add(_ animation: CAAnimation, to layer: CALayer, key: String) {
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        layer.add(animation, forKey: key)
    }
}

/// Stage layers. The clicks belong to the dock (which asks the stage where the creature is).
final class PetView: NSView {
    var onWidth: ((CGFloat) -> Void)?
    /// The dock window became covered (app in full screen, for example) or showed up again.
    var onCover: ((Bool) -> Void)?
    private var occlusion: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    deinit {
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = nil
        guard let window else { return }
        occlusion = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            guard let window else { return }
            self?.onCover?(!window.occlusionState.contains(.visible))
        }
    }

    override func layout() {
        super.layout()
        onWidth?(bounds.width)
    }
}

/// The stage inside SwiftUI, following the dock and the Mac's activity.
struct PetLayer: View {
    let stage: PetStage
    let kind: PetKind
    let revealed: Bool
    @ObservedObject private var activity = SceneActivity.shared

    var body: some View {
        PetHost(stage: stage, kind: kind, revealed: revealed, asleep: activity.paused, still: activity.reduceMotion)
            .frame(height: PetStage.height)
            .allowsHitTesting(false)
    }
}

private struct PetHost: NSViewRepresentable {
    let stage: PetStage
    let kind: PetKind
    let revealed: Bool
    let asleep: Bool
    let still: Bool

    func makeCoordinator() -> PetStage { stage }

    func makeNSView(context: Context) -> PetView {
        stage.view.onWidth = { [weak stage] in stage?.resize($0) }
        return stage.view
    }

    func updateNSView(_ view: PetView, context: Context) {
        stage.resize(view.bounds.width)
        stage.sync(kind: kind, revealed: revealed, asleep: asleep, still: still)
    }

    /// Without the pet on the dock, the stage stops (the view is torn down).
    static func dismantleNSView(_ view: PetView, coordinator: PetStage) {
        coordinator.stop()
    }
}
