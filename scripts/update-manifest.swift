import CryptoKit
import Foundation
#if canImport(FoundationXML)
    import FoundationXML
#endif

// Release verification never accesses release private keys or the network.
let feedURL = "https://github.com/tangsanxiao/XFinder/releases/latest/download/appcast.xml"
let sparkleNamespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"

struct ManifestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw ManifestFailure(message) }
}

func readBounded(_ url: URL, maximum: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var data = Data()
    while let chunk = try handle.read(upToCount: min(1_048_576, maximum - data.count + 1)), !chunk.isEmpty {
        data.append(chunk)
        try require(data.count <= maximum, "File exceeds validation limit: \(url.lastPathComponent)")
    }
    return data
}

struct ReleaseMetadata {
    let version: String
    let build: String
    let key: Data
    let archiveName: String
    let archiveURL: String

    init(app: URL, publicKey: Data) throws {
        let data = try readBounded(app.appendingPathComponent("Contents/Info.plist"), maximum: 1_048_576)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let version = info["CFBundleShortVersionString"] as? String,
            let build = info["CFBundleVersion"] as? String,
            let encodedKey = info["SUPublicEDKey"] as? String, let key = Data(base64Encoded: encodedKey)
        else { throw ManifestFailure("Missing release metadata") }
        try require(version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil, "Use a stable x.y.z version")
        try require(Int(build).map { $0 > 0 } == true, "Invalid build number")
        try require(key.count == 32 && key == publicKey, "Bundle public key does not match committed key")
        try require(info["CFBundleIdentifier"] as? String == "local.xfinder.app", "Unexpected bundle ID")
        try require(["13.0", "13.0.0"].contains(info["LSMinimumSystemVersion"] as? String ?? ""), "Unexpected minimum system")
        try require(info["SUFeedURL"] as? String == feedURL, "Unexpected update feed")
        try require(info["XFINDERUpdatesEnabled"] as? Bool == true, "Updates are disabled")
        self.version = version
        self.build = build
        self.key = key
        archiveName = "XFinder-\(version)-macOS-arm64.zip"
        archiveURL = "https://github.com/tangsanxiao/XFinder/releases/download/v\(version)/\(archiveName)"
    }
}

func textElement(_ name: String, _ value: String) -> XMLElement {
    XMLElement(name: name, stringValue: value)
}

func makeManifest(version: String, build: String, archiveURL: String, archive: Data, signature: Data) -> Data {
    let root = XMLElement(name: "rss")
    root.addAttribute(XMLNode.attribute(withName: "version", stringValue: "2.0") as! XMLNode)
    root.addNamespace(XMLNode.namespace(withName: "sparkle", stringValue: sparkleNamespace) as! XMLNode)
    let channel = XMLElement(name: "channel")
    root.addChild(channel)
    channel.addChild(textElement("title", "XFinder Updates"))
    channel.addChild(textElement("link", "https://github.com/tangsanxiao/XFinder/releases"))
    let item = XMLElement(name: "item")
    channel.addChild(item)
    item.addChild(textElement("title", "XFinder \(version)"))
    item.addChild(textElement("sparkle:version", build))
    item.addChild(textElement("sparkle:shortVersionString", version))
    item.addChild(textElement("sparkle:minimumSystemVersion", "13.0.0"))
    item.addChild(textElement("sparkle:hardwareRequirements", "arm64"))
    item.addChild(textElement("link", "https://github.com/tangsanxiao/XFinder/releases/tag/v\(version)"))
    item.addChild(textElement("description", "XFinder \(version). See the release page for changes."))
    let enclosure = XMLElement(name: "enclosure")
    for (name, value) in [
        "url": archiveURL, "length": String(archive.count), "type": "application/octet-stream",
        "sparkle:edSignature": signature.base64EncodedString(),
    ] {
        enclosure.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
    }
    item.addChild(enclosure)
    let document = XMLDocument(rootElement: root)
    document.version = "1.0"
    document.characterEncoding = "utf-8"
    return document.xmlData(options: [.nodePrettyPrint])
}

func verifyManifest(_ data: Data, archive: Data, key: Data, version: String, build: String, archiveURL: String) throws {
    try require(data.count <= 1_048_576, "Appcast too large")
    // An appcast has no reason to declare external entities or a DTD.
    let text = String(decoding: data, as: UTF8.self).uppercased()
    try require(!text.contains("<!DOCTYPE") && !text.contains("<!ENTITY"), "DTD/entities are forbidden")
    let xml = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
    guard let root = xml.rootElement(), root.name == "rss",
        root.namespace(forPrefix: "sparkle")?.stringValue == sparkleNamespace,
        root.elements(forName: "channel").count == 1,
        let channel = root.elements(forName: "channel").first,
        channel.elements(forName: "item").count == 1,
        let item = channel.elements(forName: "item").first,
        item.elements(forName: "enclosure").count == 1,
        let enclosure = item.elements(forName: "enclosure").first
    else { throw ManifestFailure("Expected one stable release item") }
    func value(_ name: String) -> String? {
        let elements = item.elements(forName: name)
        return elements.count == 1 ? elements.first?.stringValue : nil
    }
    try require(value("sparkle:version") == build, "Build number mismatch")
    try require(value("sparkle:shortVersionString") == version, "Version mismatch")
    try require(value("sparkle:minimumSystemVersion") == "13.0.0", "Minimum system mismatch")
    try require(value("sparkle:hardwareRequirements") == "arm64", "Architecture mismatch")
    try require(enclosure.attribute(forName: "url")?.stringValue == archiveURL, "Unexpected archive URL")
    try require(enclosure.attribute(forName: "length")?.stringValue == String(archive.count), "Length mismatch")
    try require(enclosure.attribute(forName: "type")?.stringValue == "application/octet-stream", "Archive type mismatch")
    guard let encodedSignature = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue,
        let signature = Data(base64Encoded: encodedSignature), signature.count == 64
    else { throw ManifestFailure("Missing update signature") }
    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: key)
    try require(publicKey.isValidSignature(signature, for: archive), "Invalid EdDSA update signature")
}

func selfTest(signingTool: URL? = nil) throws {
    let key = Curve25519.Signing.PrivateKey()
    let archive = Data("bounded update archive fixture".utf8)
    let url = "https://github.com/tangsanxiao/XFinder/releases/download/v0.7.2/XFinder-0.7.2-macOS-arm64.zip"
    let xml = makeManifest(version: "0.7.2", build: "1001", archiveURL: url, archive: archive, signature: try key.signature(for: archive))
    func check(_ xml: Data, _ bytes: Data = archive, _ pub: Data? = nil, _ build: String = "1001") throws {
        try verifyManifest(xml, archive: bytes, key: pub ?? key.publicKey.rawRepresentation, version: "0.7.2", build: build, archiveURL: url)
    }
    try check(xml)
    let wrongKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
    let malformed = Data("<!DOCTYPE rss><rss/>".utf8)
    var sameLengthTampering = archive
    sameLengthTampering[0] ^= 1
    var rejected = 0
    let attempts: [() throws -> Void] = [
        { try check(xml, Data("changed archive".utf8)) },
        { try check(xml, sameLengthTampering) },
        { try check(xml, archive, wrongKey) },
        { try check(xml, archive, nil, "1000") },
        { try check(malformed) },
        { try check(Data(String(decoding: xml, as: UTF8.self).replacingOccurrences(of: url, with: "https://evil.invalid/update.zip").utf8)) },
        { try check(Data(String(decoding: xml, as: UTF8.self).replacingOccurrences(of: ">13.0.0<", with: ">12.0.0<").utf8)) },
        { try check(Data(String(decoding: xml, as: UTF8.self).replacingOccurrences(of: ">arm64<", with: ">x86_64<").utf8)) },
        { try check(Data(String(decoding: xml, as: UTF8.self).replacingOccurrences(of: "</channel>", with: "</channel><channel/>").utf8)) },
    ]
    for attempt in attempts {
        do { try attempt() } catch { rejected += 1 }
    }
    try require(rejected == attempts.count, "A negative test was incorrectly accepted")
    print("PASS: valid manifest and \(rejected) tampering/metadata rejection tests")
    if let signingTool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xfinder-signature-fixture-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        // A disposable test seed only; never export or read the release Keychain key.
        let keyFile = directory.appendingPathComponent("fixture-key")
        try key.rawRepresentation.base64EncodedData().write(to: keyFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
        let archiveFile = directory.appendingPathComponent("fixture.zip")
        try archive.write(to: archiveFile)
        let process = Process()
        let output = Pipe()
        process.executableURL = signingTool
        process.arguments = ["--ed-key-file", keyFile.path, "-p", archiveFile.path]
        process.standardOutput = output
        try process.run()
        let result = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try require(process.terminationStatus == 0, "Sparkle signing fixture failed")
        guard let signature = Data(base64Encoded: String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ManifestFailure("Sparkle returned an invalid signature")
        }
        let officialXML = makeManifest(version: "0.7.2", build: "1001", archiveURL: url, archive: archive, signature: signature)
        try check(officialXML)
        print("PASS: pinned Sparkle sign_update signature verified by CryptoKit")
    }
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "self-test", args.count == 1 || args.count == 2 {
        try selfTest(signingTool: args.count == 2 ? URL(fileURLWithPath: args[1]) : nil)
    } else {
        let isQA = args.first == "create-qa" || args.first == "verify-qa"
        guard (isQA && args.count == 6) || (args.count == 5 && ["create", "verify"].contains(args[0])) else {
            throw ManifestFailure("Usage: create|verify APP ZIP SIGNATURE_OR_APPCAST PUBLIC_KEY_FILE; create-qa|verify-qa adds QA_TAG; or self-test")
        }
        let keyText = try String(contentsOfFile: args[4], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = Data(base64Encoded: keyText), key.count == 32 else { throw ManifestFailure("Invalid public key") }
        let metadata = try ReleaseMetadata(app: URL(fileURLWithPath: args[1]), publicKey: key)
        var archiveURL = metadata.archiveURL
        if isQA {
            try require(args[5].range(of: #"^qa-upgrade-[0-9]+\.[0-9]+\.[0-9]+-[a-f0-9]{12}$"#, options: .regularExpression) != nil, "Invalid QA tag")
            archiveURL = "https://github.com/tangsanxiao/XFinder/releases/download/\(args[5])/\(metadata.archiveName)"
        }
        try require(URL(fileURLWithPath: args[2]).lastPathComponent == metadata.archiveName, "Archive filename mismatch")
        let archive = try readBounded(URL(fileURLWithPath: args[2]), maximum: 512 * 1024 * 1024)
        let xml: Data
        if args[0] == "create" || args[0] == "create-qa" {
            guard let signature = Data(base64Encoded: args[3]) else { throw ManifestFailure("Invalid signature") }
            xml = makeManifest(version: metadata.version, build: metadata.build, archiveURL: archiveURL, archive: archive, signature: signature)
        } else {
            xml = try readBounded(URL(fileURLWithPath: args[3]), maximum: 1_048_576)
        }
        try verifyManifest(xml, archive: archive, key: key, version: metadata.version, build: metadata.build, archiveURL: archiveURL)
        if args[0] == "create" || args[0] == "create-qa" {
            FileHandle.standardOutput.write(xml)
        } else {
            print("PASS: update signature, public key, version, build, platform, archive URL and length")
        }
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
