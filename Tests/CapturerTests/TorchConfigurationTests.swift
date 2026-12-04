import AVFoundation
import XCTest

@testable import Capturer

/// Every torch mutation is checked against the device as it is under the configuration lock
/// (5.5.0). Taking the lock can wait, and the device can change meanwhile: disconnected, its mode
/// no longer supported, its torch no longer available. Setting a torch the header does not allow
/// raises an Objective-C exception, which Swift cannot catch.
final class TorchConfigurationTests: XCTestCase {

  /// A device whose state the test changes as the lock is taken, and which records any mutation
  /// a real device would refuse with an exception.
  private final class ChangingDevice: TorchConfiguringDevice {
    var hasTorch = true
    var isConnected = true
    var isTorchAvailable = true
    var torchMode: AVCaptureDevice.TorchMode = .off
    var supported: Set<AVCaptureDevice.TorchMode> = [.off, .on]
    var isLocked = false
    /// Run as the lock is taken: what changed while the caller waited for it.
    var whileLocking: (ChangingDevice) -> Void = { _ in }
    var setOnThrows = false
    /// Run as `setTorchModeOn` fails: what changed while it ran.
    var whileSettingOn: (ChangingDevice) -> Void = { _ in }
    /// Every mutation made, and every one a real device would have raised an exception for.
    private(set) var mutations: [String] = []
    private(set) var forbidden: [String] = []

    func isTorchModeSupported(_ torchMode: AVCaptureDevice.TorchMode) -> Bool { supported.contains(torchMode) }

    func lockForConfiguration() throws {
      whileLocking(self)
      isLocked = true
    }

    func unlockForConfiguration() { isLocked = false }

    private func check(_ mode: AVCaptureDevice.TorchMode, _ name: String) {
      mutations.append(name)
      if !isLocked || !isConnected || !hasTorch || !supported.contains(mode) || (mode == .on && !isTorchAvailable) {
        forbidden.append(name)
      }
    }

    func setTorchModeOn(level torchLevel: Float) throws {
      check(.on, "on")
      if setOnThrows {
        whileSettingOn(self)
        throw NSError(domain: AVFoundationErrorDomain, code: AVError.Code.torchLevelUnavailable.rawValue)
      }
      torchMode = .on
    }

    func turnTorchOff() {
      check(.off, "off")
      torchMode = .off
    }
  }

  /// Protects: an On whose device disconnects while the lock is taken is not set.
  /// Fails if: the setter runs on a disconnected device (an exception that ends the app).
  func testOnIsNotSetOnADeviceThatDisconnectedWhileLocking() {
    let device = ChangingDevice()
    device.whileLocking = { $0.isConnected = false }
    XCTAssertEqual(CameraInput.setTorch(level: 1, on: device), .unavailable)
    XCTAssertTrue(device.mutations.isEmpty, "\(device.mutations)")
  }

  /// Protects: an On whose mode stops being supported while the lock is taken is not set.
  /// Fails if: `setTorchModeOn` runs for a mode the device no longer supports.
  func testOnIsNotSetOnceItsModeIsNoLongerSupported() {
    let device = ChangingDevice()
    device.whileLocking = { $0.supported = [.off] }
    XCTAssertEqual(CameraInput.setTorch(level: 1, on: device), .noTorch)
    XCTAssertTrue(device.mutations.isEmpty, "\(device.mutations)")
  }

  /// Protects: an On whose torch stops being available while the lock is taken is not set.
  /// Fails if: the setter runs on a torch the device has just withdrawn (too hot, held).
  func testOnIsNotSetOnceTheTorchIsNoLongerAvailable() {
    let device = ChangingDevice()
    device.whileLocking = { $0.isTorchAvailable = false }
    XCTAssertEqual(CameraInput.setTorch(level: 1, on: device), .unavailable)
    XCTAssertTrue(device.mutations.isEmpty, "\(device.mutations)")
  }

  /// Protects: the Off that recovers from a refused On is checked as any mutation is.
  /// Fails if: the recovery sets `.off` on a device that disconnected while the On ran.
  func testTheRecoveryOffIsNotSetOnADeviceThatDisconnected() {
    let device = ChangingDevice()
    device.setOnThrows = true
    device.whileSettingOn = { $0.isConnected = false }
    guard case .refused = CameraInput.setTorch(level: 1, on: device) else { return XCTFail("not refused") }
    XCTAssertTrue(device.forbidden.isEmpty, "a forbidden mutation was made: \(device.forbidden)")
  }

  /// Protects: Off is reported done only where the device is off or the setter ran.
  /// Fails if: a lit torch whose Off cannot be set is reported off.
  func testOffIsAppliedOnlyWhereTheTorchIsOffOrTheSetterRan() {
    let lit = ChangingDevice()
    lit.torchMode = .on
    lit.whileLocking = { $0.supported = [.on] }
    XCTAssertNotEqual(CameraInput.setTorch(level: nil, on: lit), .applied, "a lit torch was reported off")
    XCTAssertTrue(lit.forbidden.isEmpty, "\(lit.forbidden)")

    let alreadyOff = ChangingDevice()
    alreadyOff.supported = [.on]
    XCTAssertEqual(CameraInput.setTorch(level: nil, on: alreadyOff), .applied)
    XCTAssertTrue(alreadyOff.mutations.isEmpty)

    let ordinary = ChangingDevice()
    ordinary.torchMode = .on
    XCTAssertEqual(CameraInput.setTorch(level: nil, on: ordinary), .applied)
    XCTAssertEqual(ordinary.mutations, ["off"])
  }

  /// Protects: an Off whose device disconnects while the lock is taken is not set.
  /// Fails if: `.off` is set on a disconnected device.
  func testOffIsNotSetOnADeviceThatDisconnectedWhileLocking() {
    let device = ChangingDevice()
    device.torchMode = .on
    device.whileLocking = { $0.isConnected = false }
    XCTAssertEqual(CameraInput.setTorch(level: nil, on: device), .unavailable)
    XCTAssertTrue(device.mutations.isEmpty, "\(device.mutations)")
  }

  /// Protects: the lock is always released, whatever the outcome.
  /// Fails if: a path returns with the device still locked for configuration.
  func testTheLockIsReleasedOnEveryPath() {
    let changes: [(ChangingDevice) -> Void] = [{ $0.isConnected = false }, { $0.supported = [] }, { $0.isTorchAvailable = false }, { _ in }]
    for change in changes {
      for level: Float? in [nil, 1] {
        let device = ChangingDevice()
        device.whileLocking = change
        _ = CameraInput.setTorch(level: level, on: device)
        XCTAssertFalse(device.isLocked)
      }
    }
  }
}
