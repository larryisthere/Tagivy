import XCTest
@testable import Tagivy

final class VideoCaptureInfoTests: XCTestCase {
    func testReadsDecimalISO6709Points() throws {
        let point = try XCTUnwrap(CaptureCoordinate(iso6709: "+35.6586+139.7454+012.000/"))
        XCTAssertEqual(point.latitude, 35.6586, accuracy: 0.000_001)
        XCTAssertEqual(point.longitude, 139.7454, accuracy: 0.000_001)

        let south = try XCTUnwrap(CaptureCoordinate(iso6709: "-33.8568+151.2153/"))
        XCTAssertEqual(south.latitude, -33.8568, accuracy: 0.000_001)
        XCTAssertEqual(south.displayString, "33.8568° S, 151.2153° E")
    }

    func testReadsISO6709PointsWithMinutesAndSeconds() throws {
        let minutes = try XCTUnwrap(CaptureCoordinate(iso6709: "+3539.516+13944.724/"))
        XCTAssertEqual(minutes.latitude, 35 + 39.516 / 60, accuracy: 0.000_001)
        XCTAssertEqual(minutes.longitude, 139 + 44.724 / 60, accuracy: 0.000_001)

        let seconds = try XCTUnwrap(CaptureCoordinate(iso6709: "+353931-1224512/"))
        XCTAssertEqual(seconds.latitude, 35 + 39.0 / 60 + 31.0 / 3600, accuracy: 0.000_001)
        XCTAssertEqual(seconds.longitude, -(122 + 45.0 / 60 + 12.0 / 3600), accuracy: 0.000_001)
    }

    func testReadsPointsWrittenWithoutLeadingZeros() throws {
        let paris = try XCTUnwrap(CaptureCoordinate(iso6709: "+48.8584+2.2945/"))
        XCTAssertEqual(paris.latitude, 48.8584, accuracy: 0.000_001)
        XCTAssertEqual(paris.longitude, 2.2945, accuracy: 0.000_001)
        let equator = try XCTUnwrap(CaptureCoordinate(iso6709: "+5.1234+100.5000/"))
        XCTAssertEqual(equator.latitude, 5.1234, accuracy: 0.000_001)
    }

    func testRejectsMissingOrEmptyPoints() {
        XCTAssertNil(CaptureCoordinate(iso6709: ""))
        XCTAssertNil(CaptureCoordinate(iso6709: "+00.0000+000.0000/"))
        XCTAssertNil(CaptureCoordinate(iso6709: "+95.0000+010.0000/"))
        XCTAssertNil(CaptureCoordinate(iso6709: "garbage"))
        XCTAssertNil(CaptureCoordinate(iso6709: "+3575.000+13944.724/"), "Minutes run to 59")
    }

    func testCameraNameAvoidsRepeatingTheMaker() {
        XCTAssertEqual(VideoCaptureInfo(cameraMake: "Apple", cameraModel: "iPhone 15 Pro").camera, "Apple iPhone 15 Pro")
        XCTAssertEqual(VideoCaptureInfo(cameraMake: "Canon", cameraModel: "Canon EOS R5").camera, "Canon EOS R5")
        XCTAssertEqual(VideoCaptureInfo(cameraMake: "CANON", cameraModel: "XF200").camera, "Canon XF200")
        XCTAssertEqual(VideoCaptureInfo(cameraMake: "DJI", cameraModel: "Mini 4 Pro").camera, "DJI Mini 4 Pro")
        XCTAssertEqual(VideoCaptureInfo(cameraMake: "NIKON CORPORATION", cameraModel: "NIKON Z 6").camera, "NIKON Z 6")
        XCTAssertEqual(VideoCaptureInfo(cameraMake: "HMD GLOBAL", cameraModel: "Nokia 8").camera, "HMD Global Nokia 8")
        XCTAssertEqual(VideoCaptureInfo(cameraMake: "NIKON CORPORATION", cameraModel: "Z 6").camera, "Nikon Z 6")
        XCTAssertNil(VideoCaptureInfo().camera)
        XCTAssertTrue(VideoCaptureInfo().isEmpty)
    }

    func testReadsTheCameraFromACanonClipXML() throws {
        let xml = """
        <?xml version="1.0"?><VideoClip xmlns="http://www.canon.com/ns/VideoClip"><Title></Title>\
        <Device><Manufacturer>CANON</Manufacturer><SerialNo>000000000000</SerialNo><ModelName>XF200</ModelName>\
        <FirmVersion>1.0.0.0</FirmVersion><Lens></Lens></Device><Location><Latitude></Latitude></Location></VideoClip>
        """
        let device = try XCTUnwrap(VideoCaptureInfo.canonClipDevice(xml: Data(xml.utf8)))
        XCTAssertEqual(device.make, "CANON")
        XCTAssertEqual(device.model, "XF200")

        XCTAssertNil(VideoCaptureInfo.canonClipDevice(xml: Data("<Other><Device/></Other>".utf8)))
        XCTAssertNil(VideoCaptureInfo.canonClipDevice(xml: Data("not xml".utf8)))
    }
}
