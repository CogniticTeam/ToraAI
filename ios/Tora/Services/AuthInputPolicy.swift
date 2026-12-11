import Foundation

enum AuthInputPolicy {
    static func username(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.range(of: #"^[\p{L}\p{N}_-]{2,32}$"#, options: .regularExpression) == nil ? nil : value
    }

    static func verificationCode(_ text: String) -> String {
        String(text.compactMap { character -> Character? in
            guard character.unicodeScalars.count == 1,
                  character.unicodeScalars.first?.properties.generalCategory == .decimalNumber,
                  let number = character.wholeNumberValue, (0...9).contains(number) else { return nil }
            return Character(String(number))
        }.prefix(6))
    }
}
