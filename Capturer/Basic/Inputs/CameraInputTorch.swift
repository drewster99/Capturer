@preconcurrency import AVFoundation

/// The torch, and how much light the camera is seeing (5.3.0).
///
/// Every call reads or configures the capture device, so a host calls them off the main thread,
/// on the queue it configures its session on: reading a device's properties on main is what the
/// session-queue rule exists to prevent.
extension CameraInput {

  /// What became of a torch request.
  public enum TorchOutcome: Equatable, Sendable {
    /// The torch is now as asked.
    case applied
    /// This camera has no torch, or no torch that can be turned on.
    case noTorch
    /// The torch exists but cannot be used now (the device is too hot, or the system holds it).
    /// It is left off.
    case unavailable
    /// The device refused the configuration lock or the level. It is left off where it could be
    /// turned off.
    case refused(String)
  }

  /// Whether this camera has a torch that can be turned on.
  public var hasUsableTorch: Bool {
    device.hasTorch && device.isTorchModeSupported(.on)
  }

  /// Turns the torch on at `level` (a share of its full power, held to 0...1 and never 0, which
  /// AVFoundation refuses), or off with nil.
  ///
  /// Checks `hasTorch`, `isTorchModeSupported` and `isTorchAvailable` first, and releases the
  /// configuration lock on every path: setting an unchecked torch mode raises an exception.
  public func setTorch(level: Float?) -> TorchOutcome {
    let device = self.device
    guard hasUsableTorch else { return .noTorch }
    // A device that has gone (an external camera unplugged) takes no configuration (5.4.1).
    guard device.isConnected else { return .unavailable }
    if level != nil, !device.isTorchAvailable { return .unavailable }
    do {
      try device.lockForConfiguration()
    } catch {
      return .refused(String(describing: error))
    }
    defer { device.unlockForConfiguration() }
    guard let level else {
      if device.isTorchModeSupported(.off) { device.torchMode = .off }
      return .applied
    }
    do {
      try device.setTorchModeOn(level: Self.clampedTorchLevel(level))
      return .applied
    } catch {
      // Overheating answers here. Off, so the torch is never left in a state nobody asked for.
      if device.isTorchModeSupported(.off) { device.torchMode = .off }
      return .refused(String(describing: error))
    }
  }

  /// Whether the torch is lit now, as the device says.
  public var isTorchLit: Bool {
    device.torchMode == .on && device.isTorchActive
  }

  /// The torch as the device says it is now (5.4.0).
  public var torchState: TorchState {
    TorchState(isAvailable: device.isTorchAvailable, isLit: isTorchLit)
  }

  /// Calls `handler` with the torch's state whenever the device changes whether its torch can be
  /// used (`isTorchAvailable`: it went too hot, or the system took it) or whether it is lit
  /// (`isTorchActive`, `torchMode`), on the thread the device changes it on (5.4.0). Key-value
  /// observation, the platform's own notice of these: nothing is polled. Observing ends when the
  /// returned token is released or `invalidate()` is called.
  public func observeTorchState(_ handler: @escaping @Sendable (TorchState) -> Void) -> TorchStateObservation {
    let device = self.device
    let report: @Sendable () -> Void = { [weak self] in
      guard let self else { return }
      handler(self.torchState)
    }
    let tokens: [NSKeyValueObservation] = [
      device.observe(\.isTorchAvailable, options: [.new]) { _, _ in report() },
      device.observe(\.isTorchActive, options: [.new]) { _, _ in report() },
      device.observe(\.torchMode, options: [.new]) { _, _ in report() },
    ]
    return TorchStateObservation(tokens: tokens)
  }

  /// The camera's exposure now, read from the device.
  public func currentExposure() -> ExposureReading {
    let device = self.device
    return ExposureReading(
      aperture: Double(device.lensAperture),
      durationSeconds: CMTimeGetSeconds(device.exposureDuration),
      iso: Double(device.iso))
  }

  /// The smallest level the torch is set to: AVFoundation refuses 0 for "on".
  static let smallestTorchLevel: Float = 0.01

  /// The level handed to `setTorchModeOn(level:)`: strictly above 0 and at most 1, as the header
  /// requires (anything else raises NSInvalidArgumentException, which Swift cannot catch). A full
  /// torch is asked for as `AVCaptureDevice.maxAvailableTorchLevel`, the sentinel for "as much as
  /// is allowed now": a hot device lowers what it allows, and 1.0 is then refused (5.4.1).
  static func clampedTorchLevel(_ level: Float) -> Float {
    guard level.isFinite else { return smallestTorchLevel }
    if level >= 1 { return AVCaptureDevice.maxAvailableTorchLevel }
    return max(level, smallestTorchLevel)
  }
}

/// What the camera's exposure says about the light in the scene.
public struct ExposureReading: Equatable, Sendable {
  public let aperture: Double
  public let durationSeconds: Double
  public let iso: Double

  public init(aperture: Double, durationSeconds: Double, iso: Double) {
    self.aperture = aperture
    self.durationSeconds = durationSeconds
    self.iso = iso
  }

  /// The scene's light as an exposure value at ISO 100: log2(N² / t) − log2(ISO / 100). Higher is
  /// brighter; a lit room is about 5 to 7, a dim one 3 or less. nil where a figure cannot be used.
  public var exposureValueAtISO100: Double? {
    guard aperture.isFinite, durationSeconds.isFinite, iso.isFinite,
          aperture > 0, durationSeconds > 0, iso > 0 else { return nil }
    return log2(aperture * aperture / durationSeconds) - log2(iso / Self.referenceISO)
  }

  static let referenceISO = 100.0
}

/// The torch as the device says it is (5.4.0).
public struct TorchState: Equatable, Sendable {
  /// Whether the torch can be used now: false while the device is too hot or the system holds it.
  public let isAvailable: Bool
  public let isLit: Bool

  public init(isAvailable: Bool, isLit: Bool) {
    self.isAvailable = isAvailable
    self.isLit = isLit
  }
}

/// Keeps a torch observation alive; releasing it, or `invalidate()`, ends it (5.4.0).
public final class TorchStateObservation: @unchecked Sendable {
  private var tokens: [NSKeyValueObservation]
  private let lock = NSLock()

  init(tokens: [NSKeyValueObservation]) {
    self.tokens = tokens
  }

  public func invalidate() {
    let ended = lock.withLock { () -> [NSKeyValueObservation] in
      defer { tokens = [] }
      return tokens
    }
    ended.forEach { $0.invalidate() }
  }

  deinit {
    tokens.forEach { $0.invalidate() }
  }
}
