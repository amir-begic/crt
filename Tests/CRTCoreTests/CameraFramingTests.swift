import CRTCore
import Foundation
import Testing

/// A camera is cropped to the output's shape, never stretched; mirror and zoom are per slot.
@Suite struct CameraFramingTests {
    @Test func aCameraInTheOutputsShapeIsShownWhole() {
        let scale = CameraFraming().sampleScale(sourceWidth: 1280, sourceHeight: 720, outputWidth: 1920, outputHeight: 1080)
        #expect(scale.x == 1 && scale.y == 1)
    }

    @Test func aTallerCameraLosesTopAndBottom() {
        // 4:3 into 16:9: three quarters of the height fill the output.
        let scale = CameraFraming().sampleScale(sourceWidth: 640, sourceHeight: 480, outputWidth: 1920, outputHeight: 1080)
        #expect(scale.x == 1)
        #expect(abs(scale.y - 0.75) < 0.0001)
    }

    @Test func aWiderCameraLosesItsSides() {
        // 16:9 into a 4:3 output.
        let scale = CameraFraming().sampleScale(sourceWidth: 1920, sourceHeight: 1080, outputWidth: 1024, outputHeight: 768)
        #expect(abs(scale.x - 0.75) < 0.0001)
        #expect(scale.y == 1)
    }

    @Test func zoomShowsTheMiddleAndMirrorFlipsLeftAndRight() {
        let zoomed = CameraFraming(mirrored: true, zoom: 2)
            .sampleScale(sourceWidth: 1280, sourceHeight: 720, outputWidth: 1920, outputHeight: 1080)
        #expect(zoomed.x == -0.5 && zoomed.y == 0.5)
        // Zoom stays within 1...4: never out past the picture's edge.
        let out = CameraFraming(zoom: 0.2).sampleScale(sourceWidth: 1280, sourceHeight: 720, outputWidth: 1920, outputHeight: 1080)
        #expect(out.x == 1 && out.y == 1)
        let far = CameraFraming(zoom: 50).sampleScale(sourceWidth: 1280, sourceHeight: 720, outputWidth: 1920, outputHeight: 1080)
        #expect(far.x == 0.25 && far.y == 0.25)
    }

    @Test func framingAndTheSourceCameraAreSavedWithTheSet() throws {
        var preset = ShowPreset()
        var pad = MediaSlot.camera(deviceID: "cam-a", name: "Cam A", padIndex: 3)
        pad.cameraFraming = CameraFraming(mirrored: true, zoom: 1.5)
        preset.clipSlots = [pad]
        var source = MediaSlot.camera(deviceID: "cam-b", name: "Cam B", padIndex: 0)
        source.cameraFraming = CameraFraming(zoom: 2)
        preset.sourceCamera = source
        preset.shaderParams.sourceKind = .camera

        let decoded = try JSONDecoder().decode(ShowPreset.self, from: JSONEncoder().encode(preset))
        #expect(decoded.clipSlots.first?.framing == CameraFraming(mirrored: true, zoom: 1.5))
        #expect(decoded.sourceCamera == source)
        #expect(decoded.shaderParams.sourceKind == .camera)
    }

    @Test func setsSavedBeforeFramingExistedOpenUnchanged() throws {
        var preset = ShowPreset()
        preset.clipSlots = [MediaSlot.camera(deviceID: "cam-a", name: "Cam A", padIndex: 3)]
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preset)) as! [String: Any]
        json.removeValue(forKey: "sourceCamera")
        var slots = json["clipSlots"] as! [[String: Any]]
        slots[0].removeValue(forKey: "cameraFraming")
        json["clipSlots"] = slots
        let old = try JSONDecoder().decode(ShowPreset.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.sourceCamera == nil)
        #expect(old.clipSlots.first?.isCamera == true)
        #expect(old.clipSlots.first?.framing == CameraFraming())
    }

    /// The camera is not one of the generators the test kit and the generator tests go through.
    @Test func theCameraIsNotAGenerator() {
        #expect(!SourceGeneratorKind.generators.contains(.camera))
        #expect(!SourceGeneratorKind.generators.contains(.none))
        #expect(SourceGeneratorKind.generators.count == SourceGeneratorKind.allCases.count - 2)
    }
}
