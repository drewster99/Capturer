import AVFoundation
import XCTest

@testable import Capturer

/// What a host that draws over the preview is told about how the picture lies (5.2.0): the angle
/// the preview layer shows at, and the angle the video output's connection has applied to the
/// buffers it publishes. A wrong answer here puts whatever was found in a buffer in the wrong place
/// over the preview, so neither may be invented where there is no connection to ask.
final class PreviewRotationReadoutTests: XCTestCase {

  /// Protects: an output with no connection reports no angle.
  /// Fails if: an unattached output answers 0, which a reader would take as "the buffers lie as the
  /// sensor does" and turn them by the preview's whole angle.
  func testAnUnattachedOutputReportsNoConnectionAngle() {
    XCTAssertNil(PreviewOutput().connectionVideoRotationAngle)
  }

  /// Protects: the host is told a preview angle only where a connection took it.
  /// Fails if: an angle is reported for a layer that has no connection yet, so the host draws by an
  /// angle the layer does not show at.
  @MainActor
  func testNoAngleIsSetWithoutAConnection() {
    XCTAssertFalse(CapturePreviewView.Coordinator.set(angle: 90, on: nil))
  }

  /// Protects: the turn left for a buffer to lie as the preview does is the preview's angle less
  /// the connection's, round the circle.
  /// Fails if: the difference is taken the other way round, or leaves 0..<360.
  func testTheTurnLeftIsThePreviewsAngleLessTheConnections() {
    XCTAssertEqual(PreviewOutput.rotationNeeded(horizonAngle: 90, connectionAngle: 0), 90)
    XCTAssertEqual(PreviewOutput.rotationNeeded(horizonAngle: 0, connectionAngle: 90), 270)
    XCTAssertEqual(PreviewOutput.rotationNeeded(horizonAngle: 180, connectionAngle: 180), 0)
  }
}
