import AppKit
import CryptoKit
import Security

/// Opening or saving this form never tests a connection or reads a secret.
enum CloudSettings {
    static let endpointKey = "cloudScoreEndpoint"
    static let modelKey = "cloudScoreModel"
    static let offlineKey = "voiceOfflineOnly"
    static let transcriptionKey = "cloudTranscriptionModel"
    static let contextConsentKey = "kimiShortContextConsentV1"

    static func contextAllowed(_ defaults: UserDefaults, _ target: Target?) -> Bool {
        guard let target, target.isKimi, target.transcriptionURL == nil else {return false}
        return defaults.string(forKey:contextConsentKey)==target.wakeIdentity
    }
    static let deepSeekEndpoint = "https://api.deepseek.com/chat/completions"
    static let flash = "deepseek-flash"
    static let pro = "deepseek-v4-pro"

    static func saved(_ defaults: UserDefaults) -> Target? {
        guard let address = defaults.string(forKey: endpointKey),
              let model = defaults.string(forKey: modelKey) else { return nil }
        return try? Target(endpoint: address, model: model,
                           transcriptionModel: defaults.string(forKey: transcriptionKey) ?? "")
    }

    enum Problem: LocalizedError {
        case endpoint, model, key, keychain(OSStatus)
        case transcription, missingKey, damagedKey
        var errorDescription: String? {
            switch self {
            case .endpoint: return "请填写 HTTPS 基础地址或完整对话地址，去掉用户名、密码、查询参数和片段。"
            case .model: return "请填写模型名，长度不超过 256 字节，不含换行或控制字符。"
            case .key: return "密钥不可包含空格或换行，最长 4096 字节。留空可保留原密钥。"
            case .keychain(let status): return "系统钥匙串操作未成功（\(status)），原配置已保留。"
            case .transcription: return "云端转写需要标准 /chat/completions 路径和有效的转写模型名。留空可用本机转写。"
            case .missingKey: return "此地址和模型尚未绑定密钥。请在 API 配置中填写密钥，或切回原来的地址写法和模型。"
            case .damagedKey: return "此地址和模型的密钥不可用，请在 API 配置中重新填写。"
            }
        }
    }

    struct Target {
        let endpoint: String
        let bindingEndpoint: String
        let model: String
        let isDeepSeek: Bool
        let transcriptionModel: String
        let transcriptionURL: URL?
        var isKimi: Bool { URL(string:endpoint)?.host?.lowercased()=="api.kimi.com" && (URL(string:endpoint)?.port ?? 443)==443 && URL(string:endpoint)?.path=="/coding/v1/chat/completions" }

        init(endpoint: String, model: String, transcriptionModel: String = "") throws {
            let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard address.utf8.count <= 2048,
                  let parts = URLComponents(string: address, encodingInvalidCharacters: false),
                  parts.scheme?.lowercased() == "https", parts.url != nil,
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                  let host = parts.percentEncodedHost, Self.validHost(host),
                  Self.validAuthority(address, host: host, port: parts.port),
                  !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                  parts.path.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)
                    .union(CharacterSet(charactersIn: "?#\\"))) == nil else { throw Problem.endpoint }
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.utf8.count <= 256,
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { throw Problem.model }
            let official = host.lowercased() == "api.deepseek.com" && (parts.port ?? 443) == 443
            let path = parts.percentEncodedPath
            // Match only an empty path or a final API version segment. A
            // provider-specific full URL must not be rewritten to another host.
            let chatPath = "/chat/completions"
            if path.isEmpty || path == "/" {
                self.endpoint = address + (address.hasSuffix("/") ? "" : "/") +
                    (official ? "" : "v1/") + "chat/completions"
            } else if path.range(of: #"/v[0-9]+/?$"#, options: .regularExpression) != nil {
                self.endpoint = address + (address.hasSuffix("/") ? "" : "/") + "chat/completions"
            } else {
                guard !parts.path.split(separator: "/").isEmpty else { throw Problem.endpoint }
                self.endpoint = address
            }
            guard let chatURL = URL(string: self.endpoint), chatURL.host != nil,
                  let resolved = URLComponents(url: chatURL, resolvingAgainstBaseURL: false) else { throw Problem.endpoint }
            self.isDeepSeek = official && ["/chat/completions", "/v1/chat/completions"].contains(resolved.percentEncodedPath)
            let speech = transcriptionModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if isDeepSeek {
                self.transcriptionModel = ""
                transcriptionURL = URL(string: "https://api.deepseek.com/v1/tools/asr")
            } else if speech.isEmpty {
                self.transcriptionModel = ""
                transcriptionURL = nil
            } else {
                // Reuse this binding only at the sibling endpoint of the
                // chosen service. Never infer an unrelated speech provider.
                let base = self.endpoint.hasSuffix("/") ? String(self.endpoint.dropLast()) : self.endpoint
                guard base.hasSuffix(chatPath), speech.utf8.count <= 256,
                      speech.rangeOfCharacter(from: .controlCharacters) == nil,
                      let audio = URL(string: String(base.dropLast(chatPath.count)) + "/audio/transcriptions"),
                      audio.host == chatURL.host, audio.port == chatURL.port else { throw Problem.transcription }
                self.transcriptionModel = speech
                transcriptionURL = audio
            }
            // 6.0 allowed /v1 as a custom path. Expand only the request URL.
            // Never move a key or change the saved spelling of an endpoint.
            self.bindingEndpoint = address
            self.model = name
        }

        private static func validAuthority(_ address: String, host: String, port: Int?) -> Bool {
            // URLComponents can return nil both for absent and overflowing ports.
            let authority = address.dropFirst("https://".count).prefix { $0 != "/" }
            if authority == host { return port == nil }
            guard authority.hasPrefix(host + ":"), let port, (1...65535).contains(port) else { return false }
            let literal = authority.dropFirst(host.count + 1)
            return literal.allSatisfy { $0.isASCII && $0.isNumber } && Int(literal) == port
        }

        private static func validHost(_ host: String) -> Bool {
            if host.hasPrefix("[") && host.hasSuffix("]") {
                var ip = in6_addr()
                return inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &ip) == 1
            }
            return !host.isEmpty && host.count <= 253 &&
                host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                    (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                    label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                }
        }

        // Include the complete path, port and model. Never attach a previous
        // key to a different destination or silently transfer one on edits.
        var account: String {
            Data(SHA256.hash(data: Data((bindingEndpoint + "\n" + model).utf8))).base64EncodedString()
        }
        var wakeIdentity: String {
            guard !transcriptionModel.isEmpty else { return account }
            return Data(SHA256.hash(data: Data((account + "\n" + transcriptionModel).utf8))).base64EncodedString()
        }
        var preferences: [String: String] {
            var values = [endpointKey: bindingEndpoint, modelKey: model]
            if !transcriptionModel.isEmpty { values[transcriptionKey] = transcriptionModel }
            return values
        }
        var description: String { "\(bindingEndpoint)\n模型  \(model)" }
    }

    // The settings UI needs only the write operations.
    protocol Vault {
        func insert(_ data: Data, for target: Target) -> OSStatus
        func replace(_ data: Data, for target: Target) -> OSStatus
    }

    protocol KeyReader {
        func data(for target: Target) throws -> Data
    }

    private struct Keychain: Vault, KeyReader {
        func selector(_ target: Target) -> [String: Any] {
            #if LOCAL_YU01
            let service = "local.tide.whalepiano.desktop.yu01preview.chat-completions"
            #else
            let service = "local.tide.whalepiano.desktop.chat-completions"
            #endif
            return [kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service, kSecAttrAccount as String: target.account,
                    kSecAttrSynchronizable as String: false]
        }
        func insert(_ data: Data, for target: Target) -> OSStatus {
            var item = selector(target)
            item[kSecAttrLabel as String] = "鲸鱼娘 · 乐谱 API · \(target.model)"
            item[kSecAttrComment as String] = target.bindingEndpoint
            item[kSecValueData as String] = data
            return SecItemAdd(item as CFDictionary, nil)
        }
        func replace(_ data: Data, for target: Target) -> OSStatus {
            SecItemUpdate(selector(target) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        func remove(_ target: Target) -> OSStatus {
            SecItemDelete(selector(target) as CFDictionary)
        }
        // Check only whether this binding exists. Do not request key data
        // when saving settings or inspect any other service or account.
        func checkBinding(_ target: Target) throws {
            let status = SecItemCopyMatching(selector(target) as CFDictionary, nil)
            if status == errSecItemNotFound { throw Problem.missingKey }
            guard status == errSecSuccess else { throw Problem.keychain(status) }
        }
        func data(for target: Target) throws -> Data {
            var query = selector(target)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecItemNotFound { throw Problem.missingKey }
            guard status == errSecSuccess else { throw Problem.keychain(status) }
            guard let data = item as? Data else { throw Problem.damagedKey }
            return data
        }
    }

    /// Only a user-initiated turn can read the key for its exact binding.
    static func apiKey(for target: Target) throws -> String {
        try apiKey(for: target, reader: Keychain())
    }

    static func apiKey(for target: Target, reader: KeyReader) throws -> String {
        let data = try reader.data(for: target)
        guard !data.isEmpty, data.count <= 4096, let value = String(data: data, encoding: .utf8),
              value.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
        else { throw Problem.damagedKey }
        return value
    }

    static func saveKey(_ key: String, for target: Target, vault: Vault, allowReplace: () -> Bool) throws -> Bool {
        guard !key.isEmpty else { return true }
        guard key.utf8.count <= 4096, key.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
        else { throw Problem.key }
        let data = Data(key.utf8)
        var status = vault.insert(data, for: target)
        if status == errSecDuplicateItem {
            guard allowReplace() else { return false }
            status = vault.replace(data, for: target)
        }
        guard status == errSecSuccess else { throw Problem.keychain(status) }
        return true
    }

    private static func notice(_ title: String, _ detail: String, destructive: String? = nil) -> Bool {
        let box = NSAlert()
        box.messageText = title
        box.informativeText = detail
        if let destructive {
            box.alertStyle = .warning
            box.addButton(withTitle: "取消")
            box.addButton(withTitle: destructive).hasDestructiveAction = true
            return box.runModal() == .alertSecondButtonReturn
        }
        box.addButton(withTitle: "好")
        box.runModal()
        return true
    }

    // The menu-bar pet has no Edit menu. Let the focused field's own editor
    // handle paste and select-all, including for the secure field.
    private final class Fields: NSView, NSTextFieldDelegate {
        let endpoint = NSTextField(), model = NSTextField(), secret = NSSecureTextField()
        let speech = NSTextField()
        let offline = NSButton(checkboxWithTitle: "仅使用本机指令", target: nil, action: nil)
        let context = NSButton(checkboxWithTitle: "Kimi 短期聊天上下文（最近2轮，5分钟）", target: nil, action: nil)
        let preview = NSTextField(labelWithString: ""), audio = NSTextField(labelWithString: "")

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField, [endpoint,model,speech].contains(where:{$0 === field}) {
                context.state = .off
            }
            if notification.object as? NSTextField === endpoint {
                // An uncommitted key or recording consent must not follow edits to the service.
                secret.stringValue = ""
                speech.stringValue = ""
            }
            refresh()
        }
        @objc func refresh() {
            let local = offline.state == .on
            let target = try? Target(endpoint: endpoint.stringValue, model: "preview")
            let official = target?.isDeepSeek == true
            for field in [endpoint, model, secret] { field.isEnabled = !local }
            speech.isEnabled = !local && !official
            context.isEnabled = !local && target?.isKimi == true && speech.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            if !context.isEnabled {context.state = .off}
            speech.placeholderString = official ? "DeepSeek 官方语音识别" : "可选，留空由 Mac 转写，不上传录音"
            preview.stringValue = local ? "只在本机识别和执行，不请求云端。" :
                target.map { "对话  " + $0.endpoint } ?? "填写 HTTPS 地址后可预览实际请求路径。"
            let route = try? Target(endpoint: endpoint.stringValue, model: "preview", transcriptionModel: speech.stringValue)
            if local || (!official && speech.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                audio.stringValue = "语音  仅在本机转写"
            } else {
                audio.stringValue = route?.transcriptionURL.map { "录音上传至  " + $0.absoluteString } ?? "转写接口不可用，请检查地址和转写模型。"
            }
            for label in [preview, audio] { label.toolTip = label.stringValue }
        }
        @objc func preset(_ sender: NSButton) {
            window?.makeFirstResponder(nil)
            offline.state = .off
            let name = sender.tag == 0 ? "" : (sender.tag == 1 ? flash : pro)
            let address = sender.tag == 0 ? "" : CloudSettings.presetAddress(endpoint.stringValue)
            if endpoint.stringValue != address || model.stringValue != name {
                secret.stringValue = ""
                speech.stringValue = ""
                context.state = .off
            }
            endpoint.stringValue = address
            model.stringValue = name
            refresh()
            window?.makeFirstResponder(sender.tag == 0 ? endpoint : secret)
        }
        @objc func manage(_ sender: NSButton) {
            NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: sender.tag))
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               let editor = window?.firstResponder as? NSTextView,
               let field = editor.delegate as? NSTextField, field.superview === self {
                switch event.charactersIgnoringModifiers {
                case "v": editor.paste(nil); return true
                case "a": editor.selectAll(nil); return true
                default: break
                }
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    static func presetAddress(_ current: String) -> String {
        if let target = try? Target(endpoint: current, model: flash), target.isDeepSeek {
            return target.bindingEndpoint
        }
        return deepSeekEndpoint
    }

    // nil means Cancel. Enabling voice is an explicit choice at save time.
    static func show(_ defaults: UserDefaults, controlEnabled: Bool) -> Bool? {
        precondition(Thread.isMainThread)
        NSApp.activate(ignoringOtherApps: true)
        let form = NSAlert()
        form.messageText = "语音唤醒与 API"
        form.informativeText = """
        开启后持续在本机听「大肥鱼」，唤醒后自动处理下一句话。云端模式将文字和内置曲单发给下方服务，录音去向见预览。附近人声可能触发和计费。保存设置不会试连。
        """ + (controlEnabled ? "" : "\n开启唤醒会同时允许同一用户的本机程序通过 MCP 控制桌宠。")
        form.addButton(withTitle: "保存并开启唤醒")
        form.addButton(withTitle: "取消")
        form.addButton(withTitle: "仅保存，关闭唤醒")
        let fields = Fields(frame: NSRect(x: 0, y: 0, width: 490, height: 316))
        let endpoint = fields.endpoint, model = fields.model, secret = fields.secret
        for (index, title) in ["自定义接口", "DeepSeek 官方 Flash", "DeepSeek 官方 V4 Pro"].enumerated() {
            let button = NSButton(title: title, target: fields, action: #selector(Fields.preset(_:)))
            button.tag = index
            button.frame = NSRect(x: [0, 124, 304][index], y: 281, width: [122, 178, 186][index], height: 30)
            fields.addSubview(button)
        }
        func row(_ field: NSTextField, _ y: CGFloat, _ name: String, _ hint: String) {
            let label = NSTextField(labelWithString: name)
            label.frame = NSRect(x: 2, y: y + 2, width: 88, height: 21)
            field.frame = NSRect(x: 92, y: y, width: 394, height: 24)
            field.placeholderString = hint
            field.setAccessibilityLabel(name)
            field.usesSingleLineMode = true
            field.lineBreakMode = .byClipping
            field.isAutomaticTextCompletionEnabled = false
            fields.addSubview(label)
            fields.addSubview(field)
        }
        row(endpoint, 246, "HTTPS 地址", "基础地址、/v1 或完整 Chat Completions 地址")
        row(model, 212, "对话模型", "填写当前平台提供的模型 ID")
        row(secret, 178, "API 密钥", "首次必填，留空保留此地址和模型原有的密钥")
        row(fields.speech, 144, "转写模型", "")
        for (i, label) in [fields.preview, fields.audio].enumerated() {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = NSRect(x: 2, y: 114 - i * 21, width: 484, height: 19)
            fields.addSubview(label)
        }
        let offline = fields.offline
        offline.target = fields
        offline.action = #selector(Fields.refresh)
        offline.state = defaults.bool(forKey: offlineKey) || defaults.string(forKey: "wakeConsentV1") == "local" ? .on : .off
        offline.frame = NSRect(x: 2, y: 49, width: 164, height: 25)
        fields.addSubview(offline)
        fields.context.frame=NSRect(x:2,y:15,width:484,height:25)
        fields.context.toolTip="仅在你主动对话时，将过去两轮纯聊天文字发给当前 Kimi。仅内存保留5分钟，不含录音、乐谱、文件；关闭或改接口即清除。"
        fields.context.state=contextAllowed(defaults,saved(defaults)) ? .on : .off
        fields.addSubview(fields.context)
        for (i, title) in ["删除密钥…", "清空配置…"].enumerated() {
            let button = NSButton(title: title, target: fields, action: #selector(Fields.manage(_:)))
            button.tag = 2001 + i
            button.frame = NSRect(x: 263 + i * 112, y: 46, width: 110, height: 30)
            fields.addSubview(button)
        }
        endpoint.stringValue = defaults.string(forKey: endpointKey) ?? ""
        model.stringValue = defaults.string(forKey: modelKey) ?? ""
        fields.speech.stringValue = defaults.string(forKey: transcriptionKey) ?? ""
        endpoint.delegate = fields
        model.delegate = fields
        fields.speech.delegate = fields
        fields.refresh()
        form.accessoryView = fields
        form.window.initialFirstResponder = endpoint
        endpoint.nextKeyView = model
        model.nextKeyView = secret
        secret.nextKeyView = fields.speech
        let keychain = Keychain()
        defer { secret.stringValue = "" }
        while true {
            let action = form.runModal()
            if action.rawValue == 2002 {
                guard notice("清空本机配置？", "关闭唤醒并移除保存的地址和模型。钥匙串中的密钥会保留。", destructive: "清空配置") else { continue }
                for name in [endpointKey, modelKey, transcriptionKey, offlineKey, contextConsentKey] { defaults.removeObject(forKey: name) }
                return false
            }
            let removing = action.rawValue == 2001
            guard removing || action == .alertFirstButtonReturn || action == .alertThirdButtonReturn else { return nil }
            do {
                let wake = action == .alertFirstButtonReturn
                if !removing && offline.state == .on {
                    defaults.set(true, forKey: offlineKey)
                    defaults.removeObject(forKey:contextConsentKey)
                    return wake
                }
                let target = try Target(endpoint: endpoint.stringValue, model: model.stringValue,
                                        transcriptionModel: removing ? "" : fields.speech.stringValue)
                if removing {
                    guard notice("删除此接口和模型的密钥？", target.description + "\n仅删除这一项，操作无法撤销。", destructive: "删除密钥") else { continue }
                    let status = keychain.remove(target)
                    guard status == errSecSuccess || status == errSecItemNotFound else { throw Problem.keychain(status) }
                    secret.stringValue = ""
                    _ = notice(status == errSecSuccess ? "已删除密钥" : "未找到对应密钥", "地址和模型名保持不变。")
                    if saved(defaults)?.account == target.account { defaults.removeObject(forKey:contextConsentKey); return false }
                    continue
                }
                if wake && secret.stringValue.isEmpty { try keychain.checkBinding(target) }
                guard try saveKey(secret.stringValue, for: target, vault: keychain, allowReplace: {
                    notice("替换已有密钥？", target.description + "\n原密钥将被覆盖，无法撤销。", destructive: "替换密钥")
                }) else { continue }
                defaults.set(false, forKey: offlineKey)
                defaults.removeObject(forKey: transcriptionKey)
                for (key, value) in target.preferences { defaults.set(value, forKey: key) }
                if fields.context.state == .on && target.isKimi && target.transcriptionURL == nil {
                    defaults.set(target.wakeIdentity,forKey:contextConsentKey)
                } else { defaults.removeObject(forKey:contextConsentKey) }
                return wake
            } catch {
                _ = notice("未完成操作", error.localizedDescription)
            }
        }
    }
}
