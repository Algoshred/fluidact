import Foundation
import Security

/// Decides what to do. It can only act through `Tools`, whichever provider is behind it.
/// Every `send` is followed by exactly one `.finished`.
public protocol Planner: AnyObject {
    /// Gets ready ahead of the first request, so that request doesn't wait.
    func prepare()
    /// The user has started speaking to the assistant, so a request is coming: be ready for it.
    func warm()
    func send(_ text: String)
    /// Ends the current turn. The next message continues the same conversation.
    func stop()
    /// Applies new settings and starts a new conversation.
    func update(_ config: Config)
    func close()
}

public enum Provider: String, Codable {
    case anthropic, chatgpt, gemini
    case claudeCode = "claude-code"
}

public func makePlanner(_ config: Config, tools: Tools, onEvent: @escaping (BrainEvent) -> Void) throws -> Planner {
    switch config.provider ?? .claudeCode {
    case .claudeCode: return Brain(config: config, server: try MCPServer(tools: tools), onEvent: onEvent)
    case .anthropic: return APIPlanner(ClaudeAPI(), config: config, tools: tools, onEvent: onEvent)
    case .chatgpt: return APIPlanner(ChatGPT(), config: config, tools: tools, onEvent: onEvent)
    case .gemini: return APIPlanner(Gemini(), config: config, tools: tools, onEvent: onEvent)
    }
}

/// API keys and sign-ins, kept in the user's login keychain. Never in config.json, logs or child processes.
public enum Keys {
    private static func query(_ p: Provider) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "ai.fluidgrids.fluidact.api-key", kSecAttrAccount: p.rawValue]
    }
    public static func exists(_ p: Provider) -> Bool { SecItemCopyMatching(query(p) as CFDictionary, nil) == errSecSuccess }
    public static func read(_ p: Provider) -> String? {
        var q = query(p), out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    public static func save(_ key: String, for p: Provider) throws {
        let value: [CFString: Any] = [kSecValueData: Data(key.utf8)]
        var status = SecItemUpdate(query(p) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            let add = query(p).merging(value) { $1 }.merging([kSecAttrLabel: "FluidAct \(p.rawValue)"]) { $1 }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw FluidActError("Could not save the key in your keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")")
        }
    }
    public static func remove(_ p: Provider) { SecItemDelete(query(p) as CFDictionary) }
}
