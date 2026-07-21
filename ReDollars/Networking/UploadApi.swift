import Foundation
import OSLog

/// 上传结果：成功给 `url`，失败给 `error`。
struct UploadResult: Sendable {
    var url: String?
    var error: String?
}

/// 独立上传服务器客户端（对照 `refs/android` 的 `UploadApi.kt`，镜像 userscript `media.ts`）。
///
/// 图片 POST 到 `/api/upload`（multipart 字段 `image`）并带后端 Bearer JWT；
/// 其他文件 POST 到 `/api/upload/file`（字段 `file`），无需鉴权。
struct UploadApi: Sendable {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "upload")

    /// 上传慢，放宽超时到 60s。
    private var session: URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }

    func uploadImage(data: Data, fileName: String, contentType: String, token: String?) async -> UploadResult {
        await upload(endpoint: AppConfig.uploadImage, field: "image",
                     data: data, fileName: fileName, contentType: contentType, token: token)
    }

    func uploadFile(data: Data, fileName: String, contentType: String) async -> UploadResult {
        await upload(endpoint: AppConfig.uploadFile, field: "file",
                     data: data, fileName: fileName, contentType: contentType, token: nil)
    }

    private func upload(
        endpoint: String, field: String, data: Data,
        fileName: String, contentType: String, token: String?
    ) async -> UploadResult {
        guard let url = URL(string: endpoint) else { return UploadResult(error: "Bad URL") }
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue(AppConfig.browserUA, forHTTPHeaderField: "User-Agent")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = Self.multipartBody(boundary: boundary, field: field,
                                          fileName: fileName, contentType: contentType, data: data)
        do {
            let (respData, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let json = try? JSONSerialization.jsonObject(with: respData)
            let obj = json as? [String: Any]
            let statusFalse = (obj?["status"] as? String) == "false"
            let foundURL = obj.flatMap(Self.findUploadURL)
            if let http, !(200...299).contains(http.statusCode) {
                return UploadResult(error: Self.errorMessage(obj) ?? "HTTP \(http.statusCode)")
            }
            if statusFalse || foundURL == nil {
                return UploadResult(error: Self.errorMessage(obj) ?? "No URL in response")
            }
            return UploadResult(url: Self.absolute(foundURL!))
        } catch {
            logger.error("上传失败：\(error.localizedDescription, privacy: .public)")
            return UploadResult(error: error.localizedDescription)
        }
    }

    private static func multipartBody(
        boundary: String, field: String, fileName: String, contentType: String, data: Data
    ) -> Data {
        var body = Data()
        func append(_ s: String) { body.append(s.data(using: .utf8)!) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(fileName)\"\r\n")
        append("Content-Type: \(contentType)\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    /// 服务器响应有多种形状（{url}、{data:{url}}、{data:{links:{url}}}…），逐个探。
    private static func findUploadURL(_ root: [String: Any]) -> String? {
        let nested = root["data"] as? [String: Any]
        let links = (nested?["links"] ?? root["links"]) as? [String: Any]
        let candidates: [Any?] = [
            root["url"], root["imageUrl"], root["image_url"], root["fileUrl"], root["videoUrl"],
            nested?["url"], nested?["path"], nested?["pathname"],
            links?["url"], links?["image_url"], links?["imageUrl"], links?["thumbnail_url"],
        ]
        for candidate in candidates {
            guard let s = (candidate as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { continue }
            if let match = s.range(of: #"https?://[^\s"'()\[\]]+"#, options: .regularExpression) {
                return String(s[match])
            }
            return s
        }
        return nil
    }

    private static func errorMessage(_ root: [String: Any]?) -> String? {
        (root?["message"] ?? root?["error"]) as? String
    }

    private static func absolute(_ url: String) -> String {
        if url.hasPrefix("http") { return url }
        let base = "https://up.ry.mk"
        return base + (url.hasPrefix("/") ? url : "/" + url)
    }
}
