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
    /// Told the angle the layer shows the sensor's picture at
    /// (`AVCaptureConnection.videoRotationAngle` of the layer's connection, degrees clockwise from
    /// the sensor's native orientation) each time this view sets it: once when the camera is first
    /// known, then whenever the device turns, on the main actor. Never told an angle the
    /// connection refused. For a host that draws over the preview what it found in a video
    /// buffer, which must know how the preview lies (`PreviewOutput.connectionVideoRotationAngle`).
    public var onVideoRotationAngleChange: (@MainActor (CGFloat) -> Void)?

    public init(
        captureBody: CaptureBody,
        videoGravity: AVLayerVideoGravity = .resizeAspectFill,
        onPreviewingChange: (@MainActor (Bool) -> Void)? = nil,
        onVideoRotationAngleChange: (@MainActor (CGFloat) -> Void)? = nil
    ) {
        self.captureBody = captureBody
        self.videoGravity = videoGravity
        self.onPreviewingChange = onPreviewingChange
        self.onVideoRotationAngleChange = onVideoRotationAngleChange
    }

    public func makeUIView(context: Context) -> _CapturePreviewUIView {
        let view = _CapturePreviewUIView()
        view.previewLayer.session = captureBody.session
        view.previewLayer.videoGravity = videoGravity
        context.coordinator.onPreviewingChange = onPreviewingChange
        context.coordinator.onVideoRotationAngleChange = onVideoRotationAngleChange
        context.coordinator.attach(view: view, session: captureBody.session)
        return view
    }

    public func updateUIView(_ uiView: _CapturePreviewUIView, context: Context) {
        if uiView.previewLayer.videoGravity != videoGravity {
            uiView.previewLayer.videoGravity = videoGravity
        }
        // The host's closure may have been made again with the view's new state.
        context.coordinator.onPreviewingChange = onPreviewingChange
        context.coordinator.onVideoRotationAngleChange = onVideoRotationAngleChange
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
        var onVideoRotationAngleChange: (@MainActor (CGFloat) -> Void)?

        /// Identifies the current attachment, so a device lookup still in flight when the
        /// view is detached (or re-attached) is discarded rather than wiring a stale
        /// device to whatever layer happens to be current by the time it lands.
        private var wiringGeneration: UInt64 = 0

        func attach(view: _CapturePreviewUIView, session: AVCaptureSession) {
            self.view = view
            self.session = session
            wiringGeneration &+= 1
            reportedPreviewing = nil
            report(previewing: view.previewLayer.isPreviewing)
            let generation = wiringGeneration
            // The layer changes the property on a thread of its own choosing. Each change's own
            // new value is taken as it is delivered and forwarded, in the order the changes
            // happened (`DispatchQueue.main` rather than a Task keeps that order). Read on arrival
            // instead, a quick stop and restart whose two changes both reached the main queue
            // after the restart read "previewing" twice: neither differed from what the host had
            // been told, so the host never learned the video had stopped and come back.
            previewingObservation = view.previewLayer.observe(\.isPreviewing, options: [.new]) { [weak self] layer, change in
                let isPreviewing = change.newValue ?? layer.isPreviewing
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.previewingChanged(to: isPreviewing, generation: generation) }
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

        /// The current attachment, for a change's report made on another queue to carry back.
        var attachmentGeneration: UInt64 { wiringGeneration }

        /// The layer's `isPreviewing` changed to `isPreviewing` during the attachment numbered
        /// `generation`. A change of an attachment since detached, or replaced, is dropped: it
        /// says nothing about the layer attached now.
        func previewingChanged(to isPreviewing: Bool, generation: UInt64) {
            guard generation == wiringGeneration, view != nil else { return }
            report(previewing: isPreviewing)
        }

        /// Tells the host a state where it differs from what it was last told.
        private func report(previewing isPreviewing: Bool) {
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
            apply(
                angle: coordinator.videoRotationAngleForHorizonLevelPreview,
                on: layer
            )
            rotationObservation = coordinator.observe(
                \.videoRotationAngleForHorizonLevelPreview,
                options: [.new]
            ) { [weak self] _, change in
                guard let newAngle = change.newValue else { return }
                Task { @MainActor in
                    guard let self, let layer = self.view?.previewLayer else { return }
                    self.apply(angle: newAngle, on: layer)
                }
            }
        }

        private func apply(angle: CGFloat, on layer: AVCaptureVideoPreviewLayer) {
            guard Self.set(angle: angle, on: layer.connection) else { return }
            onVideoRotationAngleChange?(angle)
        }

        /// Sets the angle where the connection takes it, and says whether it did: the host is told
        /// only an angle the layer really shows at.
        static func set(angle: CGFloat, on connection: AVCaptureConnection?) -> Bool {
            guard let connection, connection.isVideoRotationAngleSupported(angle) else { return false }
            connection.videoRotationAngle = angle
            return true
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
