import Foundation
import Security

enum DevelopmentTeams {
    static func isValid(_ id: String) -> Bool {
        id.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil
    }

    // Suggestions only. Query public certificates, never signing keys. A developer
    // certificate's common name may contain a user ID, so use the subject OU.
    static func localIDs() -> [String] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassCertificate, kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnRef: true, kSecMatchValidOnDate: Date()
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let certificates = result as? [SecCertificate] else { return [] }
        var ids = Set<String>()
        for certificate in certificates {
            var name: CFString?
            guard SecCertificateCopyCommonName(certificate, &name) == errSecSuccess, let name,
                  (name as String).hasPrefix("Apple Development:") || (name as String).hasPrefix("iPhone Developer:"),
                  let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1SubjectName] as CFArray, nil) as? Plist,
                  let subject = values[kSecOIDX509V1SubjectName as String] as? Plist,
                  let attributes = subject[kSecPropertyKeyValue as String] as? [Plist] else { continue }
            for attribute in attributes where attribute[kSecPropertyKeyLabel as String] as? String == kSecOIDOrganizationalUnitName as String {
                if let id = attribute[kSecPropertyKeyValue as String] as? String, isValid(id) { ids.insert(id) }
            }
        }
        return ids.sorted()
    }
}
