import AVFoundation
import XCTest

@testable import Capturer

/// `CapturePreviewView.onPreviewingChange`: a host that covers the preview while its session
/// restarts needs the layer's state once at the start, and then only changes.
final class PreviewingReportTests: XCTestCase {

  /// A layer whose session is not running is not previewing, and the host is told so exactly once
  /// as the view is attached; a second attachment tells it again, for the new attachment.
  @MainActor
  func testTheHostIsToldTheLayersStateOnceWhenTheViewIsAttached() {
    let view = _CapturePreviewUIView()
    let session = AVCaptureSession()
    view.previewLayer.session = session
    let coordinator = CapturePreviewView.Coordinator()
    var reports: [Bool] = []
    coordinator.onPreviewingChange = { reports.append($0) }

    coordinator.attach(view: view, session: session)
    XCTAssertEqual(reports, [false])

    coordinator.detach()
    XCTAssertEqual(reports, [false], "detaching reported a state")
    coordinator.attach(view: view, session: session)
    XCTAssertEqual(reports, [false, false])
  }
}
