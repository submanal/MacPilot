import Foundation
import Security

enum Vault {
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier!, kSecAttrAccount as String: "pair",
    ]
  }
  static func load() -> Pair? {
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let d = item as? Data,
      let pair = try? JSONDecoder().decode(Pair.self, from: d), pair.valid
    else { return nil }
    return pair
  }
  static func save(_ pair: Pair) -> Bool {
    let attrs =
      [
        kSecValueData as String: pair.data,
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ] as [String: Any]
    let result = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
    if result == errSecItemNotFound {
      return SecItemAdd(query.merging(attrs) { $1 } as CFDictionary, nil) == errSecSuccess
    }
    return result == errSecSuccess
  }
}
