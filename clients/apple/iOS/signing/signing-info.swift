import Foundation
import Security

// A DER-only signature has structured entitlements even when codesign cannot export XML.
func signingInfo(_ path: String) -> [String: Any]? {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, SecCSFlags(), &code) == errSecSuccess,
          let code else { return nil }

    var info: CFDictionary?
    let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
    guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
          let fields = info as? [String: Any],
          let entitlements = fields[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
          let certificates = fields[kSecCodeInfoCertificates as String] as? [SecCertificate],
          let leaf = certificates.first else { return nil }

    return ["entitlements": entitlements, "certificate": SecCertificateCopyData(leaf) as Data]
}

let paths = CommandLine.arguments.dropFirst()
let records = paths.compactMap(signingInfo)
guard records.count == paths.count,
      let data = try? PropertyListSerialization.data(fromPropertyList: records, format: .binary, options: 0) else {
    exit(1)
}
FileHandle.standardOutput.write(data)
