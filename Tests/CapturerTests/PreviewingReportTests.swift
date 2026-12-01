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

  /// A quick stop and restart: the layer stopped previewing and began again, and both changes
  /// reach the main queue after the restart. The host is told each change's own value, in order,
  /// so it learns the video stopped and came back; a value equal to the last one told is not
  /// repeated; and a change that belongs to an attachment since replaced is dropped.
  /// Fails if: the layer's state is read as the changes arrive, so a stop and restart read as no
  /// change at all and a host covering the preview waits for a report that never comes.
  @MainActor
  func testEachChangeIsReportedWithItsOwnValueInOrder() {
    let view = _CapturePreviewUIView()
    let session = AVCaptureSession()
    view.previewLayer.session = session
    let coordinator = CapturePreviewView.Coordinator()
    var reports: [Bool] = []
    coordinator.onPreviewingChange = { reports.append($0) }
    coordinator.attach(view: view, session: session)
    XCTAssertEqual(reports, [false])
    let attachment = coordinator.attachmentGeneration

    coordinator.previewingChanged(to: true, generation: attachment)
    coordinator.previewingChanged(to: false, generation: attachment)
    coordinator.previewingChanged(to: true, generation: attachment)
    XCTAssertEqual(reports, [false, true, false, true])

    coordinator.previewingChanged(to: true, generation: attachment)
    XCTAssertEqual(reports, [false, true, false, true], "a state the host already had was told again")

    coordinator.detach()
    coordinator.attach(view: view, session: session)
    XCTAssertEqual(reports, [false, true, false, true, false])
    coordinator.previewingChanged(to: true, generation: attachment)
    XCTAssertEqual(reports, [false, true, false, true, false], "a change of an earlier attachment was reported")
  }
}
