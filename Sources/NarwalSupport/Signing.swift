import Foundation
import Security

package enum Signing {
    // A local signing certificate is not a trusted root. Compare the two
    // verified leaf certificates directly instead of trusting the subject name.
    package static func signer(_ url: URL, identifier: String) throws -> Data {
        var code: SecStaticCode?
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let fields = info as? Object,
              fields[kSecCodeInfoIdentifier as String] as? String == identifier,
              let leaf = (fields[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        else { throw Failure("signature", "signed_install_required") }
        return SecCertificateCopyData(leaf) as Data
    }
}
