import Foundation

enum UpdateConfiguration {
    static func isEnabled(info: [String: Any], bundleURL: URL) -> Bool {
        guard bundleURL.pathExtension == "app", info["XFINDERUpdatesEnabled"] as? Bool == true,
            let feed = info["SUFeedURL"] as? String, let url = URL(string: feed),
            url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil,
            let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32
        else { return false }
        return true
    }
}
