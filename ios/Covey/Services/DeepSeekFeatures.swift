import Foundation

enum JSONValue: Codable, Equatable, Sendable {
    case object([String: JSONValue]), array([JSONValue]), string(String), integer(Int), number(Double), bool(Bool), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

struct ChatCitation: Codable, Equatable, Identifiable, Sendable {
    let url: String
    let title: String
    let startIndex: Int
    let endIndex: Int
    var id: String { url + ":" + String(startIndex) + ":" + String(endIndex) }
    var safeURL: URL? {
        guard let value = URL(string: url), ["https", "http"].contains(value.scheme?.lowercased()), value.host != nil,
              value.user == nil, value.password == nil else { return nil }
        return value
    }
}

struct DeepSeekChatOptions: Sendable {
    var thinking = true
    var search = false
    var generateTitle = false
}

enum DeepSeekMetadata {
    static var refusal: String { L10n.text("这条回答未通过内容安全检查，请调整问题后重试。") }
    static func reminder(date: Date = Date(), timeZone: TimeZone = .current, language: String = L10n.locale.identifier) -> String {
        let chinese = language.lowercased().hasPrefix("zh")
        let locale = Locale(identifier: chinese ? "zh_CN" : language)
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian); format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd"
        let day = format.string(from: date)
        format.locale = locale
        format.dateFormat = "EEEE"
        // Location is deliberately empty: using chat does not grant location access.
        let code = locale.language.languageCode?.identifier ?? "en"
        return "\(day),\(format.string(from: date)),,App,\(chinese ? "中文" : (locale.localizedString(forLanguageCode: code) ?? "English"))"
    }
}
