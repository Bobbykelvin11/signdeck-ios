import XCTest
@testable import SignDeckCore

final class BundleTests: XCTestCase {
    func testCloneRewritesBundleIDNameAndPlugIns() throws {
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root)
        let original = try InfoPlist(contentsOf: app.appendingPathComponent("Info.plist"))
        var plan = ModificationPlan()
        plan.applyClonePreset(original: original)
        XCTAssertEqual(plan.bundleID, "com.example.demo.clone")
        XCTAssertEqual(plan.displayName, "Demo 2")
        let r = try BundleModifier(appURL: app).apply(plan)
        XCTAssertEqual(r.finalBundleID, "com.example.demo.clone")
        let info = try InfoPlist(contentsOf: app.appendingPathComponent("Info.plist"))
        XCTAssertEqual(info.bundleIdentifier, "com.example.demo.clone")
        XCTAssertEqual(info.displayName, "Demo 2")
        let widget = try InfoPlist(contentsOf: app.appendingPathComponent("PlugIns/Widget.appex/Info.plist"))
        XCTAssertEqual(widget.bundleIdentifier, "com.example.demo.clone.widget")
        let watch = try InfoPlist(contentsOf: app.appendingPathComponent("Watch/DemoWatch.app/Info.plist"))
        XCTAssertEqual(watch.bundleIdentifier, "com.example.demo.clone.watchkitapp")
        XCTAssertEqual(watch.string("WKCompanionAppBundleIdentifier"), "com.example.demo.clone")
    }

    func testCloneSuffixIndexes() {
        XCTAssertEqual(ModificationPlan.cloneSuffixes(index: 2).bundle, ".clone")
        XCTAssertEqual(ModificationPlan.cloneSuffixes(index: 3).bundle, ".clone3")
        XCTAssertEqual(ModificationPlan.cloneSuffixes(index: 3).name, " 3")
    }

    func testMetadataAndQuickToggles() throws {
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root, binary: true)
        var plan = ModificationPlan()
        plan.displayName = "My Demo"
        plan.shortVersion = "2.0"
        plan.buildVersion = "42"
        plan.minimumOSVersion = "15.0"
        plan.enableFileSharing = true
        plan.removeSupportedDevices = true
        plan.forceFullScreen = true
        plan.enableIPadSupport = true
        try BundleModifier(appURL: app).apply(plan)
        let info = try InfoPlist(contentsOf: app.appendingPathComponent("Info.plist"))
        XCTAssertEqual(info.format, .binary, "binary plists stay binary")
        XCTAssertEqual(info.displayName, "My Demo")
        XCTAssertEqual(info.shortVersion, "2.0")
        XCTAssertEqual(info.buildVersion, "42")
        XCTAssertEqual(info.minimumOSVersion, "15.0")
        XCTAssertEqual(info["UIFileSharingEnabled"] as? Bool, true)
        XCTAssertEqual(info["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertNil(info["UISupportedDevices"])
        XCTAssertEqual(info["UIRequiresFullScreen"] as? Bool, true)
        XCTAssertEqual(info["UIDeviceFamily"] as? [Int], [1, 2])
        XCTAssertEqual(info.bundleIdentifier, "com.example.demo", "bundle ID untouched")
    }

    func testStripPlugInsAndWatch() throws {
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root)
        var plan = ModificationPlan()
        plan.stripPlugIns = true
        plan.stripWatch = true
        let r = try BundleModifier(appURL: app).apply(plan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent("PlugIns").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent("Watch").path))
        XCTAssertEqual(Set(r.removedFolders), ["PlugIns", "Watch"])
        let s = try IPAInspector.inspect(appURL: app)
        XCTAssertTrue(s.plugIns.isEmpty)
        XCTAssertTrue(s.watchApps.isEmpty)
    }

    func testPlistKeyEditor() throws {
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root)
        var plan = ModificationPlan()
        plan.plistEdits = ["MyFlag": .bool(true), "MyCount": .integer(3), "MyRatio": .real(1.5), "CFBundleName": .string("Edited")]
        plan.plistRemovals = ["UISupportedDevices"]
        try BundleModifier(appURL: app).apply(plan)
        let info = try InfoPlist(contentsOf: app.appendingPathComponent("Info.plist"))
        XCTAssertEqual(info.scalar("MyFlag"), .bool(true))
        XCTAssertEqual(info.scalar("MyCount"), .integer(3))
        XCTAssertEqual(info.scalar("MyRatio"), .real(1.5))
        XCTAssertEqual(info.scalar("CFBundleName"), .string("Edited"))
        XCTAssertNil(info["UISupportedDevices"])
        XCTAssertNil(info.scalar("CFBundleIcons"), "dictionaries aren't scalars")
        XCTAssertEqual(info.summary("UIDeviceFamily"), "Array (1)")
        XCTAssertEqual(InfoPlist.ScalarValue.parse("yes", as: .bool), .bool(true))
        XCTAssertEqual(InfoPlist.ScalarValue.parse("12", as: .integer), .integer(12))
        XCTAssertNil(InfoPlist.ScalarValue.parse("abc", as: .integer))
    }

    func testInvalidBundleIDRejected() throws {
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root)
        var plan = ModificationPlan()
        plan.bundleID = "com.bad id"
        XCTAssertThrowsError(try BundleModifier(appURL: app).apply(plan))
        XCTAssertTrue(BundleModifier.isValidBundleID("com.bobbymedia.signdeck-2"))
        XCTAssertFalse(BundleModifier.isValidBundleID("com..x"))
    }

    func testIconReplacementUpdatesCFBundleIcons() throws {
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root)
        var pngs: [String: Data] = [:]
        for f in BundleModifier.iconFiles { pngs[f.name] = Data(repeating: 1, count: f.pixels) }
        try BundleModifier(appURL: app).apply(ModificationPlan(), iconPNGs: pngs)
        let info = try InfoPlist(contentsOf: app.appendingPathComponent("Info.plist"))
        let icons = try XCTUnwrap(info["CFBundleIcons"] as? [String: Any])
        let primary = try XCTUnwrap(icons["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(primary["CFBundleIconFiles"] as? [String], ["SDIcon60x60"])
        XCTAssertNil(primary["CFBundleIconName"])
        XCTAssertNotNil(info["CFBundleIcons~ipad"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("SDIcon60x60@3x.png").path))
        XCTAssertEqual(IPAInspector.bestIcon(appURL: app, info: info)?.lastPathComponent, "SDIcon60x60@3x.png")
    }

    func testInjectionCopiesIntoFrameworks() throws {
        let root = Fixture.tempDir()
        let app = Fixture.makeApp(in: root)
        let lib = root.appendingPathComponent("MyTweak.dylib")
        try Fixture.machO64(arch: 0x0100000C, libs: []).write(to: lib)
        let fw = root.appendingPathComponent("Kit.framework")
        try FileManager.default.createDirectory(at: fw, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Kit"], format: .xml, options: 0)
            .write(to: fw.appendingPathComponent("Info.plist"))
        try Fixture.machO64(arch: 0x0100000C, libs: []).write(to: fw.appendingPathComponent("Kit"))
        var plan = ModificationPlan()
        plan.injections = [.init(path: lib.path), .init(path: fw.path)]
        let r = try BundleModifier(appURL: app).apply(plan)
        XCTAssertEqual(r.loadCommands, ["@executable_path/Frameworks/MyTweak.dylib", "@executable_path/Frameworks/Kit.framework/Kit"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Frameworks/Kit.framework/Kit").path))
        let s = try IPAInspector.inspect(appURL: app)
        XCTAssertEqual(s.frameworks, ["Kit.framework", "MyTweak.dylib"])
    }

    func testInspectorSummary() throws {
        let root = Fixture.tempDir()
        Fixture.makeApp(in: root)
        let app = try XCTUnwrap(IPAInspector.findApp(in: root))
        let s = try IPAInspector.inspect(appURL: app)
        XCTAssertEqual(s.displayName, "Demo")
        XCTAssertEqual(s.bundleID, "com.example.demo")
        XCTAssertEqual(s.shortVersion, "1.0")
        XCTAssertEqual(s.buildVersion, "7")
        XCTAssertEqual(s.minimumOSVersion, "17.0")
        XCTAssertEqual(s.plugIns, ["Share.appex", "Widget.appex"])
        XCTAssertEqual(s.watchApps, ["DemoWatch.app"])
        XCTAssertEqual(s.architectures, ["arm64"])
        XCTAssertEqual(s.linkedLibraries, ["/usr/lib/libSystem.B.dylib"])
        XCTAssertEqual(s.iconURL?.lastPathComponent, "AppIcon60x60@2x.png")
    }
}
