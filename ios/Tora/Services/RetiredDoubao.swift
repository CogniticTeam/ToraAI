import Foundation

enum RetiredDoubao {
    static func matches(_ raw: String) -> Bool {
        raw.range(of: #"(^|[/_\s-])(doubao|seedream|seedance)(?=$|[-_.\d\s])|^(volcengine|byteplus)$|豆包"#,
                  options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func endpoint(_ raw: String?) -> Bool {
        guard let raw, let host = URL(string: raw)?.host?.lowercased() else { return false }
        return ["volces.com", "volcengine.com", "bytepluses.com", "byteplus.com"].contains {
            host == $0 || host.hasSuffix("." + $0)
        }
    }
}
