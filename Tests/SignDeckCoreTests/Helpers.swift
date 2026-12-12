import Foundation
@testable import SignDeckCore

enum Fixture {
    static func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("sdtest-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func profilePlist(devices: [String]? = ["00008101-000000000000001E"], getTaskAllow: Bool = true,
                             allDevices: Bool = false, expires: Date = Date(timeIntervalSinceNow: 86400 * 30)) -> [String: Any] {
        var d: [String: Any] = [
            "Name": "SignDeck Test Profile",
            "UUID": "1234-ABCD",
            "AppIDName": "Wildcard",
            "TeamIdentifier": ["TEAMID1234"],
            "TeamName": "Test Team",
            "CreationDate": Date(timeIntervalSince1970: 1_790_000_000),
            "ExpirationDate": expires,
            "DeveloperCertificates": [Data([0x30, 0x82, 0x01, 0x02])],
            "Entitlements": [
                "application-identifier": "TEAMID1234.*",
                "com.apple.developer.team-identifier": "TEAMID1234",
                "get-task-allow": getTaskAllow,
                "keychain-access-groups": ["TEAMID1234.*", "com.apple.token"],
            ] as [String: Any],
        ]
        if let devices = devices { d["ProvisionedDevices"] = devices }
        if allDevices { d["ProvisionsAllDevices"] = true }
        return d
    }

    /// Wraps a plist in fake CMS bytes, like a real .mobileprovision.
    static func mobileprovision(_ plist: [String: Any]) -> Data {
        let xml = try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        var d = Data([0x30, 0x80, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02, 0xA0, 0x80])
        d.append(xml)
        d.append(Data([0x00, 0x00, 0xA0, 0x82, 0x0B, 0x5F, 0x30, 0x82, 0x04, 0x22]))
        return d
    }

    /// Builds Payload/Demo.app with an Info.plist, PlugIns and Watch folders.
    @discardableResult
    static func makeApp(in root: URL, bundleID: String = "com.example.demo", binary: Bool = false) -> URL {
        let fm = FileManager.default
        let app = root.appendingPathComponent("Payload/Demo.app")
        try! fm.createDirectory(at: app, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": "Demo",
            "CFBundleName": "Demo",
            "CFBundleExecutable": "Demo",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "7",
            "MinimumOSVersion": "17.0",
            "UISupportedDevices": ["iPhone15,2"],
            "UIDeviceFamily": [1],
            "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"], "CFBundleIconName": "AppIcon"]],
        ]
        let data = try! PropertyListSerialization.data(fromPropertyList: info, format: binary ? .binary : .xml, options: 0)
        try! data.write(to: app.appendingPathComponent("Info.plist"))
        try! machO64(arch: 0x0100000C, libs: ["/usr/lib/libSystem.B.dylib"]).write(to: app.appendingPathComponent("Demo"))
        try! Data(repeating: 7, count: 300).write(to: app.appendingPathComponent("AppIcon60x60@2x.png"))
        for (dir, name, id) in [("PlugIns", "Widget.appex", bundleID + ".widget"), ("PlugIns", "Share.appex", bundleID + ".share"),
                                ("Watch", "DemoWatch.app", bundleID + ".watchkitapp")] {
            let u = app.appendingPathComponent(dir).appendingPathComponent(name)
            try! fm.createDirectory(at: u, withIntermediateDirectories: true)
            var p: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "X"]
            if dir == "Watch" { p["WKCompanionAppBundleIdentifier"] = bundleID }
            try! PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0).write(to: u.appendingPathComponent("Info.plist"))
        }
        return app
    }

    /// Minimal thin 64-bit Mach-O with LC_LOAD_DYLIB commands.
    static func machO64(arch: UInt32, sub: UInt32 = 0, libs: [String]) -> Data {
        var cmds = Data()
        for lib in libs {
            var name = Data(lib.utf8); name.append(0)
            while (24 + name.count) % 8 != 0 { name.append(0) }
            var c = Data()
            c.appendLE(0xC); c.appendLE(UInt32(24 + name.count)); c.appendLE(24); c.appendLE(2); c.appendLE(0x10000); c.appendLE(0x10000)
            c.append(name)
            cmds.append(c)
        }
        var d = Data()
        d.appendLE(0xFEEDFACF); d.appendLE(arch); d.appendLE(sub); d.appendLE(2)
        d.appendLE(UInt32(libs.count)); d.appendLE(UInt32(cmds.count)); d.appendLE(0); d.appendLE(0)
        d.append(cmds)
        d.append(Data(repeating: 0, count: 64))
        return d
    }
}

extension Data {
    mutating func appendLE(_ v: UInt32) { var x = v.littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
    mutating func appendBE(_ v: UInt32) { var x = v.bigEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
}
