import Foundation
import Security

struct PairedMac: Codable, Identifiable, Equatable, Sendable {
    var id=UUID().uuidString
    var name:String
    var address:String
    var token:String
    /// Its name on the tailnet: one Mac, whatever its port and its token.
    var host:String {
        guard let host=URLComponents(string:address)?.host?.lowercased() else { return address }
        return host.hasSuffix(".") ? String(host.dropLast()) : host
    }
}
enum Keychain {
    private static var query:[String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.clementrog.plain.macs",kSecAttrAccount as String:"paired-macs"] }
    static func load() throws -> [PairedMac] {
        var q=query;q[kSecReturnData as String]=true
        var result:CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess,let data=result as? Data else { throw NSError(domain:NSOSStatusErrorDomain,code:Int(status)) }
        return try JSONDecoder().decode([PairedMac].self,from:data)
    }
    static func save(_ macs:[PairedMac]) throws {
        let data=try JSONEncoder().encode(macs)
        let status=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound {
            var q=query;q[kSecValueData as String]=data;q[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added=SecItemAdd(q as CFDictionary,nil)
            guard added == errSecSuccess else { throw NSError(domain:NSOSStatusErrorDomain,code:Int(added)) };return
        }
        guard status == errSecSuccess else { throw NSError(domain:NSOSStatusErrorDomain,code:Int(status)) }
    }
}
