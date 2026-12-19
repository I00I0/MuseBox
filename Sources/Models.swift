import Foundation

struct CookieRecord: Codable, Equatable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Date?
    var isSecure: Bool
    var isHTTPOnly: Bool

    init?(_ cookie: HTTPCookie) {
        guard !cookie.name.isEmpty else { return nil }
        // 已过期的 cookie 不再存快照（否则重启回填时已失效，还会让 getAllCookies 列表越存越脏）
        if let exp = cookie.expiresDate, exp <= Date() { return nil }
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path.isEmpty ? "/" : cookie.path
        expires = cookie.expiresDate
        isSecure = cookie.isSecure
        isHTTPOnly = cookie.isHTTPOnly
    }

    var httpCookie: HTTPCookie? {
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path
        ]
        if let expires = expires { props[.expires] = expires }
        if isSecure { props[.secure] = "TRUE" }
        return HTTPCookie(properties: props)
    }
}

struct Account: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var emoji: String = "🙂"
    var note: String = ""
    var createdAt: Date = Date()
    var cookies: [CookieRecord] = []
}

struct UsagePoint: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var percent: Double
}

struct InjectedFile {
    var name: String = ""
    var mime: String = "application/octet-stream"
    var data: Data? = nil
    var text: String? = nil

    static func plainText(_ value: String) -> InjectedFile {
        return InjectedFile(text: value)
    }
}
