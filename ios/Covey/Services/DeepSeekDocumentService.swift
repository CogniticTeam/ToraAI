import Foundation

enum DeepSeekDocumentPolicy {
    static let officeTypes: [String: String] = [
        "doc": "application/msword", "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "ppt": "application/vnd.ms-powerpoint", "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "xls": "application/vnd.ms-excel", "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "epub": "application/epub+zip", "mobi": "application/x-mobipocket-ebook"
    ]
    static func purpose(for mime: String) -> String {
        if mime.hasPrefix("text/") || mime == "application/json" { return "user_data" }
        return ["application/vnd.ms-excel", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "application/epub+zip", "application/x-mobipocket-ebook"].contains(mime) ? "user_data" : "rich_layout_recognition"
    }
}

struct DeepSeekFileReference: Codable, Sendable {
    let id: String
    let expiresAt: Date
    var usable: Bool { id.hasPrefix("file-api-") && expiresAt.timeIntervalSinceNow > 60 }
}

struct DeepSeekDocumentService: Sendable {
    let client: HTTPClient
    func upload(_ document: WireAttachment, apiKey: String) async throws -> DeepSeekFileReference {
        guard document.kind == .file, !document.data.isEmpty, document.data.count <= MediaInputPolicy.maximumBytes else { throw ChatError.invalidResponse(L10n.text("单个附件最大 10 MB。")) }
        guard MediaInputPolicy.allowedFiles.contains(document.mimeType) || DeepSeekDocumentPolicy.officeTypes.values.contains(document.mimeType) else { throw ChatError.invalidResponse(L10n.text("当前模型不支持此文件格式。")) }
        let boundary = "Covey-Document-" + UUID().uuidString
        let purpose = DeepSeekDocumentPolicy.purpose(for: document.mimeType)
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }
        // DeepSeek requires the parsing purpose before the binary file part.
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"purpose\"\r\n\r\n\(purpose)\r\n")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"expires_after[anchor]\"\r\n\r\ncreated_at\r\n")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"expires_after[seconds]\"\r\n\r\n2592000\r\n")
        let filename = document.name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(document.mimeType)\r\n\r\n")
        body.append(document.data)
        append("\r\n--\(boundary)--\r\n")
        let response = try await client.response(at: DeepSeekEndpoint.files, method: "POST", token: apiKey, body: body,
            contentType: "multipart/form-data; boundary=\(boundary)", maxBytes: 65536, rejectRedirects: true, timeout: 260)
        guard (200..<300).contains(response.response.statusCode) else {
            if [401,403].contains(response.response.statusCode) { throw ChatError.http(response.response.statusCode, "deepseek_credentials", L10n.text("DeepSeek 直连凭证无效，请稍后重试。")) }
            throw ChatError.invalidResponse(L10n.text("文件解析未完成，请检查文件格式、密码和网络后重试。"))
        }
        struct Uploaded: Decodable { let id: String; let purpose: String; let expires_at: Double? }
        guard let file = try? JSONDecoder().decode(Uploaded.self, from: response.data),
              file.purpose == purpose, file.id.hasPrefix("file-api-"), file.id.count <= 256,
              file.id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
            throw ChatError.invalidResponse(L10n.text("文件解析未完成，请检查文件格式、密码和网络后重试。"))
        }
        let expiry = file.expires_at.map(Date.init(timeIntervalSince1970:)) ?? Date().addingTimeInterval(2592000)
        let result = DeepSeekFileReference(id: file.id, expiresAt: expiry)
        guard result.usable else { throw ChatError.invalidResponse(L10n.text("文件解析未完成，请检查文件格式、密码和网络后重试。")) }
        return result
    }
}
