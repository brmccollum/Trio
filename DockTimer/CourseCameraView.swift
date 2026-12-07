import ARKit
import AVFoundation
import Combine
import CoreLocation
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
