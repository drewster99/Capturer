import AVFoundation
import SwiftUI
import UIKit

/// SwiftUI camera preview backed by `AVCaptureVideoPreviewLayer`.
///
/// Attaches the preview layer directly to the `CaptureBody`'s session and
/// drives the layer connection's `videoRotationAngle` from
/// `AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelPreview`,
/// so the rendered preview is always upright regardless of physical
/// device orientation — including iPad rotations.
///
/// The package's only preview view (5.0.0 removed `PixelBufferView` and
/// `CoreImagePixelBufferView`, which no app constructed). A preview that must be
/// processed frame by frame draws `PreviewOutput`'s pixel buffers itself.
public struct CapturePreviewView: UIViewRepresentable {
    public let captureBody: CaptureBody
    public var videoGravity: AVLayerVideoGravity
    /// Told whether the layer is showing live video from its session
    /// (`AVCaptureVideoPreviewLayer.isPreviewing`): once with the layer's state as the view is
    /// made, then at every change, in order, on the main actor. A stopped or interrupted session,
    /// and a started one whose first frame the layer has not drawn yet, are `false`; a host that
    /// covers the preview while its session restarts lifts its cover on `true`.
    public var onPreviewingChange: (@MainActor (Bool) -> Void)?

    public init(
        captureBody: CaptureBody,
        videoGravity: AVLayerVideoGravity = .resizeAspectFill,
        onPreviewingChange: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.captureBody = captureBody
        self.videoGravity = videoGravity
        self.onPreviewingChange = onPreviewingChange
    }

    public func makeUIView(context: Context) -> _CapturePreviewUIView {
        let view = _CapturePreviewUIView()
        view.previewLayer.session = captureBody.session
        view.previewLayer.videoGravity = videoGravity
        context.coordinator.onPreviewingChange = onPreviewingChange
        context.coordinator.attach(view: view, session: captureBody.session)
        return view
    }

    public func updateUIView(_ uiView: _CapturePreviewUIView, context: Context) {
        if uiView.previewLayer.videoGravity != videoGravity {
            uiView.previewLayer.videoGravity = videoGravity
        }
        // The host's closure may have been made again with the view's new state.
        context.coordinator.onPreviewingChange = onPreviewingChange
    }

    public static func dismantleUIView(_ uiView: _CapturePreviewUIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    public final class Coordinator: Sendable {
        private weak var view: _CapturePreviewUIView?
        private var session: AVCaptureSession?
        private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
        private var rotationObservation: NSKeyValueObservation?
        private var inputsObservation: NSKeyValueObservation?
        private var previewingObservation: NSKeyValueObservation?
        /// What the host was last told; nil until it has been told anything.
        private var reportedPreviewing: Bool?
        var onPreviewingChange: (@MainActor (Bool) -> Void)?

        /// Identifies the current attachment, so a device lookup still in flight when the
        /// view is detached (or re-attached) is discarded rather than wiring a stale
        /// device to whatever layer happens to be current by the time it lands.
        private var wiringGeneration: UInt64 = 0

        func attach(view: _CapturePreviewUIView, session: AVCaptureSession) {
            self.view = view
            self.session = session
            wiringGeneration &+= 1
            reportedPreviewing = nil
            reportPreviewing()
            // The layer changes the property on a thread of its own choosing. `DispatchQueue.main`
            // rather than a Task: it keeps the reports in the order the changes happened, and the
            // value is read on arrival, so a host is never told a state the layer has left.
            previewingObservation = view.previewLayer.observe(\.isPreviewing, options: []) { [weak self] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.reportPreviewing() }
                }
            }
            wireRotationIfPossible()
            inputsObservation = session.observe(
                \.inputs,
                options: [.new]
            ) { [weak self] _, _ in
                Task { @MainActor in
                    self?.wireRotationIfPossible()
                }
            }
        }

        func detach() {
            wiringGeneration &+= 1
            rotationObservation?.invalidate()
            rotationObservation = nil
            inputsObservation?.invalidate()
            inputsObservation = nil
            previewingObservation?.invalidate()
            previewingObservation = nil
            rotationCoordinator = nil
            session = nil
            view = nil
        }

        /// Tells the host the layer's state where it differs from what it was last told.
        private func reportPreviewing() {
            guard let view else { return }
            let isPreviewing = view.previewLayer.isPreviewing
            guard isPreviewing != reportedPreviewing else { return }
            reportedPreviewing = isPreviewing
            onPreviewingChange?(isPreviewing)
        }

        private func wireRotationIfPossible() {
            guard rotationCoordinator == nil,
                  view != nil,
                  let session
            else { return }

            let boxedSession = UncheckedSendable(session)
            let generation = wiringGeneration

            // `AVCaptureSession.inputs` acquires the session's lock, and a background
            // reconfiguration holds that lock for the whole of its
            // beginConfiguration/commitConfiguration block. Resolving the device off the
            // main actor keeps the main thread out of that lock entirely, so the UI never
            // stalls for the length of a reconfiguration and can never be the main-queue
            // half of a deadlock with a thread that is configuring the session.
            Task.detached { [weak self] in
                let device = Self.firstVideoDevice(in: boxedSession)
                await self?.finishWiring(with: device, generation: generation)
            }
        }

        private nonisolated static func firstVideoDevice(
            in session: UncheckedSendable<AVCaptureSession>
        ) -> UncheckedSendable<AVCaptureDevice?> {
            UncheckedSendable(
                session.wrapped.inputs
                    .compactMap { ($0 as? AVCaptureDeviceInput)?.device }
                    .first
            )
        }

        private func finishWiring(
            with device: UncheckedSendable<AVCaptureDevice?>,
            generation: UInt64
        ) {
            guard generation == wiringGeneration,
                  rotationCoordinator == nil,
                  let device = device.wrapped,
                  let view
            else { return }

            let layer = view.previewLayer
            let coordinator = AVCaptureDevice.RotationCoordinator(
                device: device,
                previewLayer: layer
            )
            rotationCoordinator = coordinator
            Self.apply(
                angle: coordinator.videoRotationAngleForHorizonLevelPreview,
                on: layer
            )
            rotationObservation = coordinator.observe(
                \.videoRotationAngleForHorizonLevelPreview,
                options: [.new]
            ) { [weak self] _, change in
                guard let newAngle = change.newValue else { return }
                Task { @MainActor in
                    guard let layer = self?.view?.previewLayer else { return }
                    Self.apply(angle: newAngle, on: layer)
                }
            }
        }

        private static func apply(angle: CGFloat, on layer: AVCaptureVideoPreviewLayer) {
            guard let connection = layer.connection,
                  connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
        }
    }
}

public final class _CapturePreviewUIView: UIView {
    public override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    /// The backing `AVCaptureVideoPreviewLayer`.
    ///
    /// Force-cast is safe: `layerClass` above guarantees the type at runtime.
    public var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }
}
