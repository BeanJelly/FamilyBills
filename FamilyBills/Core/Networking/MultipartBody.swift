import Foundation

enum MultipartBody {
    /// 生成 multipart/form-data 请求体（与浏览器 FormData 一致，段间用 CRLF 分隔）
    static func build(boundary: String, fields: [String: String], fileField: String,
                      fileName: String, mimeType: String, fileData: Data) -> Data {
        var body = Data()
        let delimiter = "--" + boundary
        for (name, value) in fields {
            body.append(Data((delimiter + "\r\n").utf8))
            body.append(Data(("Content-Disposition: form-data; name=\"" + name + "\"\r\n\r\n").utf8))
            body.append(Data((value + "\r\n").utf8))
        }
        body.append(Data((delimiter + "\r\n").utf8))
        body.append(Data(("Content-Disposition: form-data; name=\"" + fileField + "\"; filename=\"" + fileName + "\"\r\n").utf8))
        body.append(Data(("Content-Type: " + mimeType + "\r\n\r\n").utf8))
        body.append(fileData)
        body.append(Data(("\r\n" + delimiter + "--\r\n").utf8))
        return body
    }
}
