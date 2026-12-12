import Foundation

/// Keeps modded / cracked-style apps out of Sources, even if a source lists them.
/// SignDeck never offers subscription unlockers, paywall bypasses or patched copies of closed apps.
public enum SourceSafety {
    /// Lower-cased app names that are never shown.
    static let blockedNames: Set<String> = [
        "appdb", "asspp", "dlipa", "ipadn", "youproextra", "neofreebird", "unbound", "opaline",
        "bilisponsorblock", "zhihuminusminus", "hghubx", "cloudn", "shirox", "nuvio",
        "i短剧", "红果独立版", "guoduo", "douduo",
    ]

    /// Bundle-ID prefixes of well-known closed-source apps. A source app that reuses one is a patched copy.
    static let blockedBundlePrefixes: [String] = [
        "com.google.ios.youtube", "com.atebits.tweetie2", "com.hammerandchisel.", "com.christianselig.apollo",
        "tv.danmaku.bilianime", "com.spotify.", "net.whatsapp.", "com.burbn.instagram", "com.zhiliaoapp.musically",
        "com.facebook.", "com.toyopagroup.picaboo", "com.netflix.", "com.duolingo.", "com.reddit.", "com.soundcloud.",
        "com.atebits.", "ph.telegra.", "com.snapchat.", "com.ss.iphone.ugc.",
    ]

    static let blockedKeywords: [String] = [
        "++", "cracked", "modded", "tweaked", "premium unlocked", "unlocked premium", "pro unlocked",
        "mod apk", "ad-free youtube", "uyou", "decrypted",
    ]

    public static func isBlocked(_ app: SourceApp) -> Bool {
        let name = app.name.lowercased()
        if blockedNames.contains(name) { return true }
        let bundle = app.bundleIdentifier.lowercased()
        if blockedBundlePrefixes.contains(where: { bundle.hasPrefix($0) }) { return true }
        let head = (name + " " + (app.subtitle ?? "").lowercased())
        return blockedKeywords.contains { head.contains($0) }
    }
}
