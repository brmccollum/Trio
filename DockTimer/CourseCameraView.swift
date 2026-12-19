import ARKit
import AVFoundation
import Combine
import CoreLocation
import CoreMotion
import SceneKit
import SwiftUI

private struct CourseVideoRecorderKey: EnvironmentKey {
    static let defaultValue: VideoRecorder? = nil
}

extension EnvironmentValues {
    var courseVideoRecorder: VideoRecorder? {
        get { self[CourseVideoRecorderKey.self] }
        set { self[CourseVideoRecorderKey.self] = newValue }
    }
}

struct CourseCameraView: View {
    let course: Course

    @Environment(\.dismiss) private var dismiss
    @Environment(\.courseVideoRecorder) private var recorder
    @StateObject private var location = LocationTracker()
    @State private var alignment = 0
    @State private var status = "Starting camera…"

    private var recording: AnyPublisher<Bool, Never> {
        recorder?.$isRecording.eraseToAnyPublisher() ?? Just(false).eraseToAnyPublisher()
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if ARWorldTrackingConfiguration.isSupported {
                CourseCameraScene(course: course, location: location.last, alignment: alignment,
                                  status: $status, recorder: recorder)
                    .ignoresSafeArea()
            }
            VStack {
                HStack {
                    Button("Done") { dismiss() }
                    Spacer()
                    if ARWorldTrackingConfiguration.isSupported {
                        Button("Realign") { alignment += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Approximate course").font(.headline)
                    Text("GPS and compass errors can move the marks by several metres. Use this to line up and set up the course.")
                    if ARWorldTrackingConfiguration.isSupported {
                        HStack(spacing: 14) {
                            Label("Start", systemImage: "circle.fill").foregroundStyle(.green)
                            Label("Finish", systemImage: "circle.fill").foregroundStyle(Neon.line)
                            Label("Buoys", systemImage: "circle.fill").foregroundStyle(.orange)
                            Label("Course", systemImage: "line.diagonal").foregroundStyle(.yellow)
                        }
                        Text(location.denied ? "Allow location access in Settings to place marks." : status)
                    } else {
                        Text("This device does not support the course camera. The map is available in Course.")
                    }
                }
                .font(.subheadline)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(.white)
            }
            .padding()
        }
        .onAppear {
            if ARWorldTrackingConfiguration.isSupported { location.start() }
        }
        .onDisappear { location.stop() }
        .onReceive(recording) { if $0 { dismiss() } }
    }
}

private struct CourseCameraScene: UIViewRepresentable {
    let course: Course
    let location: CLLocation?
    let alignment: Int
    @Binding var status: String
    let recorder: VideoRecorder?

    func makeCoordinator() -> Coordinator {
        Coordinator(course: course, recorder: recorder) { status = $0 }
    }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.scene = SCNScene()
        context.coordinator.open(view)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {
        context.coordinator.update(location: location, alignment: alignment)
    }

    static func dismantleUIView(_ view: ARSCNView, coordinator: Coordinator) {
        coordinator.close()
    }

    final class Coordinator: NSObject, ARSessionDelegate {
        private let course: Course
        private let recorder: VideoRecorder?
        private let status: (String) -> Void
        private weak var view: ARSCNView?
        private var location: CLLocation?
        private var alignment = 0
        private var hasCamera = false
        private var suspendedPreview = false
        private var waitingForAlignment = false
        private var displayedStatus: String?
        private let marks = SCNNode()

        init(course: Course, recorder: VideoRecorder?, status: @escaping (String) -> Void) {
            self.course = course
            self.recorder = recorder
            self.status = status
        }

        func open(_ view: ARSCNView) {
            self.view = view
            view.scene.rootNode.addChildNode(marks)
            view.session.delegate = self
            view.session.delegateQueue = .main

            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                begin()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted { self?.begin() } else { self?.showPermissionMessage() }
                    }
                }
            default:
                showPermissionMessage()
            }
        }

        private func begin() {
            guard view != nil else { return }
            if let recorder {
                guard !recorder.isRecording else { return }
                suspendedPreview = true
                recorder.stopPreview { [weak self] in self?.startSession() }
            } else {
                startSession()
            }
        }

        private func startSession() {
            guard view != nil, recorder?.isRecording != true else { return }
            hasCamera = true
            realign()
        }

        func close() {
            view?.session.pause()
            view?.session.delegate = nil
            view = nil
            if suspendedPreview { recorder?.startPreview() }
        }

        func update(location: CLLocation?, alignment: Int) {
            self.location = location
            guard self.alignment != alignment else { return }
            self.alignment = alignment
            if hasCamera { realign() }
        }

        private func realign() {
            guard let session = view?.session else { return }
            hideMarks()
            waitingForAlignment = true
            let config = ARWorldTrackingConfiguration()
            config.worldAlignment = .gravityAndHeading
            session.run(config, options: [.resetTracking, .removeExistingAnchors])
            report("Hold still and point toward the course.")
        }

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            guard let view, waitingForAlignment else { return }
            guard case .normal = frame.camera.trackingState else { return }
            guard let location, CLLocationCoordinate2DIsValid(location.coordinate),
                  location.horizontalAccuracy >= 0, abs(location.timestamp.timeIntervalSinceNow) <= 15 else {
                report("Waiting for a GPS position. Try an open spot.")
                return
            }

            let origin = Course.Mark(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            let camera = frame.camera.transform.columns.3
            // Estimate water level at 1.5 m below the phone when the course is aligned.
            marks.position = SCNVector3(camera.x, camera.y - 1.5, camera.z)
            view.pointOfView?.camera?.zFar = 10_000
            view.pointOfView?.camera?.automaticallyAdjustsZRange = false
            addLine(from: course.startA, to: course.startB, origin: origin, color: .systemGreen)
            addLine(from: course.finishA, to: course.finishB, origin: origin, color: UIColor(Neon.line))
            for (index, buoy) in course.buoys.enumerated() {
                let point = position(of: buoy, from: origin)
                addMark(at: point, color: .systemOrange)
                // A pole over each buoy, so it stands out from the dotted line at a distance.
                let size = scale(at: point)
                let pole = coloredNode(SCNCylinder(radius: 0.06 * size, height: 2.4 * size), color: .systemOrange)
                pole.position = SCNVector3(point.x, Float(1.2 * size), point.z)
                marks.addChildNode(pole)
                addLabel(buoy.name ?? "Buoy \(index + 1)", at: point)
            }
            for leg in course.legs {
                addDashes(from: position(of: leg.from, from: origin), to: position(of: leg.to, from: origin),
                          color: .systemYellow)
            }
            waitingForAlignment = false
            report(String(format: "GPS at alignment ±%.0f m. Tap Realign after moving to a new spot.",
                          location.horizontalAccuracy))
        }

        func sessionWasInterrupted(_ session: ARSession) {
            hideMarks()
            waitingForAlignment = false
            report("Camera interrupted.")
        }

        func sessionInterruptionEnded(_ session: ARSession) {
            if recorder?.isRecording != true { realign() }
        }

        func session(_ session: ARSession, didFailWithError error: Error) {
            hideMarks()
            waitingForAlignment = false
            report("Camera unavailable. Tap Realign to try again.")
        }

        private func showPermissionMessage() {
            report("Allow camera access in Settings to see the course over the water.")
        }

        private func report(_ message: String) {
            guard displayedStatus != message else { return }
            displayedStatus = message
            DispatchQueue.main.async { [weak self] in
                guard let self, self.view != nil else { return }
                self.status(message)
            }
        }

        private func hideMarks() {
            marks.childNodes.forEach { $0.removeFromParentNode() }
        }

        private func position(of mark: Course.Mark, from origin: Course.Mark) -> SCNVector3 {
            let offset = CourseMath.local(mark, from: origin)
            // ARKit's gravity-and-heading axes point east (+x), up (+y), and south (+z).
            return SCNVector3(Float(offset.x), 0, Float(-offset.y))
        }

        private func addLine(from a: Course.Mark?, to b: Course.Mark?, origin: Course.Mark, color: UIColor) {
            let first = a.map { position(of: $0, from: origin) }
            let second = b.map { position(of: $0, from: origin) }
            if let first { addMark(at: first, color: color) }
            if let second { addMark(at: second, color: color) }
            guard let first, let second else { return }

            let dx = second.x - first.x
            let dz = second.z - first.z
            let length = hypot(dx, dz)
            guard length > 0.01 else { return }
            let midpoint = SCNVector3((first.x + second.x) / 2, 0, (first.z + second.z) / 2)
            let thickness = 0.12 * scale(at: midpoint)
            let line = SCNBox(width: CGFloat(length), height: thickness, length: thickness, chamferRadius: 0)
            let node = coloredNode(line, color: color)
            node.position = midpoint
            node.position.y = Float(thickness / 2)
            node.eulerAngles.y = -atan2(dz, dx)
            marks.addChildNode(node)
        }

        /// A dotted line along the water from one buoy to the next. Each dash is sized for its own
        /// distance from the phone, so the far end of a leg is still visible.
        private func addDashes(from first: SCNVector3, to second: SCNVector3, color: UIColor) {
            let dx = second.x - first.x, dz = second.z - first.z
            let length = hypot(dx, dz)
            guard length > 1 else { return }
            // Dash and gap of equal length; at most 60 dashes a leg.
            let step = max(8, length / 60)
            let dash = step / 2
            let turn = -atan2(dz, dx)
            var along: Float = step / 2
            while along < length - dash / 2 {
                let t = along / length
                let point = SCNVector3(first.x + dx * t, 0, first.z + dz * t)
                // Tall rather than wide: from a boat the water is seen almost edge on, so height is what shows.
                let thickness = 0.4 * scale(at: point)
                let node = coloredNode(SCNBox(width: CGFloat(dash), height: thickness, length: thickness / 3, chamferRadius: 0),
                                       color: color)
                node.position = SCNVector3(point.x, Float(thickness / 2), point.z)
                node.eulerAngles.y = turn
                marks.addChildNode(node)
                along += step
            }
        }

        /// The buoy's name floating above it, always facing the phone.
        private func addLabel(_ text: String, at point: SCNVector3) {
            let size = scale(at: point)
            let shape = SCNText(string: text, extrusionDepth: 0)
            shape.font = .systemFont(ofSize: 10, weight: .heavy)
            shape.flatness = 0.3
            let node = coloredNode(shape, color: .white)
            // Centre the text on its own origin, then make it about 1.5 m tall up to 65 m away and grow with distance.
            let (low, high) = node.boundingBox
            node.pivot = SCNMatrix4MakeTranslation((low.x + high.x) / 2, low.y, 0)
            let factor = Float(0.22 * size)
            node.scale = SCNVector3(factor, factor, factor)
            node.position = SCNVector3(point.x, Float(2.5 * size), point.z)
            node.constraints = [SCNBillboardConstraint()]
            marks.addChildNode(node)
        }

        private func addMark(at point: SCNVector3, color: UIColor) {
            let size = scale(at: point)
            let marker = coloredNode(SCNPyramid(width: 0.45 * size, height: 0.8 * size, length: 0.45 * size),
                                     color: color)
            marker.position = point
            marker.position.y = Float(0.4 * size)
            marks.addChildNode(marker)
        }

        // Grow distant marks enough to see them from the opposite end of the course.
        private func scale(at point: SCNVector3) -> CGFloat {
            max(1, CGFloat(hypot(point.x, point.z)) / 65)
        }

        private func coloredNode(_ geometry: SCNGeometry, color: UIColor) -> SCNNode {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = color
            geometry.materials = [material]
            return SCNNode(geometry: geometry)
        }
    }
}

// MARK: - The course over the timer's own camera

/// Which way the phone is pointing, from the motion sensors and compass.
@MainActor
final class CourseSight: ObservableObject {
    /// Rows are the phone's own axes (right, top, out of the screen) written in north, west, up.
    @Published private(set) var rotation: CMRotationMatrix?
    private let motion = CMMotionManager()

    func start() {
        #if targetEnvironment(simulator)
        rotation = Self.pretend(OrientationLock.facing)
        #else
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 20
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        let frame: CMAttitudeReferenceFrame = frames.contains(.xTrueNorthZVertical) ? .xTrueNorthZVertical
            : .xMagneticNorthZVertical
        motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] update, _ in
            guard let update else { return }
            self?.rotation = update.attitude.rotationMatrix
        }
        #endif
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        rotation = nil
    }

    #if targetEnvironment(simulator)
    /// No sensors in the simulator: the phone held level, its camera facing -sightBearing degrees, with the
    /// screen turned the given way.
    static func pretend(_ facing: UIInterfaceOrientation) -> CMRotationMatrix {
        let bearing = UserDefaults.standard.double(forKey: "sightBearing") * .pi / 180
        let forward = (cos(bearing), -sin(bearing)), right = (-sin(bearing), -cos(bearing))
        switch facing {
        case .landscapeRight:
            return CMRotationMatrix(m11: 0, m12: 0, m13: 1, m21: -right.0, m22: -right.1, m23: 0,
                                    m31: -forward.0, m32: -forward.1, m33: 0)
        case .landscapeLeft:
            return CMRotationMatrix(m11: 0, m12: 0, m13: -1, m21: right.0, m22: right.1, m23: 0,
                                    m31: -forward.0, m32: -forward.1, m33: 0)
        default:
            return CMRotationMatrix(m11: right.0, m12: right.1, m13: 0, m21: 0, m22: 0, m23: 1,
                                    m31: -forward.0, m32: -forward.1, m33: 0)
        }
    }
    #endif
}

/// The buoys, their names and the dotted course lines drawn over the timer's camera picture, placed by
/// GPS and compass. A guide to where things are, a few metres off; never something to judge by.
/// Where things on the water land on the screen, and back again: from where the phone is (GPS), which way
/// it points (the rotation: rows are the phone's right, top and out-of-screen axes in north, west, up) and
/// how wide the camera sees.
struct SightProjector {
    let rect: CGRect
    let focal: Double
    let rotation: CMRotationMatrix
    let facing: UIInterfaceOrientation
    let me: Course.Mark
    let eyeHeight: Double

    /// A spot `up` metres above the water at `mark`, on the screen; nil when it is behind the phone.
    func spot(_ mark: Course.Mark, up: Double = 0) -> (point: CGPoint, side: Double)? {
        let flat = CourseMath.local(mark, from: me)
        // North, west, up from the phone.
        let n = flat.y, w = -flat.x, u = up - eyeHeight
        let x = rotation.m11 * n + rotation.m12 * w + rotation.m13 * u
        let y = rotation.m21 * n + rotation.m22 * w + rotation.m23 * u
        let depth = -(rotation.m31 * n + rotation.m32 * w + rotation.m33 * u)
        // Across and up the screen as it is turned now.
        let across: Double, rise: Double
        switch facing {
        case .landscapeRight: across = -y; rise = x
        case .landscapeLeft: across = y; rise = -x
        default: across = x; rise = y
        }
        guard depth > 1 else { return nil }
        return (CGPoint(x: rect.midX + focal * across / depth, y: rect.midY - focal * rise / depth), across)
    }

    /// The reverse: the spot on the water under this point of the screen. A point at or above the horizon
    /// gives the spot `farthest` metres away in that direction.
    func water(at point: CGPoint, farthest: Double = 600) -> Course.Mark? {
        let across = Double(point.x - rect.midX) / focal, rise = Double(rect.midY - point.y) / focal
        let x: Double, y: Double
        switch facing {
        case .landscapeRight: x = rise; y = -across
        case .landscapeLeft: x = -rise; y = across
        default: x = across; y = rise
        }
        // The ray through that point, in north, west, up (the rotation turned back; depth is -z).
        let z = -1.0
        let n = rotation.m11 * x + rotation.m21 * y + rotation.m31 * z
        let w = rotation.m12 * x + rotation.m22 * y + rotation.m32 * z
        let u = rotation.m13 * x + rotation.m23 * y + rotation.m33 * z
        let flat = (n * n + w * w).squareRoot()
        guard flat > 1e-6 else { return nil }
        var reach = farthest
        if u < 0 { reach = min(farthest, eyeHeight / -u * flat) }
        return CourseMath.mark(east: -w / flat * reach, north: n / flat * reach, from: me)
    }
}

struct CourseOnCamera: View {
    let course: Course
    /// Labs guide line: called with the new far end when its dot is dragged. Nil: the dot is not shown.
    var onMoveLine: ((Course.Mark) -> Void)? = nil
    /// The far end while the dot is being dragged (saved when the finger lifts).
    @State private var dragging: Course.Mark?
    @State private var dragPoint: CGPoint?
    let videoSize: CGSize
    /// Degrees seen along the long side of the picture; 0 when unknown.
    let fieldOfView: Double
    /// Room taken by the controls at the top and bottom, where labels should not go.
    let top: CGFloat
    let bottom: CGFloat
    @StateObject private var sight = CourseSight()
    @StateObject private var location = LocationTracker()

    /// How far the phone is above the water, metres (a guess: standing on a dock or in a launch).
    private static let eyeHeight = 2.0

    var body: some View {
        GeometryReader { geo in
            let rect = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: geo.size))
            let facing = OrientationLock.facing
            ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                #if targetEnvironment(simulator)
                let turned: CMRotationMatrix? = sight.rotation == nil ? nil : CourseSight.pretend(facing)
                #else
                let turned = sight.rotation
                #endif
                guard let here = location.last, let rotation = turned else {
                    note(location.denied ? "Course: location is off for Dock Timer"
                         : location.last == nil ? "Course: waiting for GPS" : "Course: waiting for the compass",
                         at: CGPoint(x: rect.midX, y: rect.minY + top + 44), in: &context)
                    return
                }
                let me = Course.Mark(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude)
                let degrees = fieldOfView > 20 && fieldOfView < 130 ? fieldOfView : 70
                let focal = Double(max(rect.width, rect.height)) / 2 / tan(degrees * .pi / 360)

                let projector = SightProjector(rect: rect, focal: focal, rotation: rotation, facing: facing,
                                               me: me, eyeHeight: Self.eyeHeight)
                func spot(_ mark: Course.Mark, up: Double = 0) -> (point: CGPoint, side: Double)? {
                    projector.spot(mark, up: up)
                }

                func line(_ a: Course.Mark, _ b: Course.Mark, color: Color, dashed: Bool) {
                    let length = a.location.distance(from: b.location)
                    guard length > 1 else { return }
                    let pieces = min(120, max(2, Int(length / 5)))
                    var path = Path()
                    for index in 0..<pieces where !dashed || index % 2 == 0 {
                        let t0 = Double(index) / Double(pieces), t1 = Double(index + 1) / Double(pieces)
                        func along(_ t: Double) -> Course.Mark {
                            Course.Mark(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                        longitude: a.longitude + (b.longitude - a.longitude) * t)
                        }
                        guard let p = spot(along(t0)), let q = spot(along(t1)),
                              rect.insetBy(dx: -400, dy: -400).contains(p.point),
                              rect.insetBy(dx: -400, dy: -400).contains(q.point) else { continue }
                        path.move(to: p.point)
                        path.addLine(to: q.point)
                    }
                    context.stroke(path, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                }

                context.clip(to: Path(rect))
                for leg in course.legs { line(leg.from, leg.to, color: .yellow, dashed: true) }
                if let a = course.startA, let b = course.startB { line(a, b, color: .green, dashed: false) }
                if let a = course.finishA, let b = course.finishB { line(a, b, color: Neon.line, dashed: false) }
                // The guide line: from the marked spot to wherever its far end was dragged.
                if let a = course.lineA, let b = dragging ?? course.lineB {
                    line(a, b, color: .cyan, dashed: false)
                    if let end = spot(b), rect.contains(end.point) {
                        let metres = a.location.distance(from: b.location)
                        let y = min(max(end.point.y - 34, rect.minY + top + 14), rect.maxY - bottom - 14)
                        note(String(format: "Line  %.0f m", metres), at: CGPoint(x: end.point.x, y: y), in: &context,
                             color: .cyan)
                    }
                }

                var leftRow = 0, rightRow = 0
                for (index, buoy) in course.buoys.enumerated() {
                    let metres = here.distance(from: buoy.location)
                    let name = buoy.name ?? "Buoy \(index + 1)"
                    let label = metres >= 1000 ? String(format: "%@  %.2f km", name, metres / 1000)
                                               : String(format: "%@  %.0f m", name, metres)
                    // A pole tall enough to see from far off.
                    let pole = max(2.5, metres / 20)
                    if let base = spot(buoy), let tip = spot(buoy, up: pole),
                       base.point.x > rect.minX + 6, base.point.x < rect.maxX - 6 {
                        var path = Path()
                        path.move(to: base.point)
                        path.addLine(to: tip.point)
                        context.stroke(path, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        context.fill(Path(ellipseIn: CGRect(x: tip.point.x - 7, y: tip.point.y - 7, width: 14, height: 14)),
                                     with: .color(.orange))
                        let y = min(max(tip.point.y - 20, rect.minY + top + 14), rect.maxY - bottom - 14)
                        note(label, at: CGPoint(x: tip.point.x, y: y), in: &context)
                    } else {
                        // Out of the picture: say which way to turn.
                        let flat = CourseMath.local(buoy, from: me)
                        let n = flat.y, w = -flat.x
                        let x = rotation.m11 * n + rotation.m12 * w, y = rotation.m21 * n + rotation.m22 * w
                        let across: Double
                        switch facing {
                        case .landscapeRight: across = -y
                        case .landscapeLeft: across = y
                        default: across = x
                        }
                        let left = across < 0
                        let row = left ? leftRow : rightRow
                        if left { leftRow += 1 } else { rightRow += 1 }
                        let text = left ? "◀ " + label : label + " ▶"
                        let resolved = context.resolve(Text(text).font(.caption.weight(.bold)))
                        let width = resolved.measure(in: CGSize(width: 400, height: 40)).width
                        let x0 = left ? rect.minX + 10 + width / 2 + 8 : rect.maxX - 10 - width / 2 - 8
                        note(text, at: CGPoint(x: x0, y: rect.minY + top + 44 + CGFloat(row) * 30), in: &context,
                             color: .orange)
                    }
                }
            }
            .allowsHitTesting(false)
            lineDot(rect: rect, facing: facing)
            }
            .coordinateSpace(name: "sight")
        }
        .onAppear {
            location.start()
            sight.start()
        }
        .onDisappear {
            location.stop()
            sight.stop()
        }
    }

    private func projector(rect: CGRect, facing: UIInterfaceOrientation) -> SightProjector? {
        #if targetEnvironment(simulator)
        let turned: CMRotationMatrix? = sight.rotation == nil ? nil : CourseSight.pretend(facing)
        #else
        let turned = sight.rotation
        #endif
        guard let here = location.last, let rotation = turned else { return nil }
        let degrees = fieldOfView > 20 && fieldOfView < 130 ? fieldOfView : 70
        return SightProjector(rect: rect, focal: Double(max(rect.width, rect.height)) / 2 / tan(degrees * .pi / 360),
                              rotation: rotation, facing: facing,
                              me: Course.Mark(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude),
                              eyeHeight: Self.eyeHeight)
    }

    /// The dot at the guide line's far end: drag it and the end follows the finger across the water.
    /// When the end is not in the picture (or not set yet) the dot waits in the middle.
    @ViewBuilder
    private func lineDot(rect: CGRect, facing: UIInterfaceOrientation) -> some View {
        if course.lineA != nil, let onMoveLine, let projector = projector(rect: rect, facing: facing) {
            // Where the dot can be reached: clear of the header above and the tap pad below.
            let safe = CGRect(x: rect.minX + 22, y: rect.minY + top + 22,
                              width: max(1, rect.width - 44), height: max(1, rect.height - top - bottom - 24))
            let shown = (dragging ?? course.lineB).flatMap { projector.spot($0)?.point }.flatMap { safe.contains($0) ? $0 : nil }
            let waiting = shown == nil && dragPoint == nil
            let at = dragPoint ?? shown ?? CGPoint(x: safe.midX, y: safe.midY + safe.height * 0.15)
            ZStack {
                Circle().fill(Color.cyan.opacity(waiting ? 0.55 : 0.9))
                Circle().stroke(Color.black.opacity(0.6), lineWidth: 2)
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.footnote.weight(.bold)).foregroundColor(.black)
            }
            .frame(width: 44, height: 44)
            .overlay(alignment: .bottom) {
                if waiting {
                    Text("Drag to set the line's end")
                        .font(.caption.weight(.bold)).foregroundColor(.cyan)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .fixedSize()
                        .offset(y: 30)
                }
            }
            .contentShape(Circle().inset(by: -10))
            .position(at)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("sight"))
                    .onChanged { value in
                        dragPoint = value.location
                        if let mark = projector.water(at: value.location) { dragging = mark }
                    }
                    .onEnded { _ in
                        if let mark = dragging { onMoveLine(mark) }
                        dragging = nil
                        dragPoint = nil
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Line end")
            .accessibilityIdentifier("lineDot")
        }
    }

    private func note(_ text: String, at point: CGPoint, in context: inout GraphicsContext, color: Color = .white) {
        let resolved = context.resolve(Text(text).font(.caption.weight(.bold)).foregroundColor(color))
        let size = resolved.measure(in: CGSize(width: 400, height: 40))
        let box = CGRect(x: point.x - size.width / 2 - 8, y: point.y - size.height / 2 - 4,
                         width: size.width + 16, height: size.height + 8)
        context.fill(Path(roundedRect: box, cornerRadius: 9), with: .color(.black.opacity(0.6)))
        context.draw(resolved, at: point)
    }
}
