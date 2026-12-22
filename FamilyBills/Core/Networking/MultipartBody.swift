import Foundation

enum MultipartBody {
    /// Content-Disposition 头里的值不能带反斜杠 / 引号 / CR / LF：
    /// 引号会提前闭合字段名或文件名，反斜杠会被服务端按 quoted-string 转义规则吃掉一个字符，
    /// CR / LF 会伪造新的头部行——按 URL 风格转义成 %5C / %22 / %0D / %0A
    private static func escapeHeaderValue(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "%5C")
            .replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }

    /// 生成 multipart/form-data 请求体（与浏览器 FormData 一致，段间用 CRLF 分隔）
    static func build(boundary: String, fields: [String: String], fileField: String,
                      fileName: String, mimeType: String, fileData: Data) -> Data {
        var body = Data()
        body.reserveCapacity(fileData.count + 512)
        let delimiter = "--" + boundary
        // MIME 类型只留分号前的主值（; 之后的参数整段丢弃，防止借 charset/boundary 注入参数），
        // 再去掉引号与 CR / LF
        let mainType = mimeType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        let safeMimeType = mainType.replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            body.append(Data((delimiter + "\r\n").utf8))
            body.append(Data(("Content-Disposition: form-data; name=\"" + escapeHeaderValue(name) + "\"\r\n\r\n").utf8))
            body.append(Data((value + "\r\n").utf8))
        }
        body.append(Data((delimiter + "\r\n").utf8))
        body.append(Data(("Content-Disposition: form-data; name=\"" + escapeHeaderValue(fileField)
            + "\"; filename=\"" + escapeHeaderValue(fileName) + "\"\r\n").utf8))
        body.append(Data(("Content-Type: " + safeMimeType + "\r\n\r\n").utf8))
        body.append(fileData)
        body.append(Data(("\r\n" + delimiter + "--\r\n").utf8))
        return body
    }

    /// 在后台拼装大附件 multipart 请求体（非隔离 async，自动离开主线程）
    nonisolated static func buildInBackground(boundary: String, fields: [String: String], fileField: String,
                                              fileName: String, mimeType: String, fileData: Data) async -> Data {
        build(boundary: boundary, fields: fields, fileField: fileField,
              fileName: fileName, mimeType: mimeType, fileData: fileData)
    }
}
