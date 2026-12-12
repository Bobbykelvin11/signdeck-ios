# SignDeck

On-device IPA signer for iPhone (iOS 16+). Import your own `.p12` certificate and `.mobileprovision`, inspect and modify an IPA, and sign it right on the phone with an embedded copy of [zsign](https://github.com/zhlynn/zsign) and OpenSSL.

## Features
- **Certificates:** multiple .p12 + profile pairs, password in the iOS Keychain, Common Name, Team ID, expiry, profile type (Development / Ad-Hoc / Distribution / Enterprise), entitlements preview, active switch.
- **Library:** import .ipa from Files or an HTTPS link; shows icon, name, bundle ID, versions, minimum iOS, frameworks, extensions, Watch apps, architectures and linked libraries.
- **Sources:** add any AltStore / SideStore / Feather source URL, search across sources and download IPAs into the Library. Starter sources are official developer repos only.
- **Modify before signing:** Clone App preset, display name, bundle ID (extensions follow), version and build, icon from Photos, full Info.plist key editor, Files sharing, remove UISupportedDevices, lower minimum iOS, full screen, iPad support, strip PlugIns and Watch.
- **Inject your own code:** embed a .dylib or .framework in Frameworks/ and add its LC_LOAD_DYLIB (optionally weak).
- **Real signing:** zsign signs every Mach-O, writes CodeResources, the CMS signature and entitlements (wildcards resolved to the bundle ID).
- **Export / Install:** share the signed IPA, save it to Files, or install with itms-services through a local server and your HTTPS manifest relay.

SignDeck does not include, and won't add, subscription unlockers, in-app purchase bypasses or cracked apps. App Store encrypted (FairPlay) apps can't be re-signed.

## Build
GitHub Actions (macos-15): `swift test`, XcodeGen, `xcodebuild archive CODE_SIGNING_ALLOWED=NO`, a native signing smoke test, then the unsigned `SignDeck.ipa` artifact.

## Licenses
- zsign: MIT, © zhlynn (Native/zsign). Small iOS patches: no popen, log hook, include paths.
- minizip: zlib license, © Gilles Vollant and contributors (Shared/CMiniZip).
- OpenSSL: Apache 2.0, binary from krzyzanowskim/OpenSSL-Package.
