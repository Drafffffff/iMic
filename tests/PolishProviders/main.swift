import Foundation
import XCTest

private final class PolishResponseProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

private final class HangingModelsProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var hosts = Set<String>()
    static var seen: Set<String> { lock.lock(); defer { lock.unlock() }; return hosts }
    static func reset() { lock.lock(); hosts.removeAll(); lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.hosts.insert(request.url!.host!); Self.lock.unlock()
    }
    override func stopLoading() {}
}

private enum ASRTestEndpoint { static let value = "wss://dashscope.aliyuncs.com/api-ws/v1/inference" }

final class PolishProviderTests: XCTestCase {
    private let raw = "帮我整理一下明天的会议安排，可以吗？"
    private let officialKey = "sk-official-test-secret"
    private let bailianKey = "sk-bailian-test-secret"
    private let customKey = "local.token+/=test"
    private var home: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        suite = "iMic.polish.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: home)
        PolishResponseProtocol.handler = nil
        DeepSeekClient.resetLegacyBailianFallbackCache()
    }

    private func response(content: String? = nil, reasoning: String? = nil, finish: String = "stop") throws -> Data {
        var message: [String: Any] = [:]
        if let content { message["content"] = content }
        if let reasoning { message["reasoning_content"] = reasoning }
        return try JSONSerialization.data(withJSONObject: ["choices": [["message": message, "finish_reason": finish]]])
    }

    func testOldPreferencesMigrateAndNewSelectionsSurviveReload() {
        XCTAssertEqual(DeepSeekConfiguration.options(in: defaults), .default)
        defaults.set("command", forKey: "polishOutput")
        XCTAssertTrue(DeepSeekConfiguration.options(in: defaults).isCommand)
        defaults.set("original", forKey: "polishOutput")
        XCTAssertEqual(DeepSeekConfiguration.options(in: defaults).output, .chinese)
        defaults.set("dubbed", forKey: "polishMode")
        defaults.set("sarcastic", forKey: "polishTone")
        defaults.set("japanese", forKey: "polishOutput")
        let options = DeepSeekConfiguration.options(in: defaults)
        XCTAssertEqual(options.mode, .dubbed)
        XCTAssertEqual(options.tone, .sarcastic)
        XCTAssertEqual(options.output, .japanese)
    }

    func testNewModesUseRealRequestAndResultPolicy() throws {
        for mode in PolishMode.allCases {
            let options = PolishOptions(output: .korean, mode: mode, tone: .moe)
            let request = try DeepSeekClient.request(text: raw, key: officialKey, model: "deepseek-flash",
                endpoint: PolishProvider.deepseek.defaultEndpoint, provider: .deepseek, options: options)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            XCTAssertEqual(body["temperature"] as? Double, options.temperature)
            XCTAssertEqual(body["top_p"] as? Double, options.topP)
        }
        let terminal = PolishOptions(output: .japanese, mode: .terminal, tone: .rant)
        XCTAssertEqual(DeepSeekClient.acceptedContent(data: try response(content: "ls -la"), status: 200,
            raw: "列出当前目录所有文件包括隐藏的", options: terminal), "ls -la")
        XCTAssertNil(DeepSeekClient.acceptedContent(data: try response(content: "ls\npwd"), status: 200,
            raw: "列出当前目录", options: terminal))
        XCTAssertEqual(DeepSeekClient.acceptedContent(data: try response(content: "今日劳甚，欲早归。"), status: 200,
            raw: "我今天实在是觉得特别特别疲惫，所以我想要比平时更早一点下班回去。",
            options: PolishOptions(mode: .classical)), "今日劳甚，欲早归。")
    }

    func testGlossaryOnlyExtendsSystemPrompt() throws {
        let options = PolishOptions(mode: .agent)
        func body(_ glossary: [String]?) throws -> [String: Any] {
            let request = glossary.map {
                try? DeepSeekClient.request(text: raw, key: officialKey, model: "deepseek-flash",
                    endpoint: PolishProvider.deepseek.defaultEndpoint, provider: .deepseek, options: options, glossary: $0)
            } ?? (try? DeepSeekClient.request(text: raw, key: officialKey, model: "deepseek-flash",
                    endpoint: PolishProvider.deepseek.defaultEndpoint, provider: .deepseek, options: options))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request?.httpBody)) as? [String: Any])
        }
        func system(_ body: [String: Any]) -> String? { ((body["messages"] as? [[String: Any]])?.first?["content"]) as? String }
        func user(_ body: [String: Any]) -> String? { ((body["messages"] as? [[String: Any]])?.last?["content"]) as? String }
        let legacy = try body(nil), empty = try body([]), withTerms = try body(["VoxChord"])
        // 空词库与旧调用逐字段一致。
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: empty, options: .sortedKeys),
                       try JSONSerialization.data(withJSONObject: legacy, options: .sortedKeys))
        XCTAssertEqual(system(empty), options.systemPrompt)
        XCTAssertEqual(system(withTerms), options.systemPrompt(glossary: ["VoxChord"]))
        XCTAssertTrue(system(withTerms)?.contains("<glossary>\nVoxChord\n</glossary>") == true)
        // 素材、温度等不变，词表只在 system 中。
        XCTAssertEqual(user(withTerms), user(empty))
        XCTAssertEqual(withTerms["temperature"] as? Double, empty["temperature"] as? Double)
    }

    func testExistingOfficialSettingsSurviveProviderRoundTrip() throws {
        defaults.set("deepseek", forKey: "polishProvider")
        defaults.set("existing-official-model", forKey: "deepseekModel")
        defaults.set(true, forKey: "deepseekEnabled")
        defaults.set("heavy", forKey: "deepseekStrength")
        defaults.set("email", forKey: "deepseekScenario")
        DeepSeekConfiguration.migrateDefaultProvider(in: defaults, hasDeepSeekKey: { true })
        let originalProvider = DeepSeekConfiguration.provider(in: defaults)
        XCTAssertEqual(originalProvider, .deepseek)
        let originalRequest = try DeepSeekClient.request(
            text: raw, key: officialKey,
            model: DeepSeekConfiguration.modelName(for: originalProvider, defaults: defaults),
            endpoint: DeepSeekConfiguration.endpoint(for: originalProvider, defaults: defaults),
            provider: originalProvider, options: .default
        )
        DeepSeekConfiguration.save(provider: .bailian, model: "deepseek-v4-pro", endpoint: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions", defaults: defaults)
        defaults.set(PolishProvider.bailian.rawValue, forKey: "polishProvider")
        DeepSeekConfiguration.save(provider: .custom, model: "local-model", endpoint: "http://127.0.0.1:1234/v1/chat/completions", defaults: defaults)
        defaults.set(PolishProvider.custom.rawValue, forKey: "polishProvider")
        defaults.set(originalProvider.rawValue, forKey: "polishProvider")
        let restored = try DeepSeekClient.request(
            text: raw, key: officialKey,
            model: DeepSeekConfiguration.modelName(for: DeepSeekConfiguration.provider(in: defaults), defaults: defaults),
            endpoint: DeepSeekConfiguration.endpoint(for: DeepSeekConfiguration.provider(in: defaults), defaults: defaults),
            provider: DeepSeekConfiguration.provider(in: defaults), options: .default
        )
        XCTAssertEqual(restored.url, originalRequest.url)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: restored.httpBody!) as? NSDictionary,
            try JSONSerialization.jsonObject(with: originalRequest.httpBody!) as? NSDictionary
        )
        XCTAssertTrue(defaults.bool(forKey: "deepseekEnabled"))
        XCTAssertEqual(defaults.string(forKey: "deepseekStrength"), "heavy")
        XCTAssertEqual(defaults.string(forKey: "deepseekScenario"), "email")
        XCTAssertEqual(DeepSeekConfiguration.modelName(for: .bailian, defaults: defaults), "deepseek-v4-pro")
        XCTAssertEqual(DeepSeekConfiguration.endpoint(for: .custom, defaults: defaults), "http://127.0.0.1:1234/v1/chat/completions")
    }

    func testBailianDefaultModelIs1214AndMigratesOnlyOldDefaultOnce() {
        XCTAssertEqual(PolishProvider.bailian.defaultModel, "deepseek-v4.1-flash-1214")
        XCTAssertEqual(DeepSeekConfiguration.model, "deepseek-flash")
        XCTAssertEqual(DeepSeekConfiguration.modelName(for: .bailian, defaults: defaults), "deepseek-v4.1-flash-1214")

        // Saved legacy default migrates to 1214.
        defaults.set("deepseek-v4.1-flash", forKey: PolishProvider.bailian.modelKey)
        DeepSeekConfiguration.migrateBailianDefaultModel(in: defaults)
        XCTAssertEqual(DeepSeekConfiguration.modelName(for: .bailian, defaults: defaults), "deepseek-v4.1-flash-1214")

        // If user explicitly sets legacy or custom model after migration, do not overwrite it again.
        defaults.set("deepseek-v4.1-flash", forKey: PolishProvider.bailian.modelKey)
        DeepSeekConfiguration.migrateBailianDefaultModel(in: defaults)
        XCTAssertEqual(DeepSeekConfiguration.modelName(for: .bailian, defaults: defaults), "deepseek-v4.1-flash")

        // Custom model is never overwritten even on first migration.
        let customSuite = "imic.polish.custom.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: customSuite)!
        defer { customDefaults.removePersistentDomain(forName: customSuite) }
        customDefaults.set("deepseek-v4-pro", forKey: PolishProvider.bailian.modelKey)
        DeepSeekConfiguration.migrateBailianDefaultModel(in: customDefaults)
        XCTAssertEqual(DeepSeekConfiguration.modelName(for: .bailian, defaults: customDefaults), "deepseek-v4-pro")
    }

    func testAcceptedContentHandlesSpokenSelfCorrection() {
        let raw = "帮我把明天的评审改到下午三点，啊不对不对，不不不，算了明天取消吧"
        let response = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"帮我把明天的评审取消吧。"}}]}"#.utf8)
        XCTAssertEqual(
            DeepSeekClient.acceptedContent(data: response, status: 200, raw: raw, options: PolishOptions(output: .chinese, mode: .agent)),
            "帮我把明天的评审取消吧。"
        )
    }

    func testPastedKeyCleanupPreservesStrictLiteralFormat() {
        for value in ["  \(bailianKey) ", "\t\r\n\(bailianKey)\r\n", "\"\(bailianKey)\"", "'\(bailianKey)'", "“\(bailianKey)”", "export DASHSCOPE_API_KEY='\(bailianKey)'\r\n", "DASHSCOPE_API_KEY = \"\(bailianKey)\"", " export\tDASHSCOPE_API_KEY=“\(bailianKey)” "] {
            XCTAssertEqual(ShellCredentials.clean(value), bailianKey)
            XCTAssertTrue(ShellCredentials.valid(ShellCredentials.clean(value)))
        }
        for value in ["export OTHER=\(bailianKey)", "sk-a;malicious", "sk-a\nInjected:header", "sk-a$(touch-file)", "'\(bailianKey)\"", "token-non-sk-key", "sk-a b c d e f"] {
            XCTAssertFalse(ShellCredentials.valid(ShellCredentials.clean(value)))
        }
    }

    private var dottedKey: String { "sk-ws-AAAA.BBBB.CCCC." + String(repeating: "Ab09+/", count: 15) + "==" }

    func testDottedKeySurvivesEveryCredentialAndBearerPath() throws {
        let key = dottedKey
        XCTAssertTrue(ShellCredentials.valid(key))
        XCTAssertTrue(PolishCredentials.valid(key, for: .bailian))
        for input in [key, "  \(key)\r\n", "'\(key)'", "\"\(key)\"", "“\(key)”", "export DASHSCOPE_API_KEY='\(key)'\r\n"] {
            XCTAssertEqual(ShellCredentials.clean(input), key)
        }
        // Test every supported shell file, including unquoted and quoted literal assignments.
        for (path, fish) in ShellCredentials.files {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            for literal in [key, "'\(key)'", "\"\(key)\""] {
                let assignment = fish ? "set -gx DASHSCOPE_API_KEY \(literal)" : "export DASHSCOPE_API_KEY=\(literal)"
                try Data((assignment + "\n").utf8).write(to: url)
                XCTAssertEqual(ShellCredentials(home: home).load(environment: [:]), key)
            }
            try FileManager.default.removeItem(at: url)
        }
        for name in PolishCredentials.names(for: .bailian) {
            XCTAssertEqual(PolishCredentials.load(for: .bailian, file: file, home: home, environment: [name: key]), key)
        }
        XCTAssertTrue(PolishCredentials.save(key, for: .bailian, file: file))
        XCTAssertEqual(PolishCredentials.load(for: .bailian, file: file, home: home, environment: [:]), key)
        let check = try XCTUnwrap(BailianKeyCheck.request(key: key, asrEndpoint: ASRTestEndpoint.value))
        let validation = try SettingsValidation.request(provider: .bailian, key: key,
            model: PolishProvider.bailian.defaultModel, endpoint: PolishProvider.bailian.defaultEndpoint)
        let polish = try DeepSeekClient.request(text: raw, key: key, model: PolishProvider.bailian.defaultModel,
            endpoint: PolishProvider.bailian.defaultEndpoint, provider: .bailian, options: .default)
        for request in [check, validation, polish] {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
        }
        let list = modelList(asr: false)
        let selected = try discover(key: key) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
            return (request.url!.host == BailianAddress.hosts[0] ? 200 : 401, list)
        }.get()
        XCTAssertEqual(selected.host, BailianAddress.hosts[0])
        XCTAssertFalse(selected.asrListed)
        XCTAssertTrue(selected.polishListed)
        XCTAssertTrue(selected.message.contains(L10n.text("The model list does not include the speech model. Access will be confirmed on first recognition.")))
    }

    func testKeyAlphabetRejectsInjectionAndBoundsLength() throws {
        for character in [" ", "\t", "\r", "\n", "\0", "\u{7f}", "'", "\"", "“", "\\", "$", "`", ";", "&", "|", "(", ")", ":", "é", "中"] {
            let invalid = dottedKey + character + "AAAA"
            XCTAssertFalse(ShellCredentials.valid(invalid))
            XCTAssertFalse(PolishCredentials.save(invalid, for: .bailian, file: file))
            XCTAssertNil(BailianKeyCheck.request(key: invalid, asrEndpoint: ASRTestEndpoint.value))
            XCTAssertThrowsError(try SettingsValidation.request(provider: .bailian, key: invalid,
                model: "model", endpoint: PolishProvider.bailian.defaultEndpoint))
            try Data("export DASHSCOPE_API_KEY='\(invalid)'\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
            XCTAssertNil(ShellCredentials(home: home).resolve(environment: [:]))
            XCTAssertNil(ShellCredentials(home: home).resolve(environment: ["DASHSCOPE_API_KEY": invalid]))
        }
        XCTAssertFalse(ShellCredentials.valid("sk-" + String(repeating: "A", count: 7)))
        XCTAssertTrue(ShellCredentials.valid("sk-" + String(repeating: "A", count: 8)))
        XCTAssertTrue(ShellCredentials.valid("sk-" + String(repeating: "A", count: 509)))
        XCTAssertFalse(ShellCredentials.valid("sk-" + String(repeating: "A", count: 510)))
        XCTAssertFalse(ShellCredentials.valid("xx-" + String(repeating: "A", count: 90)))
    }

    func testBailianAddressesShareOneAllowlistAndDeriveBothEndpoints() throws {
        let hosts = BailianAddress.hosts + ["ws-123.cn-beijing.maas.aliyuncs.com", "ws.ap-southeast-1.maas.aliyuncs.com", "trial.cn-beijing.maas.aliyuncs.com", "trial.ap-southeast-1.maas.aliyuncs.com", "trial.cn-hongkong.maas.aliyuncs.com"]
        for host in hosts {
            let base = "https://\(host)/compatible-mode/v1"
            XCTAssertEqual(try BailianAddress.baseHost(base), host)
            XCTAssertNotNil(SettingsValidation.asrURL(BailianAddress.asr(host)))
            XCTAssertNoThrow(try DeepSeekClient.validatedURL(provider: .bailian, model: "model", endpoint: BailianAddress.polish(host)))
            XCTAssertEqual(BailianKeyCheck.url(forASREndpoint: BailianAddress.asr(host))?.host, host)
        }
        for host in ["token-plan.cn-beijing.maas.aliyuncs.com", "coding.dashscope.aliyuncs.com", "evil.example", "dashscope.aliyuncs.com.evil.example", "trial.us-east-1.maas.aliyuncs.com", "-ws.cn-beijing.maas.aliyuncs.com", "a.b.cn-beijing.maas.aliyuncs.com", "ws..cn-beijing.maas.aliyuncs.com"] {
            XCTAssertThrowsError(try BailianAddress.baseHost("https://\(host)/compatible-mode/v1"))
            XCTAssertNil(SettingsValidation.asrURL(BailianAddress.asr(host)))
            XCTAssertNil(BailianKeyCheck.request(key: bailianKey, asrEndpoint: BailianAddress.asr(host)))
            XCTAssertThrowsError(try DeepSeekClient.validatedURL(provider: .bailian, model: "model", endpoint: BailianAddress.polish(host)))
        }
        for value in ["http://dashscope.aliyuncs.com/compatible-mode/v1", "https://dashscope.aliyuncs.com:444/compatible-mode/v1", "https://user:password@dashscope.aliyuncs.com/compatible-mode/v1", "https://dashscope.aliyuncs.com/other", "https://dashscope.aliyuncs.com/compatible-mode/v1?key=secret", "https://dashscope.aliyuncs.com/compatible-mode/v1#fragment"] {
            XCTAssertThrowsError(try BailianAddress.baseHost(value))
        }
        for value in ["wss://dashscope.aliyuncs.com:444/api-ws/v1/inference", "wss://user:password@dashscope.aliyuncs.com/api-ws/v1/inference", "wss://dashscope.aliyuncs.com/other"] {
            XCTAssertNil(SettingsValidation.asrURL(value))
            XCTAssertNil(BailianKeyCheck.request(key: bailianKey, asrEndpoint: value))
        }
        XCTAssertEqual(try BailianAddress.baseHost("https://dashscope.aliyuncs.com:443/compatible-mode/v1"), BailianAddress.hosts[0])
    }

    func testConsoleAddressFormsUseTheSameHostAndDerivedEndpoints() throws {
        // Synthetic workspace name only; no console-issued workspace ID.
        let hosts = BailianAddress.hosts + ["ws-synthetic.cn-beijing.maas.aliyuncs.com",
            "trial.ap-southeast-1.maas.aliyuncs.com"]
        let list = modelList()
        for host in hosts {
            for form in [host, "https://\(host)/compatible-mode/v1", "https://\(host)/api/v1"] {
                for suffix in ["", "/"] {
                    for (left, right) in [("", ""), (" \t\n", "\r\n ")] {
                        let input = left + form + suffix + right
                        let parsed = try BailianAddress.baseHost(input)
                        XCTAssertEqual(parsed, host)
                        XCTAssertEqual(BailianAddress.asr(parsed), "wss://\(host)/api-ws/v1/inference")
                        XCTAssertEqual(BailianAddress.polish(parsed), "https://\(host)/compatible-mode/v1/chat/completions")
                        let result = discover(base: input) { request in
                            XCTAssertEqual(request.url?.absoluteString, "https://\(host)/compatible-mode/v1/models")
                            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(self.bailianKey)")
                            return (200, list)
                        }
                        guard BailianAddress.supportsASR(host) else {
                            XCTAssertEqual(result, .failure(.unsupported(BailianAddress.title(BailianAddress.region(host)))))
                            continue
                        }
                        let selection = try result.get()
                        XCTAssertEqual(selection.host, host)
                        selection.apply(defaults)
                        XCTAssertEqual(defaults.string(forKey: "asrEndpoint"), BailianAddress.asr(host))
                        XCTAssertEqual(defaults.string(forKey: PolishProvider.bailian.endpointKey), BailianAddress.polish(host))
                    }
                }
            }
            for input in ["\(host):443/", "https://\(host):443/compatible-mode/v1/", "https://\(host):443/api/v1/"] {
                XCTAssertEqual(try BailianAddress.baseHost(input), host)
            }
        }
    }

    func testConsoleAddressesRejectUnsafeAuthoritiesSchemesAndPathsBeforeSendingKey() {
        let host = "ws-synthetic.cn-beijing.maas.aliyuncs.com"
        let invalid = [
            "evil.example", "evil.example/", "https://evil.example/api/v1",
            "\(host).evil.example", "https://\(host).evil.example/compatible-mode/v1",
            "synthetic-user@\(host)", "synthetic-user:synthetic-pass@\(host)/",
            "https://synthetic-user@\(host)/api/v1", "https://synthetic-user:synthetic-pass@\(host)/compatible-mode/v1",
            "http://\(host)/api/v1", "http://\(host)/compatible-mode/v1",
            "wss://\(host)/api/v1", "ws://\(host)/compatible-mode/v1",
            "\(host):80", "\(host):444", "https://\(host):444/api/v1",
            "https://\(host)", "https://\(host)/", "https://\(host)/other",
            "\(host)/api/v1", "\(host)/compatible-mode/v1", "\(host)//",
            "https://\(host)/api/v1/models", "https://\(host)/api/v1//",
            "https://\(host)/compatible-mode/v1/chat/completions", "https://\(host)/api%2Fv1",
            "https://\(host)/api/v1/../v1", "https://\(host)/api/v1?key=synthetic",
            "\(host)?query", "https://\(host)/api/v1#fragment", "\(host)#fragment",
            "https://\(host)/api/ v1", "ws-syn thetic.cn-beijing.maas.aliyuncs.com",
            "https://\(host)/api/\nv1", "https://\(host)/api/v1\u{0}",
            "token-plan.cn-beijing.maas.aliyuncs.com", "https://token-plan.cn-beijing.maas.aliyuncs.com/api/v1/",
            "coding.dashscope.aliyuncs.com/", "https://coding.dashscope.aliyuncs.com/api/v1"
        ]
        for input in invalid {
            let issue: BailianIssue = BailianAddress.isPlan(input) ? .plan : .address
            XCTAssertThrowsError(try BailianAddress.baseHost(input)) { XCTAssertEqual($0 as? BailianIssue, issue) }
            XCTAssertEqual(discover(base: input) { _ in
                XCTFail("Rejected console address must not receive a Key"); return (200, Data())
            }, .failure(issue))
        }
        XCTAssertThrowsError(try BailianAddress.baseHost(" \r\n "))
        XCTAssertTrue(BailianIssue.address.message.contains("/api/v1"))
        XCTAssertTrue(BailianIssue.address.message.contains("/compatible-mode/v1"))
        XCTAssertNotNil(SettingsValidation.asrURL(BailianAddress.asr(host)))
        XCTAssertNil(SettingsValidation.asrURL("ws://\(host)/api-ws/v1/inference"))
        XCTAssertNil(SettingsValidation.asrURL("https://\(host)/api-ws/v1/inference"))
    }

    func testActionableErrorsUseServiceCodeBeforeHTTPStatusAndNeverEchoBodies() throws {
        let cases: [(Int, String, BailianIssue, String)] = [
            (401,"InvalidApiKey",.invalidKey,"复制不完整"),
            (403,"InvalidApiKey",.invalidKey,"复制不完整"),
            (403,"AccessDenied",.permission,"qwen-audio-3.1-asr-flash-message"),
            (403,"Model.AccessDenied",.permission,"全部"),
            (403,"AccessDenied.IPRestriction",.ip,"出口 IP"),
            (403,"Arrearage",.billing,"实名认证并充值"),
            (403,"AllocationQuota.FreeTierOnly",.billing,"北京"),
            (403,"AccessDenied.Unpurchased",.activation,"开通"),
            (403,"Workspace.AccessDenied",.workspace,"Base URL"),
            (404,"WorkSpaceNotFound",.workspace,"自己的 Key"),
            (400,"DataInspectionFailed",.inspection,"重新录音"),
            (429,"Throttling.AllocationQuota",.quota,"稍后重试")]
        for (status,code,expected,fragment) in cases {
            XCTAssertEqual(BailianIssue.classify(status: status, code: code), expected)
            let data = try JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": "never-echo-this-secret"]])
            XCTAssertEqual(BailianIssue.response(status: status, data: data, error: nil), expected)
            XCTAssertFalse(expected.message.isEmpty, fragment); XCTAssertFalse(expected.message.contains("never-echo"))
        }
        XCTAssertEqual(BailianIssue.classify(status: 403, code: "access_denied", message: "Access denied by IP address restrictions."), .ip)
        XCTAssertEqual(BailianIssue.classify(error: URLError(.timedOut)), .network)
        XCTAssertTrue(BailianIssue.network.message.contains(L10n.text("Cannot connect to Model Studio. Check your network. Office networks may block Alibaba Cloud domains. Retry once connected.")))
        XCTAssertTrue(BailianIssue.unsupported("region").message.contains(L10n.text("This Key belongs to %@, which does not currently support VoxChord's speech model. Select Singapore in Model Studio and create a new Key.", "region")))
    }

    private func discover(key: String? = nil, base: String = "", timeout: TimeInterval = 1,
                          handler: @escaping (URLRequest) throws -> (Int, Data)) -> Result<BailianDiscovery.Selection, BailianIssue> {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [PolishResponseProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        PolishResponseProtocol.handler = handler
        let done = expectation(description: "discovery")
        var answer: Result<BailianDiscovery.Selection, BailianIssue>!
        var stages: [String] = []
        let operation = BailianDiscovery.start(key: key ?? bailianKey, baseURL: base, session: session, timeout: timeout,
            progress: { stages.append($0) }) { result in answer = result; done.fulfill() }
        wait(for: [done], timeout: 3)
        withExtendedLifetime(operation) {}
        if !stages.isEmpty { XCTAssertEqual(stages, [L10n.text("Detecting region…"), L10n.text("Checking model access…")]) }
        return answer
    }
    private func modelList(asr: Bool = true, polish: Bool = true) -> Data {
        let ids = (asr ? ["qwen-audio-3.1-asr-flash-message"] : []) + (polish ? ["deepseek-v4.1-flash-1214"] : [])
        return try! JSONSerialization.data(withJSONObject: ["data": ids.map { ["id": $0] }])
    }
    func testRegionDiscoveryUniqueSingaporeAlsoUpdatesPolishEndpoint() throws {
        let list = modelList()
        let result = discover { request in
            XCTAssertEqual(request.httpMethod, "GET"); XCTAssertNil(request.httpBody)
            XCTAssertTrue(BailianAddress.hosts.contains(request.url!.host!))
            XCTAssertEqual(request.url!.path, "/compatible-mode/v1/models")
            return (request.url!.host == BailianAddress.hosts[1] ? 200 : 401, list)
        }
        let selection = try result.get()
        XCTAssertEqual(selection.region, BailianAddress.title("ap-southeast-1")); XCTAssertTrue(selection.message.contains(L10n.text("Detected: %@.", BailianAddress.title("ap-southeast-1"))))
        selection.apply(defaults)
        XCTAssertEqual(defaults.string(forKey: "asrEndpoint"), BailianAddress.asr(BailianAddress.hosts[1]))
        XCTAssertEqual(defaults.string(forKey: PolishProvider.bailian.endpointKey), BailianAddress.polish(BailianAddress.hosts[1]))
    }
    func testAmbiguousAll401AndPlanHeuristicRequireEvidence() {
        let list = modelList()
        XCTAssertEqual(discover { _ in (200,list) }, .failure(.ambiguous))
        XCTAssertEqual(discover { _ in (401,Data()) }, .failure(.invalidKey))
        for key in ["sk-sp-fake-test-key", dottedKey] {
            XCTAssertEqual(discover(key: key) { _ in (401,Data()) }, .failure(key.hasPrefix("sk-sp-") ? .plan : .invalidKey))
            let valid = discover(key: key) { req in (req.url!.host == BailianAddress.hosts[0] ? 200 : 401, list) }
            XCTAssertNotNil(try? valid.get()) // Never reject a usable workspace key by prefix alone.
        }
    }
    func testUnsupportedRegionsAndPartialTimeoutsHaveSpecificOutcomes() {
        let list = modelList()
        for index in [2,3] {
            let result = discover { req in (req.url!.host == BailianAddress.hosts[index] ? 200 : 401,list) }
            XCTAssertEqual(result, .failure(.unsupported(BailianAddress.title(BailianAddress.regions[index]))))
        }
        let success = discover { req in
            if req.url!.host != BailianAddress.hosts[0] { throw URLError(.timedOut) }
            return (200,list)
        }
        XCTAssertNotNil(try? success.get())
        XCTAssertEqual(discover { _ in throw URLError(.notConnectedToInternet) }, .failure(.network))
        let denied = Data(#"{"code":"Arrearage"}"#.utf8)
        XCTAssertEqual(discover { req in (req.url!.host == BailianAddress.hosts[1] ? 403 : 401,denied) }, .failure(.billing))
    }
    func testModelListingIsNotProofOfASRPermissionAndMissingPolishDisablesIt() throws {
        let list = modelList(asr: false, polish: true)
        let selection = try discover { req in (req.url!.host == BailianAddress.hosts[0] ? 200 : 401,list) }.get()
        XCTAssertFalse(selection.asrListed); XCTAssertTrue(selection.message.contains(L10n.text("The model list does not include the speech model. Access will be confirmed on first recognition.")))
        let noPolish = modelList(asr: true, polish: false)
        let restricted = try discover { req in (req.url!.host == BailianAddress.hosts[0] ? 200 : 401,noPolish) }.get()
        restricted.apply(defaults)
        XCTAssertFalse(defaults.bool(forKey: "deepseekEnabled"))
        XCTAssertTrue(restricted.message.contains(L10n.text("This Key cannot use the polish model yet. You can enable it later in Settings.")))
        XCTAssertEqual(discover { req in (req.url!.host == BailianAddress.hosts[0] ? 200 : 401,Data("not-json".utf8)) }, .failure(.service(200)))
    }

    func testDiscoveryAcceptsLegacyBailianAliasWhen1214SnapshotNotListed() throws {
        let legacyOnly = try JSONSerialization.data(withJSONObject: [
            "data": [
                ["id": "qwen-audio-3.1-asr-flash-message"],
                ["id": DeepSeekConfiguration.legacyBailianModel]
            ]
        ])
        let selection = try discover { req in (req.url!.host == BailianAddress.hosts[0] ? 200 : 401, legacyOnly) }.get()
        XCTAssertTrue(selection.polishListed)
        XCTAssertEqual(selection.polishModel, DeepSeekConfiguration.legacyBailianModel)
        selection.apply(defaults)
        XCTAssertEqual(DeepSeekConfiguration.modelName(for: .bailian, defaults: defaults), DeepSeekConfiguration.legacyBailianModel)
    }

    func testBailian1214AutomaticallyFallsBackToLegacyModelOn404OrModelPermissionError() throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PolishResponseProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var requestedModels: [String] = []
        PolishResponseProtocol.handler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let bodyData = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open()
                defer { stream.close() }
                var collected = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    collected.append(buffer, count: read)
                }
                return collected
            } ?? Data()
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let model = json?["model"] as? String ?? ""
            requestedModels.append(model)
            if model == PolishProvider.bailian.defaultModel {
                return (404, Data(#"{"error":{"code":"ModelNotFound","message":"model not found"}}"#.utf8))
            }
            return (200, try self.response(content: "帮我整理一下明天的会议安排，可以吗？"))
        }

        let done = expectation(description: "bailian fallback")
        var polishedOut: String?
        var failureOut: CloudFailure?
        DeepSeekClient.polish(
            text: raw, key: bailianKey, model: PolishProvider.bailian.defaultModel,
            endpoint: PolishProvider.bailian.defaultEndpoint, provider: .bailian, options: .default,
            session: session, failure: { failureOut = $0 }
        ) { result in
            polishedOut = result
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        XCTAssertEqual(requestedModels, [PolishProvider.bailian.defaultModel, DeepSeekConfiguration.legacyBailianModel])
        XCTAssertEqual(polishedOut, "帮我整理一下明天的会议安排，可以吗？")
        XCTAssertNil(failureOut)

        // Second request with the same key & endpoint reuses the cached legacy model without an extra 404 round-trip.
        let done2 = expectation(description: "bailian cached fallback")
        var polishedOut2: String?
        DeepSeekClient.polish(
            text: raw, key: bailianKey, model: PolishProvider.bailian.defaultModel,
            endpoint: PolishProvider.bailian.defaultEndpoint, provider: .bailian, options: .default,
            session: session
        ) { result in
            polishedOut2 = result
            done2.fulfill()
        }
        wait(for: [done2], timeout: 3)
        XCTAssertEqual(requestedModels, [
            PolishProvider.bailian.defaultModel,
            DeepSeekConfiguration.legacyBailianModel,
            DeepSeekConfiguration.legacyBailianModel
        ])
        XCTAssertEqual(polishedOut2, "帮我整理一下明天的会议安排，可以吗？")

        // A different key or endpoint does NOT inherit the cached fallback and still tries 1214 first.
        XCTAssertEqual(
            DeepSeekClient.effectiveModel(
                provider: .bailian, model: PolishProvider.bailian.defaultModel,
                endpoint: PolishProvider.bailian.defaultEndpoint, key: "sk-another-bailian-key"
            ),
            PolishProvider.bailian.defaultModel
        )
        XCTAssertEqual(
            DeepSeekClient.effectiveModel(
                provider: .bailian, model: PolishProvider.bailian.defaultModel,
                endpoint: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions", key: bailianKey
            ),
            PolishProvider.bailian.defaultModel
        )

        // Does NOT fall back on HTTP 401 invalid API key or custom models.
        XCTAssertFalse(DeepSeekClient.shouldFallbackToLegacyBailianModel(
            provider: .bailian, model: PolishProvider.bailian.defaultModel, status: 401,
            data: Data(#"{"error":{"code":"InvalidApiKey"}}"#.utf8), error: nil
        ))
        XCTAssertFalse(DeepSeekClient.shouldFallbackToLegacyBailianModel(
            provider: .bailian, model: "deepseek-v4-pro", status: 404,
            data: Data(#"{"error":{"code":"ModelNotFound"}}"#.utf8), error: nil
        ))
        XCTAssertFalse(DeepSeekClient.shouldFallbackToLegacyBailianModel(
            provider: .bailian, model: PolishProvider.bailian.defaultModel, status: 403,
            data: Data(#"{"error":{"code":"Arrearage"}}"#.utf8), error: nil
        ))
        XCTAssertTrue(DeepSeekClient.shouldFallbackToLegacyBailianModel(
            provider: .bailian, model: PolishProvider.bailian.defaultModel, status: 403,
            data: Data(#"{"error":{"code":"Model.AccessDenied"}}"#.utf8), error: nil
        ))
    }
    func testManualWorkspaceTrialAndRejectedBaseNeverLeakCredentials() throws {
        let list = modelList()
        for host in ["ws-123.cn-beijing.maas.aliyuncs.com", "trial.ap-southeast-1.maas.aliyuncs.com"] {
            let answer = discover(base: "https://\(host)/compatible-mode/v1") { req in
                XCTAssertEqual(req.url!.host,host); return (200,list)
            }
            XCTAssertEqual(try answer.get().host,host)
        }
        for base in ["https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1", "https://coding.dashscope.aliyuncs.com/v1", "https://evil.example/compatible-mode/v1"] {
            let answer = discover(base: base) { _ in XCTFail("Must not send key"); return (200,list) }
            XCTAssertEqual(answer,.failure(BailianAddress.isPlan(base) ? .plan : .address))
        }
    }
    func testBailianPolishUsesSameIPAndBillingErrorsAsRecognition() {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [PolishResponseProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        for (body, expected) in [(#"{"error":{"code":"access_denied","message":"Access denied by IP address restrictions."}}"#, BailianIssue.ip),
                                 (#"{"code":"Arrearage","message":"never-echo-this"}"#, .billing)] {
            PolishResponseProtocol.handler = { _ in (403,Data(body.utf8)) }
            let done = expectation(description: "polish error")
            var issue: CloudFailure?
            DeepSeekClient.polish(text: raw, key: bailianKey, model: PolishProvider.bailian.defaultModel,
                endpoint: PolishProvider.bailian.defaultEndpoint, provider: .bailian, options: .default,
                session: session, failure: { issue = $0 }) { result in
                    XCTAssertNil(result); XCTAssertEqual(issue,.bailian(expected)); done.fulfill()
                }
            wait(for: [done], timeout: 2)
        }
    }
    func testDiscoveryDeadlineAndCancellation() {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [HangingModelsProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        HangingModelsProtocol.reset()
        let done = expectation(description: "deadline")
        let start = Date()
        let operation = BailianDiscovery.start(key: bailianKey, session: session, timeout: 0.08) { result in
            XCTAssertEqual(result,.failure(.network)); XCTAssertLessThan(Date().timeIntervalSince(start),0.5); done.fulfill()
        }
        wait(for: [done], timeout: 1); withExtendedLifetime(operation) {}
        XCTAssertEqual(HangingModelsProtocol.seen, Set(BailianAddress.hosts), "All four requests start concurrently, even when every endpoint hangs")
        let canceled = expectation(description: "cancelled generations never complete"); canceled.isInverted = true
        let next = BailianDiscovery.start(key: bailianKey, session: session, timeout: 0.03) { _ in canceled.fulfill() }
        next.cancel(); wait(for: [canceled], timeout: 0.1)
    }
    func testValidationRedirectPolicyRejectsEveryRedirect() {
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/models")!)
        let policy = BailianRedirectPolicy()
        for host in ["evil.example", "dashscope.aliyuncs.com"] {
            var called = false
            policy.urlSession(session, task: task, willPerformHTTPRedirection: HTTPURLResponse(url: task.originalRequest!.url!, statusCode: 302, httpVersion: nil, headerFields: nil)!, newRequest: URLRequest(url: URL(string: "https://\(host)/")!)) { redirected in
                called = true; XCTAssertNil(redirected)
            }
            XCTAssertTrue(called)
        }
    }

    private var file: CredentialFile { CredentialFile(url: home.appendingPathComponent("Support/credentials.json")) }

    func testNewInstallsDefaultToBailianPolish() {
        XCTAssertEqual(DeepSeekConfiguration.provider(in: defaults), .bailian)
        DeepSeekConfiguration.migrateDefaultProvider(in: defaults, hasDeepSeekKey: { false })
        XCTAssertEqual(defaults.string(forKey: "polishProvider"), "bailian")
        defaults.removeObject(forKey: "polishProvider")
        DeepSeekConfiguration.migrateDefaultProvider(in: defaults, hasDeepSeekKey: { true })
        XCTAssertEqual(DeepSeekConfiguration.provider(in: defaults), .bailian)
        // An explicit choice is never rewritten.
        defaults.set("custom", forKey: "polishProvider")
        DeepSeekConfiguration.migrateDefaultProvider(in: defaults, hasDeepSeekKey: { true })
        XCTAssertEqual(DeepSeekConfiguration.provider(in: defaults), .custom)
    }

    func testPolishEnabledDefaultUsesBailianKeyAndPreservesSavedChoice() {
        XCTAssertFalse(DeepSeekConfiguration.enabled(in: defaults, hasBailianKey: { false }))
        XCTAssertTrue(DeepSeekConfiguration.enabled(in: defaults, hasBailianKey: { true }))
        defaults.set(false, forKey: "deepseekEnabled")
        XCTAssertFalse(DeepSeekConfiguration.enabled(in: defaults, hasBailianKey: { true }))
        defaults.set(true, forKey: "deepseekEnabled")
        XCTAssertTrue(DeepSeekConfiguration.enabled(in: defaults, hasBailianKey: { false }))
    }

    func testSettingsVerificationRequestsAndRecognitionHostBoundary() throws {
        let request = try SettingsValidation.request(provider: .bailian, key: bailianKey,
            model: "configured-model", endpoint: PolishProvider.bailian.defaultEndpoint)
        XCTAssertEqual(request.url?.absoluteString, "https://dashscope.aliyuncs.com/compatible-mode/v1/models")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(bailianKey)")
        XCTAssertNotNil(SettingsValidation.asrURL(ASRTestEndpoint.value))
        for endpoint in ["wss://other.example/api-ws/v1/inference", "wss://dashscope.aliyuncs.com/api-ws/v1/inference?key=secret", "wss://user@dashscope.aliyuncs.com/api-ws/v1/inference", "ws://dashscope.aliyuncs.com/api-ws/v1/inference"] {
            XCTAssertNil(SettingsValidation.asrURL(endpoint))
        }
        XCTAssertThrowsError(try SettingsValidation.request(provider: .deepseek, key: officialKey,
            model: "test", endpoint: "https://other.example/chat/completions"))
        for status in [401] {
            if case .failure(.rejected) = SettingsValidation.classify(status: status, error: nil) {} else { XCTFail("Must reject invalid credentials") }
        }
        if case .failure(.http(302)) = SettingsValidation.classify(status: 302, error: nil) {} else { XCTFail("Redirects are not validation") }
    }

    func testProviderCredentialStoresStaySeparateInAppFile() throws {
        XCTAssertTrue(PolishCredentials.save(officialKey, for: .deepseek, file: file))
        XCTAssertTrue(PolishCredentials.save(bailianKey, for: .bailian, file: file))
        XCTAssertTrue(PolishCredentials.save(customKey, for: .custom, file: file))
        XCTAssertEqual(PolishCredentials.resolve(for: .deepseek, file: file, home: home, environment: [:]),
                       ResolvedCredential(key: officialKey, source: .app))
        XCTAssertEqual(PolishCredentials.load(for: .bailian, file: file, home: home, environment: [:]), bailianKey)
        XCTAssertEqual(PolishCredentials.load(for: .custom, file: file, home: home, environment: [:]), customKey)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let directory = try FileManager.default.attributesOfItem(atPath: file.url.deletingLastPathComponent().path)
        XCTAssertEqual((directory[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertTrue(PolishCredentials.save("sk-updated-official-key", for: .deepseek, file: file))
        XCTAssertEqual(PolishCredentials.load(for: .bailian, file: file, home: home, environment: [:]), bailianKey)
        XCTAssertEqual(PolishCredentials.load(for: .custom, file: file, home: home, environment: [:]), customKey)
        XCTAssertTrue(PolishCredentials.save("", for: .custom, file: file))
        XCTAssertTrue(PolishCredentials.load(for: .custom, file: file, home: home, environment: [:]).isEmpty)
        XCTAssertEqual(PolishCredentials.load(for: .bailian, file: file, home: home, environment: [:]), bailianKey)
        XCTAssertFalse(PolishCredentials.save("not-a-key", for: .bailian, file: file))
        // iMic never writes shell startup files.
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".zshrc").path))
    }

    func testAppFileWinsThenEnvironmentThenShellFiles() throws {
        let shellKey = "sk-shell-test-secret"
        let envKey = "sk-env-test-secret"
        try Data("export DASHSCOPE_API_KEY='\(shellKey)'\n".utf8).write(to: home.appendingPathComponent(".zprofile"))
        XCTAssertEqual(PolishCredentials.resolve(for: .bailian, file: file, home: home, environment: [:]),
                       ResolvedCredential(key: shellKey, source: .shell(path: "~/.zprofile", name: "DASHSCOPE_API_KEY")))
        XCTAssertEqual(PolishCredentials.resolve(for: .bailian, file: file, home: home, environment: ["BAILIAN_API_KEY": envKey]),
                       ResolvedCredential(key: envKey, source: .environment("BAILIAN_API_KEY")))
        XCTAssertTrue(PolishCredentials.save(bailianKey, for: .bailian, file: file))
        XCTAssertEqual(PolishCredentials.resolve(for: .bailian, file: file, home: home, environment: ["BAILIAN_API_KEY": envKey]),
                       ResolvedCredential(key: bailianKey, source: .app))
        // Removing iMic's copy falls back to the external key and never edits it.
        XCTAssertTrue(PolishCredentials.save("", for: .bailian, file: file))
        XCTAssertEqual(PolishCredentials.resolve(for: .bailian, file: file, home: home, environment: [:])?.source,
                       .shell(path: "~/.zprofile", name: "DASHSCOPE_API_KEY"))
        let fish = home.appendingPathComponent(".config/fish")
        try FileManager.default.createDirectory(at: fish, withIntermediateDirectories: true)
        try Data("set -gx DEEPSEEK_API_KEY \(officialKey)\n".utf8).write(to: fish.appendingPathComponent("config.fish"))
        XCTAssertEqual(PolishCredentials.load(for: .deepseek, file: file, home: home, environment: [:]), officialKey)
    }

    func testBailianEnvironmentKeyCannotFillOtherProviderCredentials() {
        let environment = ["BAILIAN_API_KEY": bailianKey, "DASHSCOPE_API_KEY": bailianKey]
        XCTAssertEqual(PolishCredentials.load(for: .bailian, file: file, home: home, environment: environment), bailianKey)
        XCTAssertTrue(PolishCredentials.load(for: .deepseek, file: file, home: home, environment: environment).isEmpty)
        XCTAssertTrue(PolishCredentials.load(for: .custom, file: file, home: home, environment: environment).isEmpty)
    }

    func testBailianKeyCheckUsesRecognitionHostAndClassifiesResponses() throws {
        let request = try XCTUnwrap(BailianKeyCheck.request(
            key: bailianKey, asrEndpoint: "wss://ws-1.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference"))
        XCTAssertEqual(request.url?.absoluteString, "https://ws-1.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/models")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(bailianKey)")
        XCTAssertNil(request.httpBody)
        XCTAssertNil(BailianKeyCheck.request(key: "bad key", asrEndpoint: ASRTestEndpoint.value))
        XCTAssertNil(BailianKeyCheck.request(key: bailianKey, asrEndpoint: "https://dashscope.aliyuncs.com"))
        XCTAssertEqual(BailianKeyCheck.classify(status: 200), .valid)
        XCTAssertEqual(BailianKeyCheck.classify(status: 401), .rejected)
        XCTAssertEqual(BailianKeyCheck.classify(status: 403), .rejected)
        XCTAssertEqual(BailianKeyCheck.classify(status: 503), .unreachable(L10n.text("Model Studio returned HTTP %@", L10n.argument(503))))

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PolishResponseProtocol.self]
        let session = URLSession(configuration: configuration)
        PolishResponseProtocol.handler = { _ in (401, Data("{}".utf8)) }
        let done = expectation(description: "check")
        BailianKeyCheck.run(key: bailianKey, asrEndpoint: ASRTestEndpoint.value, session: session) { result in
            XCTAssertEqual(result, .rejected)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testExecutableShellAssignmentIsNeverReadAsCredential() throws {
        let marker = home.appendingPathComponent("must-not-exist")
        let text = "export DEEPSEEK_API_KEY=\"$(touch \(marker.path))\"\n"
        try Data(text.utf8).write(to: home.appendingPathComponent(".zshrc"))
        XCTAssertTrue(PolishCredentials.load(for: .deepseek, file: file, home: home, environment: [:]).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(PolishCredentials.valid("token\nInjected: header", for: .custom))
        XCTAssertFalse(PolishCredentials.valid("token'escape", for: .custom))
    }


    func testInvalidAndPlaintextRemoteEndpointsAreRejectedBeforeRequest() throws {
        for endpoint in ["", "https://service.example/v1", "http://service.example/v1/chat/completions", "http://127.0.0.1.example/v1/chat/completions", "https://user:secret@service.example/v1/chat/completions", "https://service.example/v1/chat/completions?key=secret", "https://{workspace}.example/v1/chat/completions"] {
            XCTAssertThrowsError(try DeepSeekClient.request(text: raw, key: customKey, model: "local", endpoint: endpoint, provider: .custom, options: .default))
        }
        for endpoint in ["http://127.0.0.1:1234/v1/chat/completions", "http://[::1]:1234/v1/chat/completions"] {
            let request = try DeepSeekClient.request(text: raw, key: customKey, model: "local", endpoint: endpoint, provider: .custom, options: .default)
            XCTAssertEqual(request.url?.scheme, "http")
        }
        for provider in [PolishProvider.deepseek, .bailian] {
            XCTAssertThrowsError(try DeepSeekClient.request(text: raw, key: officialKey, model: "model", endpoint: "https://other.example/v1/chat/completions", provider: provider, options: .default))
        }
        XCTAssertThrowsError(try DeepSeekClient.request(text: raw, key: customKey, model: "", endpoint: "https://service.example/v1/chat/completions", provider: .custom, options: .default))
        XCTAssertThrowsError(try DeepSeekClient.request(text: raw, key: "", model: "local", endpoint: "https://service.example/v1/chat/completions", provider: .custom, options: .default))
    }

    func testResponseUsesOnlyFinalContentAndRetainsSafetyPolicy() throws {
        XCTAssertEqual(DeepSeekClient.acceptedContent(data: try response(content: raw, reasoning: "private thought"), status: 200, raw: raw), raw)
        XCTAssertNil(DeepSeekClient.acceptedContent(data: try response(reasoning: raw), status: 200, raw: raw))
        XCTAssertNil(DeepSeekClient.acceptedContent(data: try response(content: "<think>private thought</think>" + raw), status: 200, raw: raw))
        XCTAssertNil(DeepSeekClient.acceptedContent(data: try response(content: "好的，我已经安排好了。"), status: 200, raw: raw))
        XCTAssertNil(DeepSeekClient.acceptedContent(data: try response(content: raw, finish: "length"), status: 200, raw: raw))
        XCTAssertNil(DeepSeekClient.acceptedContent(data: try response(content: raw), status: 401, raw: raw))
        XCTAssertNil(DeepSeekClient.acceptedContent(data: Data("bad json".utf8), status: 200, raw: raw))
    }

    func testCommandOutputStripsWrappersButRejectsMultipleLines() throws {
        let spoken = "切到 main 分支然后拉最新代码"
        for content in ["git switch main && git pull", "`git switch main && git pull`",
                        "$ git switch main && git pull", "```zsh\ngit switch main && git pull\n```"] {
            XCTAssertEqual(DeepSeekClient.acceptedContent(
                data: try response(content: content), status: 200, raw: spoken, output: .command),
                "git switch main && git pull", content)
        }
        XCTAssertEqual(DeepSeekClient.cleanCommand("echo `date`"), "echo `date`")
        XCTAssertNil(DeepSeekClient.acceptedContent(
            data: try response(content: "git switch main\ngit pull"), status: 200, raw: spoken, output: .command))
        XCTAssertNil(DeepSeekClient.acceptedContent(
            data: try response(content: "```\ngit switch main\ngit pull\n```"), status: 200, raw: spoken, output: .command))
    }

    func testRequestUsesOutputSpecificPrompt() throws {
        for output in [PolishOutput.english, .command] {
            let request = try DeepSeekClient.request(
                text: "列出当前目录", key: "sk-test-1234567890", model: "deepseek-flash",
                endpoint: PolishProvider.deepseek.defaultEndpoint, provider: .deepseek,
                options: PolishOptions(output: output))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            XCTAssertEqual(messages.first?["content"], PolishOptions(output: output).systemPrompt)
        }
    }

    func testEmptyToolMetadataAcceptsTextButActualToolCallsAreRejected() throws {
        for toolCalls in [NSNull(), []] as [Any] {
            let object: [String: Any] = ["choices": [[
                "finish_reason": "stop",
                "message": ["content": raw, "tool_calls": toolCalls, "function_call": NSNull()]
            ]]]
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertEqual(DeepSeekClient.acceptedContent(data: data, status: 200, raw: raw), raw)
        }
        for metadata: [String: Any] in [
            ["tool_calls": [["id": "call-1", "type": "function"]]],
            ["function_call": ["name": "perform_action", "arguments": "{}"]]
        ] {
            let message = metadata.merging(["content": raw]) { _, content in content }
            let data = try JSONSerialization.data(withJSONObject: [
                "choices": [["finish_reason": "stop", "message": message]]
            ])
            XCTAssertNil(DeepSeekClient.acceptedContent(data: data, status: 200, raw: raw))
        }
    }

    func testClientFallsBackOnHTTPAndNetworkFailure() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PolishResponseProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for outcome in [401, 403, 503, -1] {
            let done = expectation(description: "polish \(outcome)")
            let data = try response(content: raw)
            PolishResponseProtocol.handler = { _ in
                if outcome == -1 { throw URLError(.notConnectedToInternet) }
                return (outcome, data)
            }
            var failure: CloudFailure?
            DeepSeekClient.polish(text: raw, key: customKey, model: "custom", endpoint: "https://custom.example/v1/chat/completions", provider: .custom, options: .default, session: session, failure: { failure = $0 }) { result in
                XCTAssertEqual(failure, outcome == 401 || outcome == 403 ? .key : outcome == -1 ? .network : .service)
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertNil(result)
                done.fulfill()
            }
            wait(for: [done], timeout: 3)
        }
    }

    func testSegmenterSplitsAtSentenceBoundariesAndJoinsCleanly() {
        let short = "嗯，今天先把接口联调做完。"
        XCTAssertEqual(PolishSegmenter.split(short, maxChars: 60), [short])

        let first = "嗯，那个，我们今天先把语音识别的长句分段问题彻底梳理清楚，然后确认一下日志里的时间线。"
        let second = "另外呢，就是客户端在四十多秒轮换的时候，不能把已经显示出来的文字截断。"
        let third = "最后再把兼容模式的退格节流和自动发布流程全部验证一遍。"
        let combined = first + second + third
        let segments = PolishSegmenter.split(combined, maxChars: 60)
        XCTAssertGreaterThanOrEqual(segments.count, 2)
        XCTAssertTrue(segments.allSatisfy { $0.count <= 160 })
        XCTAssertEqual(PolishSegmenter.join(segments), combined)
        XCTAssertEqual(PolishSegmenter.join(["hello", "world"]), "hello world")
        XCTAssertEqual(PolishSegmenter.join(["前半段。", "后半段。"]), "前半段。后半段。")
    }

    func testPolishLongPolishesAllSegmentsInOrderAndRetriesTransientFailure() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PolishResponseProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let part1 = "嗯，那个，今天我们要先把前面的语音识别和分段逻辑全部检查一遍，确认没有遗漏。"
        let part2 = "然后呢，就是后面的润色流程也要并行处理，把所有的语气词都清理干净。"
        let longText = part1 + part2

        let lock = NSLock()
        var firstSegmentAttempts = 0
        var requestCount = 0

        PolishResponseProtocol.handler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let bodyData = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open()
                defer { stream.close() }
                var collected = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    collected.append(buffer, count: read)
                }
                return collected
            } ?? Data()
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let messages = json?["messages"] as? [[String: Any]]
            let userContent = messages?.last?["content"] as? String ?? ""
            lock.lock()
            requestCount += 1
            let isPart1 = userContent.contains("前面的语音识别")
            if isPart1 { firstSegmentAttempts += 1 }
            let attempt = firstSegmentAttempts
            lock.unlock()

            if isPart1 && attempt == 1 {
                return (503, try self.response(content: "error"))
            }
            if isPart1 {
                return (200, try self.response(content: "今天我们先检查前面的语音识别和分段逻辑，确认没有遗漏。"))
            } else {
                return (200, try self.response(content: "后面的润色流程并行处理，把所有语气词都清理干净。"))
            }
        }

        let done = expectation(description: "segmented polish")
        var polishedOut: String?
        var failureOut: CloudFailure?
        DeepSeekClient.polishLong(
            text: longText, key: customKey, model: "custom",
            endpoint: "https://custom.example/v1/chat/completions",
            provider: .custom, options: .default,
            segmentLimit: 45, session: session,
            failure: { failureOut = $0 }
        ) { result in
            polishedOut = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertNil(failureOut)
        XCTAssertEqual(
            polishedOut,
            "今天我们先检查前面的语音识别和分段逻辑，确认没有遗漏。后面的润色流程并行处理，把所有语气词都清理干净。"
        )
        XCTAssertEqual(firstSegmentAttempts, 2)
        XCTAssertEqual(requestCount, 3)
    }

    func testPolishLongDoesNotReturnHalfPolishedTextWhenAnySegmentFailsTwice() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PolishResponseProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let part1 = "嗯，那个，这是第一段很长的口述内容，里面有很多语气词需要润色处理干净。"
        let part2 = "然后呢，这是第二段很长的口述内容，如果第一段失败了不能只返回半段润色。"
        let longText = part1 + part2

        PolishResponseProtocol.handler = { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            let bodyData = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open()
                defer { stream.close() }
                var collected = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    collected.append(buffer, count: read)
                }
                return collected
            } ?? Data()
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let messages = json?["messages"] as? [[String: Any]]
            let userContent = messages?.last?["content"] as? String ?? ""
            if userContent.contains("第一段") {
                return (503, try self.response(content: "fail"))
            }
            return (200, try self.response(content: "这是第二段内容，如果第一段失败不能只返回半段润色。"))
        }

        let done = expectation(description: "segmented polish fallback")
        var polishedOut: String? = "sentinel"
        var failureOut: CloudFailure?
        DeepSeekClient.polishLong(
            text: longText, key: customKey, model: "custom",
            endpoint: "https://custom.example/v1/chat/completions",
            provider: .custom, options: .default,
            segmentLimit: 40, session: session,
            failure: { failureOut = $0 }
        ) { result in
            polishedOut = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertNil(polishedOut)
        XCTAssertEqual(failureOut, .service)
    }

    func testLongPolishScalesTimeoutAndMaxTokensWithoutSplittingTerminalCommands() throws {
        let longText = String(repeating: "嗯，这是一句用于测试超长语音润色分段与动态超时的完整句子。", count: 25)
        XCTAssertGreaterThan(DeepSeekClient.hardDeadline(for: longText, options: .default), 10)
        XCTAssertGreaterThan(DeepSeekClient.requestTimeout(for: longText), 10)
        let req = try DeepSeekClient.request(
            text: longText, key: customKey, model: "custom",
            endpoint: "https://custom.example/v1/chat/completions",
            provider: .custom, options: .default
        )
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as? [String: Any])
        XCTAssertGreaterThan(body["max_tokens"] as? Int ?? 0, 2048)

        let terminal = PolishOptions(mode: .terminal)
        XCTAssertEqual(
            DeepSeekClient.hardDeadline(for: longText, options: terminal),
            DeepSeekClient.requestTimeout(for: longText)
        )
    }
}

let suite = XCTestSuite(forTestCaseClass: PolishProviderTests.self)
suite.run()
guard let result = suite.testRun, result.executionCount > 0 else {
    fatalError("未发现润色来源行为测试")
}
exit(result.totalFailureCount == 0 ? 0 : 1)
