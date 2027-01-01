import CryptoKit
import Foundation

func reject(_ reason: String) -> Never {
    FileHandle.standardError.write(Data("发布验签失败：\(reason)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 6 else {
    reject("需要 App plist、appcast、DMG、版本和下载地址。")
}
let arguments = CommandLine.arguments

do {
    let plist = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
    let properties = try PropertyListSerialization.propertyList(from: plist, format: nil)
    guard let encodedKey = (properties as? [String: Any])?["SUPublicEDKey"] as? String,
          let rawKey = Data(base64Encoded: encodedKey) else {
        reject("缺少有效的 SUPublicEDKey。")
    }
    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)

    let expectedBuild = ProcessInfo.processInfo.environment["PKD_BUILD"] ?? arguments[4]
    let feed = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
    // Sparkle 2.10.1 signs the original XML bytes before this trailer.
    let marker = Data("<!-- sparkle-signatures:\n".utf8)
    guard let trailer = feed.range(of: marker, options: .backwards) else {
        reject("appcast 缺少签名。")
    }
    let content = feed[..<trailer.lowerBound]
    let lines = String(decoding: feed[trailer.upperBound...], as: UTF8.self)
        .split(separator: "\n")
    let signaturePrefix = "edSignature: "
    let lengthPrefix = "length: "
    guard lines.count == 3, lines[2] == "-->",
          lines[0].hasPrefix(signaturePrefix),
          let feedSignature = Data(base64Encoded: String(lines[0].dropFirst(signaturePrefix.count))),
          lines[1].hasPrefix(lengthPrefix),
          Int(lines[1].dropFirst(lengthPrefix.count)) == content.count,
          publicKey.isValidSignature(feedSignature, for: content) else {
        reject("appcast 的签名或长度与发布公钥校验不符。")
    }

    let document = try XMLDocument(data: content, options: [.nodeLoadExternalEntitiesNever])
    let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    let channels = document.rootElement()?.elements(forName: "channel") ?? []
    let items = channels.flatMap { $0.elements(forName: "item") }
    guard items.count == 1,
          items[0].elements(forLocalName: "version", uri: sparkle).first?.stringValue == expectedBuild,
          items[0].elements(forLocalName: "shortVersionString", uri: sparkle).first?.stringValue == arguments[4] else {
        reject("appcast 应只包含指定发布版本。")
    }
    let enclosures = items[0].elements(forName: "enclosure")
    guard enclosures.count == 1, let enclosure = enclosures.first,
          enclosure.attribute(forName: "url")?.stringValue == arguments[5],
          let length = enclosure.attribute(forName: "length")?.stringValue.flatMap(Int.init) else {
        reject("appcast 缺少正确的下载地址或文件大小。")
    }
    let archive = try Data(contentsOf: URL(fileURLWithPath: arguments[3]), options: .mappedIfSafe)
    guard length == archive.count else {
        reject("DMG 实际大小与 appcast 不符。")
    }
    guard let encodedSignature = enclosure.attribute(forLocalName: "edSignature", uri: sparkle)?.stringValue,
          let archiveSignature = Data(base64Encoded: encodedSignature),
          publicKey.isValidSignature(archiveSignature, for: archive) else {
        reject("DMG 缺少签名或未通过发布公钥校验。")
    }
} catch {
    reject(error.localizedDescription)
}
