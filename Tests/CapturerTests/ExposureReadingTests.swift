import AVFoundation
import XCTest

@testable import Capturer

/// How much light the camera sees (5.3.0), the figure a host's automatic torch decides from.
final class ExposureReadingTests: XCTestCase {

  /// Protects: the exposure value is the standard one at ISO 100.
  /// Fails if: aperture, time or ISO enter the formula the wrong way round, so a dark scene reads bright.
  func testExposureValueMatchesTheStandardFormula() throws {
    // f/1.0 at 1 s and ISO 100 is EV 0 by definition; f/2 at 1/8 s and ISO 100 is EV 5.
    XCTAssertEqual(try XCTUnwrap(ExposureReading(aperture: 1, durationSeconds: 1, iso: 100).exposureValueAtISO100), 0, accuracy: 1e-9)
    XCTAssertEqual(try XCTUnwrap(ExposureReading(aperture: 2, durationSeconds: 0.125, iso: 100).exposureValueAtISO100), 5, accuracy: 1e-9)
    // Twice the ISO for the same exposure means half the light: one EV less.
    XCTAssertEqual(try XCTUnwrap(ExposureReading(aperture: 2, durationSeconds: 0.125, iso: 200).exposureValueAtISO100), 4, accuracy: 1e-9)
  }

  /// Protects: a reading that cannot be used says so.
  /// Fails if: a zero or non-finite figure yields a number, which a host would act on.
  func testUnusableReadingsGiveNoValue() {
    XCTAssertNil(ExposureReading(aperture: 0, durationSeconds: 0.1, iso: 100).exposureValueAtISO100)
    XCTAssertNil(ExposureReading(aperture: 1.8, durationSeconds: .nan, iso: 100).exposureValueAtISO100)
    XCTAssertNil(ExposureReading(aperture: 1.8, durationSeconds: 0.1, iso: 0).exposureValueAtISO100)
  }

  /// Protects: the torch level asked for is one AVFoundation accepts.
  /// Fails if: 0 or a non-finite level is passed through, which `setTorchModeOn(level:)` refuses.
  func testTorchLevelIsHeldToAnAcceptedRange() {
    XCTAssertEqual(CameraInput.clampedTorchLevel(0), CameraInput.smallestTorchLevel)
    XCTAssertEqual(CameraInput.clampedTorchLevel(.nan), CameraInput.smallestTorchLevel)
    // 5.4.1: a full torch is the header's sentinel "as much as allowed now", which it accepts.
    XCTAssertEqual(CameraInput.clampedTorchLevel(5), AVCaptureDevice.maxAvailableTorchLevel)
    XCTAssertEqual(CameraInput.clampedTorchLevel(0.4), 0.4)
  }
}
