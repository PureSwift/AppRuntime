import Testing
import DynamicGraphics
import FakeGLAccess
@testable import DynamicScene

func pointer(_ phase: PointerPhase, id: Int32 = 0, kind: PointerKind = .touch, at point: SIMD2<Float>,
             time: Int64 = 0) -> PointerEvent {
    PointerEvent(id: id, kind: kind, phase: phase, x: point.x, y: point.y, buttons: [], timestamp: time)
}

func approximately(_ a: SIMD3<Float>, _ b: SIMD3<Float>, within tolerance: Float = 0.001) -> Bool {
    let d = a - b
    return (d * d).sum().squareRoot() <= tolerance
}

/// A driver that drew one frame 64 by 32 pixels, so pointers have a size
/// to be in.
func driverWithSize(_ scene: Scene) -> SceneSurfaceDriver {
    let driver = SceneSurfaceDriver(scene: scene)
    driver.draw(SurfaceFrame(timestamp: 0, width: 64, height: 32))
    return driver
}

/// Pointers, keys and the orbit camera. Frames here draw through the fake
/// GL without reading its log, which another suite may be reading.
@Suite(.fakeGL) struct SceneInputTests {

    @Test func theRayGoesFromTheCameraThroughThePointer() {
        let scene = shipScene()
        let driver = driverWithSize(scene)
        var seen: ScenePointer?
        driver.onPointer = { seen = $0 }
        driver.pointer(pointer(.down, at: [32, 16]))
        let ray = try! #require(seen?.ray)
        #expect(approximately(ray.direction, [0, 0, -1]))
        #expect(abs(ray.origin.x) < 0.001 && abs(ray.origin.y) < 0.001 && ray.origin.z < 5)
        // The left edge is to the left.
        driver.pointer(pointer(.move, at: [0, 16]))
        #expect((seen?.ray.direction.x ?? 0) < -0.1)
    }

    @Test func hitsAreTheGeometryUnderThePointer() {
        let scene = shipScene()
        let driver = driverWithSize(scene)
        var hits: [HitTestResult] = []
        driver.onPointer = { hits = $0.hits }
        driver.pointer(pointer(.down, at: [32, 16]))
        #expect(hits.first?.node.name == "box")
        // The box's near face is half a unit in front of its middle.
        #expect(approximately(hits.first?.worldCoordinates ?? .zero, [0, 0, 0.5]))
        driver.pointer(pointer(.move, at: [1, 1]))
        #expect(hits.isEmpty)
    }

    @Test func eventsKeepPointersAndKeys() {
        let driver = driverWithSize(shipScene())
        let events = SceneEvents()
        driver.input = events
        var keys: [KeyEvent] = []
        events.onKey = { keys.append($0) }
        driver.pointer(pointer(.down, id: 3, at: [10, 10]))
        #expect(events.pointers[3]?.location == [10, 10])
        driver.pointer(pointer(.up, id: 3, at: [10, 10]))
        #expect(events.pointers[3] == nil)
        driver.pointer(pointer(.up, kind: .mouse, at: [5, 5]))
        #expect(events.pointers[0]?.kind == .mouse)
        driver.key(KeyEvent(code: .left, pressed: true, modifiers: [], isRepeat: false, timestamp: 0))
        #expect(events.isPressed(.left))
        driver.lostFocus()
        #expect(!events.isPressed(.left))
        #expect(keys.count == 1)
    }

    @Test func withoutCameraControlTheCameraStays() {
        let scene = shipScene()
        let camera = scene.rootNode.childNode(named: "camera")!
        let driver = driverWithSize(scene)
        driver.pointer(pointer(.down, at: [10, 10]))
        driver.pointer(pointer(.move, at: [50, 30]))
        #expect(camera.position == [0, 0, 5])
        #expect(driver.cameraNode() == nil)
    }

    @Test func theViewsOwnCameraStartsWhereTheScenesIs() {
        let scene = shipScene()
        let driver = SceneSurfaceDriver(scene: scene)
        driver.options = .allowsCameraControl
        let camera = try! #require(driver.cameraNode())
        #expect(camera !== scene.rootNode.childNode(named: "camera"))
        #expect(camera.camera != nil)
        #expect(approximately(camera.worldTransform.translation, [0, 0, 5]))
        #expect(approximately(driver.orbit?.target ?? [9, 9, 9], .zero))
    }

    @Test func onePointerOrbitsKeepingTheDistance() {
        let scene = shipScene()
        let driver = driverWithSize(scene)
        driver.options = .allowsCameraControl
        let camera = driver.cameraNode()!
        let before = camera.worldTransform.translation
        driver.pointer(pointer(.down, at: [10, 10]))
        driver.pointer(pointer(.move, at: [60, 10]))
        let after = camera.worldTransform.translation
        #expect(!approximately(before, after))
        let distance = (after * after).sum().squareRoot()
        #expect(abs(distance - 5) < 0.001)
        // A hovering mouse doesn't orbit.
        driver.pointer(pointer(.up, at: [60, 10]))
        driver.pointer(pointer(.move, kind: .mouse, at: [0, 0]))
        #expect(approximately(camera.worldTransform.translation, after))
    }

    @Test func twoPointersPinchAndAScrollZooms() {
        let driver = driverWithSize(shipScene())
        driver.options = .allowsCameraControl
        _ = driver.cameraNode()
        driver.pointer(pointer(.down, id: 1, at: [20, 16]))
        driver.pointer(pointer(.down, id: 2, at: [40, 16]))
        // Twice as far apart: twice as near.
        driver.pointer(pointer(.move, id: 2, at: [60, 16]))
        #expect(abs((driver.orbit?.distance ?? 0) - 2.5) < 0.001)
        driver.scroll(y: SceneSurfaceDriver.scrollStep)
        #expect(abs((driver.orbit?.distance ?? 0) - 2.25) < 0.001)
    }

    @Test func theAppsPointOfViewIsTheOneMoved() {
        let scene = shipScene()
        let mine = Node(name: "mine").camera(Camera()).positioned(at: [0, 0, 8])
        scene.rootNode.addChild(mine)
        let driver = driverWithSize(scene)
        driver.pointOfView = mine
        driver.options = .allowsCameraControl
        #expect(driver.cameraNode() === mine)
        driver.pointer(pointer(.down, at: [10, 10]))
        driver.pointer(pointer(.move, at: [40, 10]))
        #expect(!approximately(mine.position, [0, 0, 8]))
    }
}
