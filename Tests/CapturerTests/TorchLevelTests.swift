import AVFoundation
import XCTest

@testable import Capturer

/// The level handed to `setTorchModeOn(level:)` (5.4.1). The header: a level outside 0...1 that is
/// not `AVCaptureMaxAvailableTorchLevel` raises NSInvalidArgumentException, which Swift cannot
/// catch; a valid level a hot device cannot give returns AVErrorTorchLevelUnavailable.
final class TorchLevelTests: XCTestCase {

  /// Protects: every level asked for is one the device accepts: above 0, at most 1, never NaN.
  /// Fails if: 0, a negative, NaN, infinity or more than 1 reaches AVFoundation and crashes the app.
  func testEveryLevelIsOneTheDeviceAccepts() {
    for level: Float in [-1, 0, 0.0001, 0.4, .nan, .infinity, -.infinity] {
      let handed = CameraInput.clampedTorchLevel(level)
      XCTAssertTrue(handed > 0 && handed <= 1, "\(level) became \(handed)")
    }
  }

  /// Protects: a full torch is asked for as "as much as allowed now", so a hot device that allows
  /// less than 1 still lights it rather than refusing.
  /// Fails if: 1.0 (or more) is handed to the device as is.
  func testAFullTorchIsTheMostAllowedNow() {
    XCTAssertEqual(CameraInput.clampedTorchLevel(1), AVCaptureDevice.maxAvailableTorchLevel)
    XCTAssertEqual(CameraInput.clampedTorchLevel(5), AVCaptureDevice.maxAvailableTorchLevel)
  }
}
