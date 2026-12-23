import AVFoundation
import SparkCore
import SparkMobile
import SwiftUI

/// Reads a pairing code with the camera, from the clipboard, or by hand.
struct AddServiceView: View {
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var manual = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    camera
                    VStack(alignment: .leading, spacing: 8) {
                        Text("不能扫码时").font(.headline).accessibilityAddTraits(.isHeader)
                        Text("在电脑上点「复制配对信息」，传到这台设备后粘贴。").foregroundStyle(Color.tone(.muted))
                        PasteButton(payloadType: String.self) { texts in
                            Task { @MainActor in if let text = texts.first { read(text) } }
                        }
                        .frame(minHeight: 44)
                    }
                    Button("手动填写地址和配对码") { manual = true }.buttonStyle(RoomyButton())
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(21)
                .frame(maxWidth: .infinity)
            }
            .background(Color.tone(.paper))
            .navigationTitle("连接服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            // The system camera can open a link while this page is up. Only one page can show at a time.
            .onChange(of: session.pairing != nil) { if session.pairing != nil { dismiss() } }
            .navigationDestination(isPresented: $manual) {
                ManualEntryView { service, address, code in
                    dismiss()
                    session.open(service: service, address: address, code: code)
                }
            }
        }
    }

    @ViewBuilder private var camera: some View {
        switch access {
        case .authorized:
            if AVCaptureDevice.default(for: .video) == nil {
                Note(text: "这台设备没有可用的相机，请用下面的方法。")
            } else {
                ScannerView(found: read)
                    .frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("相机画面，请对准电脑上的配对二维码")
                Text("对准电脑上的二维码。").foregroundStyle(Color.tone(.muted))
            }
        case .notDetermined:
            VStack(alignment: .leading, spacing: 12) {
                Text("扫码需要使用相机。画面只在这台设备上识别，不会保存。").foregroundStyle(Color.tone(.muted))
                Button("打开相机") {
                    Task {
                        _ = await AVCaptureDevice.requestAccess(for: .video)
                        access = AVCaptureDevice.authorizationStatus(for: .video)
                    }
                }
                .buttonStyle(PrimaryButton())
            }
        default:
            Note(text: "Spark 没有相机权限。可以在系统设置里允许，或用下面的方法。",
                 action: ("打开系统设置", { openURL(URL(string: UIApplication.openSettingsURLString)!) }))
        }
    }

    private func read(_ text: String) {
        dismiss()
        session.open(text)
    }
}

private struct ManualEntryView: View {
    let done: (ServiceMode, String, String) -> Void
    @State private var service = ServiceMode.cloud
    @State private var address = ""
    @State private var code = ""

    var body: some View {
        Form {
            Section {
                Picker("服务", selection: $service) {
                    Text("Spark Cloud").tag(ServiceMode.cloud)
                    Text("Spark Team").tag(ServiceMode.team)
                }
                TextField("https://…", text: $address)
                    .keyboardType(.URL).textContentType(.URL)
                    .accessibilityLabel("服务地址")
                TextField("配对码", text: $code).font(.body.monospaced())
                    // A Chinese keyboard would take the letters for pinyin.
                    .keyboardType(.asciiCapable)
            } footer: {
                FormWords("只适用于有公开证书的服务。电脑上的 Spark Team 使用自己的证书，手动填写时无法核对，请扫码或粘贴配对信息。")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .listRowBackground(Color.tone(.soft))
            Button("继续") { done(service, address, code) }
                .disabled(address.isEmpty || code.isEmpty)
                .listRowBackground(Color.tone(.soft))
        }
        .scrollContentBackground(.hidden)
        .background(Color.tone(.paper))
        .navigationTitle("手动填写")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The camera picture, stopped as soon as it has read one code.
private struct ScannerView: UIViewRepresentable {
    let found: (String) -> Void

    func makeUIView(context: Context) -> CameraView { CameraView(found: found) }
    func updateUIView(_ view: CameraView, context: Context) {}
    static func dismantleUIView(_ view: CameraView, coordinator: ()) { view.stop() }

    final class CameraView: UIView, AVCaptureMetadataOutputObjectsDelegate {
        private let camera = Camera()
        private var found: ((String) -> Void)?
        private var rotation: AVCaptureDevice.RotationCoordinator?

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        init(found: @escaping (String) -> Void) {
            self.found = found
            super.init(frame: .zero)
            backgroundColor = .black
            preview.videoGravity = .resizeAspectFill
            guard let device = AVCaptureDevice.default(for: .video), camera.prepare(device, delegate: self) else { return }
            preview.session = camera.session
            rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
            camera.start()
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The angle changes together with the size of the view, on rotation and on folding.
            if let angle = rotation?.videoRotationAngleForHorizonLevelPreview, preview.connection?.isVideoRotationAngleSupported(angle) == true {
                preview.connection?.videoRotationAngle = angle
            }
        }

        func stop() { camera.stop() }

        nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                                        from connection: AVCaptureConnection) {
            let text = objects.lazy.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }.first
            // The delegate queue is the main queue.
            MainActor.assumeIsolated {
                guard let text, let found else { return }
                self.found = nil
                stop()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                found(text)
            }
        }
    }

    /// Starting and stopping block, so they run away from the main thread.
    private nonisolated final class Camera: @unchecked Sendable {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "camera")

        func prepare(_ device: AVCaptureDevice, delegate: any AVCaptureMetadataOutputObjectsDelegate) -> Bool {
            let output = AVCaptureMetadataOutput()
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input), session.canAddOutput(output)
            else { return false }
            session.addInput(input)
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
            output.setMetadataObjectsDelegate(delegate, queue: .main)
            output.metadataObjectTypes = [.qr]
            return true
        }

        func start() { queue.async { self.session.startRunning() } }
        func stop() { queue.async { self.session.stopRunning() } }
    }
}
