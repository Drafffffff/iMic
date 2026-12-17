import CryptoKit
import Foundation

/// All preview actions use an isolated domain. Credentials remain in the existing store.
enum MacPreferences {
    static let defaults: UserDefaults = {
        guard ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ui-preview=") }) else { return .standard }
        let value = UserDefaults(suiteName: "iMic.preview.\(UUID().uuidString)")!
        value.set(true, forKey: "deepseekEnabled")
        value.set("bailian", forKey: "polishProvider")
        return value
    }()
}


enum PolishProvider: String, CaseIterable {
    case bailian, deepseek, custom

    var title: String {
        switch self {
        case .deepseek: return L10n.text("DeepSeek API")
        case .bailian: return L10n.text("Model Studio (recommended)")
        case .custom: return L10n.text("Custom OpenAI-compatible service")
        }
    }

    var defaultModel: String {
        switch self {
        case .deepseek: return DeepSeekConfiguration.model
        case .bailian: return "deepseek-v4.1-flash-1214"
        case .custom: return ""
        }
    }

    var defaultEndpoint: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com/chat/completions"
        case .bailian: return "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        case .custom: return ""
        }
    }

    var modelKey: String { self == .deepseek ? "deepseekModel" : "polish.\(rawValue).model" }
    var endpointKey: String { "polish.\(rawValue).endpoint" }
}

enum DeepSeekConfiguration {
    static let model = "deepseek-flash"
    static let legacyBailianModel = "deepseek-v4.1-flash"
    private static let bailianModelMigrationKey = "polishBailianModelVersion"
    static var provider: PolishProvider { provider(in: MacPreferences.defaults) }
    static func provider(in defaults: UserDefaults) -> PolishProvider {
        defaults.string(forKey: "polishProvider").flatMap(PolishProvider.init(rawValue:)) ?? .bailian
    }
    /// A missing saved choice always adopts Bailian, independent of legacy credentials.
    static func migrateDefaultProvider(in defaults: UserDefaults = MacPreferences.defaults, hasDeepSeekKey _: () -> Bool) {
        guard defaults.string(forKey: "polishProvider") == nil else { return }
        defaults.set(PolishProvider.bailian.rawValue, forKey: "polishProvider")
    }
    /// One-time migration from the previous Bailian default (`deepseek-v4.1-flash`) to `1214`.
    /// Custom models chosen by the user are left untouched.
    static func migrateBailianDefaultModel(in defaults: UserDefaults = MacPreferences.defaults) {
        guard defaults.integer(forKey: bailianModelMigrationKey) < 1 else { return }
        if let saved = defaults.string(forKey: PolishProvider.bailian.modelKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           saved == legacyBailianModel {
            defaults.set(PolishProvider.bailian.defaultModel, forKey: PolishProvider.bailian.modelKey)
        }
        defaults.set(1, forKey: bailianModelMigrationKey)
    }
    static var enabled: Bool {
        enabled(in: MacPreferences.defaults, hasBailianKey: { MicCredentials.resolve() != nil })
    }
    static func enabled(in defaults: UserDefaults, hasBailianKey: () -> Bool) -> Bool {
        if let saved = defaults.object(forKey: "deepseekEnabled") as? Bool { return saved }
        return hasBailianKey()
    }
    static var modelName: String { modelName(for: provider) }
    static func modelName(for provider: PolishProvider, defaults: UserDefaults = MacPreferences.defaults) -> String {
        let value = defaults.string(forKey: provider.modelKey) ?? provider.defaultModel
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Preserve the old official-model fallback, never apply it to a custom service.
        return cleaned.isEmpty && provider == .deepseek ? model : cleaned
    }
    static func endpoint(for provider: PolishProvider, defaults: UserDefaults = MacPreferences.defaults) -> String {
        (defaults.string(forKey: provider.endpointKey) ?? provider.defaultEndpoint)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func save(provider: PolishProvider, model: String, endpoint: String, defaults: UserDefaults = MacPreferences.defaults) {
        defaults.set(model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: provider.modelKey)
        defaults.set(endpoint.trimmingCharacters(in: .whitespacesAndNewlines), forKey: provider.endpointKey)
    }
    static var options: PolishOptions { options(in: MacPreferences.defaults) }
    static func options(in defaults: UserDefaults) -> PolishOptions {
        return PolishOptions(
            strength: defaults.string(forKey: "deepseekStrength").flatMap(PolishStrength.init(rawValue:)) ?? PolishOptions.default.strength,
            scenario: defaults.string(forKey: "deepseekScenario").flatMap(PolishScenario.init(rawValue:)) ?? PolishOptions.default.scenario,
            output: defaults.string(forKey: "polishOutput").flatMap(PolishOutput.init(rawValue:)) ?? .chinese,
            mode: defaults.string(forKey: "polishMode").flatMap(PolishMode.init(rawValue:)),
            tone: defaults.string(forKey: "polishTone").flatMap(PolishTone.init(rawValue:)) ?? .normal
        )
    }
}

enum PolishConfigurationError: Error, LocalizedError {
    case model, endpoint, plaintext, officialHost, bailianHost, key
    var rawValue: String {
        switch self {
        case .model: return L10n.text("Enter a polish model name")
        case .endpoint: return L10n.text("Enter the full https://host/path/chat/completions address without credentials, query parameters, or placeholders")
        case .plaintext: return L10n.text("Remote services require HTTPS. HTTP is allowed only for local testing at 127.0.0.1 or [::1].")
        case .officialHost: return L10n.text("The DeepSeek provider requires an HTTPS address on api.deepseek.com")
        case .bailianHost: return L10n.text("The Model Studio provider requires an official DashScope or workspace-specific HTTPS address")
        case .key: return L10n.text("Enter a valid API Key for this provider")
        }
    }
    var errorDescription: String? { rawValue }
}

private final class PolishRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // A configured service must never redirect a credential to another destination.
        completionHandler(nil)
    }
}

/// 将超长口述按自然句界切分为适中长度，便于并行润色并确保每一段都获得完整润色注意力。
enum PolishSegmenter {
    static let defaultMaxChars = 420
    static let defaultMergeTailThreshold = 100

    private static let strongBreaks: Set<Character> = ["。", "！", "？", "!", "?", "\n"]
    private static let softBreaks: Set<Character> = ["，", "；", "、", ",", ";", " "]

    static func split(_ text: String, maxChars: Int = defaultMaxChars) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let limit = max(40, maxChars)
        guard trimmed.count > limit else { return [trimmed] }

        let sentences = splitUnits(trimmed, separators: strongBreaks)
        var chunks: [String] = []
        var current = ""

        func flushCurrent() {
            let clean = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { chunks.append(clean) }
            current = ""
        }

        for sentence in sentences {
            if sentence.count > limit {
                flushCurrent()
                for piece in splitOversized(sentence, limit: limit) {
                    chunks.append(piece)
                }
                continue
            }
            if !current.isEmpty, current.count + sentence.count > limit {
                flushCurrent()
            }
            current += sentence
        }
        flushCurrent()

        let mergeThreshold = min(defaultMergeTailThreshold, limit / 4)
        if chunks.count >= 2,
           let last = chunks.last, last.count <= mergeThreshold,
           chunks[chunks.count - 2].count + last.count <= limit + mergeThreshold {
            let tail = chunks.removeLast()
            chunks[chunks.count - 1] = join([chunks[chunks.count - 1], tail])
        }
        return chunks
    }

    static func join(_ segments: [String]) -> String {
        segments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce("") { prefix, next in
                guard let last = prefix.last, let first = next.first else { return prefix + next }
                let needsSpace = last.isASCII && (last.isLetter || last.isNumber)
                    && first.isASCII && (first.isLetter || first.isNumber)
                return prefix + (needsSpace ? " " : "") + next
            }
    }

    private static func splitUnits(_ text: String, separators: Set<Character>) -> [String] {
        var units: [String] = []
        var buffer = ""
        for ch in text {
            buffer.append(ch)
            if separators.contains(ch) {
                units.append(buffer)
                buffer = ""
            }
        }
        if !buffer.isEmpty { units.append(buffer) }
        return units
    }

    private static func splitOversized(_ text: String, limit: Int) -> [String] {
        let clauses = splitUnits(text, separators: softBreaks)
        var chunks: [String] = []
        var current = ""
        for clause in clauses {
            if clause.count > limit {
                let clean = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { chunks.append(clean) }
                current = ""
                var start = clause.startIndex
                while start < clause.endIndex {
                    let end = clause.index(start, offsetBy: limit, limitedBy: clause.endIndex) ?? clause.endIndex
                    let piece = String(clause[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { chunks.append(piece) }
                    start = end
                }
                continue
            }
            if !current.isEmpty, current.count + clause.count > limit {
                let clean = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { chunks.append(clean) }
                current = ""
            }
            current += clause
        }
        let clean = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { chunks.append(clean) }
        return chunks
    }
}

/// 可取消的润色任务句柄，同时覆盖单段与多段并行请求。
final class PolishRequestHandle {
    private let lock = NSLock()
    private var tasks: [URLSessionDataTask] = []
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func track(_ task: URLSessionDataTask?) {
        guard let task else { return }
        lock.lock()
        if cancelled {
            lock.unlock()
            task.cancel()
            return
        }
        tasks.append(task)
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        cancelled = true
        let active = tasks
        tasks.removeAll()
        lock.unlock()
        for task in active { task.cancel() }
    }
}

/// OpenAI-compatible 润色。保留既有内部名称；失败时调用方保留原始 ASR 文本。
enum DeepSeekClient {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: PolishRedirectPolicy(), delegateQueue: nil)
    }()

    static func validatedURL(provider: PolishProvider, model: String, endpoint: String) throws -> URL {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PolishConfigurationError.model
        }
        guard !endpoint.isEmpty, endpoint == endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
              !endpoint.contains(where: { $0.isWhitespace || $0 == "{" || $0 == "}" }),
              let parts = URLComponents(string: endpoint),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.hasSuffix("/chat/completions"),
              let url = parts.url else { throw PolishConfigurationError.endpoint }
        let local = host == "127.0.0.1" || host == "[::1]" || host == "::1"
        guard parts.scheme == "https" || (provider == .custom && parts.scheme == "http" && local) else {
            throw PolishConfigurationError.plaintext
        }
        switch provider {
        case .deepseek:
            guard host == "api.deepseek.com", parts.port == nil || parts.port == 443 else {
                throw PolishConfigurationError.officialHost
            }
        case .bailian:
            guard BailianAddress.allowed(host),
                  parts.port == nil || parts.port == 443,
                  parts.path == "/compatible-mode/v1/chat/completions" else {
                throw PolishConfigurationError.bailianHost
            }
        case .custom: break
        }
        return url
    }

    static func requestTimeout(for text: String) -> TimeInterval {
        text.count <= 200 ? 10 : min(25, max(10, Double(text.count) / 25.0 + 8.0))
    }

    static func hardDeadline(for text: String, options: PolishOptions, segmentLimit: Int = PolishSegmenter.defaultMaxChars) -> TimeInterval {
        guard !options.isCommand else { return requestTimeout(for: text) }
        let segments = PolishSegmenter.split(text, maxChars: segmentLimit)
        if segments.count <= 1 {
            return requestTimeout(for: text)
        }
        return min(30, 12 + Double(segments.count) * 4)
    }

    static func request(
        text: String, key: String, model: String, endpoint: String,
        provider: PolishProvider, options: PolishOptions, glossary: [String] = []
    ) throws -> URLRequest {
        let url = try validatedURL(provider: provider, model: model, endpoint: endpoint)
        guard PolishCredentials.valid(key, for: provider) else { throw PolishConfigurationError.key }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout(for: text)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let maxTokens = max(2048, min(4096, text.count * 4))
        var body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": options.systemPrompt(glossary: glossary)],
                ["role": "user", "content": "<transcript>\n\(text)\n</transcript>"]
            ],
            "temperature": options.temperature,
            "top_p": options.topP,
            "stream": false,
            "max_tokens": maxTokens
        ]
        switch provider {
        case .deepseek: body["thinking"] = ["type": "disabled"]
        case .bailian: body["enable_thinking"] = false
        case .custom: break
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// 长文本按句分段并行润色，单段失败自动重试一次；只有全部分段均通过校验时才按序拼接返回，
    /// 绝不把未润色的前段与已润色的后段混拼。终端命令与短文本仍走单次请求。
    @discardableResult
    static func polishLong(
        text: String, key: String, model: String, endpoint: String,
        provider: PolishProvider, options: PolishOptions,
        glossary: [String] = [],
        segmentLimit: Int = PolishSegmenter.defaultMaxChars,
        session: URLSession? = nil,
        failure: ((CloudFailure) -> Void)? = nil,
        completion: @escaping (String?) -> Void
    ) -> PolishRequestHandle? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            DispatchQueue.main.async { failure?(.service); completion(nil) }
            return nil
        }
        let segments = options.isCommand ? [trimmed] : PolishSegmenter.split(trimmed, maxChars: segmentLimit)
        let handle = PolishRequestHandle()
        if segments.count <= 1 {
            let task = polish(
                text: segments.first ?? trimmed, key: key, model: model, endpoint: endpoint,
                provider: provider, options: options, glossary: glossary, session: session,
                handle: handle,
                failure: failure, completion: completion
            )
            handle.track(task)
            return task == nil ? nil : handle
        }

        let started = Date()
        var results = Array<String?>(repeating: nil, count: segments.count)
        var remaining = segments.count
        var settled = false
        var firstIssue: CloudFailure?

        func finish(result: String?, issue: CloudFailure?) {
            guard !settled, !handle.isCancelled else { return }
            settled = true
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            if let result {
                IMicLog.write("mac.polish", "segmented_ok provider=\(provider.rawValue) segments=\(segments.count) in=\(trimmed.count) out=\(result.count) ms=\(milliseconds)")
                completion(result)
            } else {
                handle.cancel()
                IMicLog.write("mac.polish", "segmented_fallback provider=\(provider.rawValue) segments=\(segments.count) in=\(trimmed.count) ms=\(milliseconds)")
                failure?(issue ?? firstIssue ?? .service)
                completion(nil)
            }
        }

        func runSegment(_ index: Int, attempt: Int) {
            guard !settled, !handle.isCancelled else { return }
            var segmentIssue: CloudFailure?
            let task = polish(
                text: segments[index], key: key, model: model, endpoint: endpoint,
                provider: provider, options: options, glossary: glossary, session: session,
                handle: handle,
                failure: { issue in
                    segmentIssue = issue
                    if firstIssue == nil { firstIssue = issue }
                },
                completion: { polished in
                    guard !settled, !handle.isCancelled else { return }
                    if let polished {
                        results[index] = polished
                        remaining -= 1
                        if remaining == 0 {
                            let joined = PolishSegmenter.join(results.compactMap { $0 })
                            finish(result: joined.isEmpty ? nil : joined, issue: nil)
                        }
                    } else if attempt == 0 {
                        IMicLog.write("mac.polish", "segmented_retry index=\(index) chars=\(segments[index].count)")
                        runSegment(index, attempt: 1)
                    } else {
                        finish(result: nil, issue: segmentIssue)
                    }
                }
            )
            handle.track(task)
        }

        for index in segments.indices {
            runSegment(index, attempt: 0)
        }
        return handle
    }

    private static let legacyFallbackLock = NSLock()
    private static var legacyFallbackCache: Set<String> = []
    private static let legacyFallbackCacheLimit = 64

    private static func legacyFallbackCacheKey(endpoint: String, key: String) -> String {
        let normalized = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data((normalized + "\0" + key).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func effectiveModel(provider: PolishProvider, model: String, endpoint: String, key: String) -> String {
        guard provider == .bailian, model == PolishProvider.bailian.defaultModel else { return model }
        let cacheKey = legacyFallbackCacheKey(endpoint: endpoint, key: key)
        legacyFallbackLock.lock()
        let hit = legacyFallbackCache.contains(cacheKey)
        legacyFallbackLock.unlock()
        return hit ? DeepSeekConfiguration.legacyBailianModel : model
    }

    static func rememberLegacyBailianFallback(endpoint: String, key: String) {
        let cacheKey = legacyFallbackCacheKey(endpoint: endpoint, key: key)
        legacyFallbackLock.lock()
        if legacyFallbackCache.count >= legacyFallbackCacheLimit {
            legacyFallbackCache.removeAll(keepingCapacity: true)
        }
        legacyFallbackCache.insert(cacheKey)
        legacyFallbackLock.unlock()
    }

    static func resetLegacyBailianFallbackCache() {
        legacyFallbackLock.lock()
        legacyFallbackCache.removeAll()
        legacyFallbackLock.unlock()
    }

    /// 仅当百炼默认 1214 快照遭遇模型不存在或未授权时，允许自动回退一次旧默认别名 `deepseek-v4.1-flash`。
    static func shouldFallbackToLegacyBailianModel(
        provider: PolishProvider,
        model: String,
        status: Int,
        data: Data?,
        error: Error?
    ) -> Bool {
        guard provider == .bailian,
              model == PolishProvider.bailian.defaultModel,
              error == nil else { return false }
        if status == 404 { return true }
        guard status == 400 || status == 403 else { return false }
        return BailianIssue.response(status: status, data: data, error: nil) == .permission
    }

    @discardableResult
    static func polish(
        text: String, key: String, model: String, endpoint: String,
        provider: PolishProvider, options: PolishOptions,
        glossary: [String] = [],
        session: URLSession? = nil,
        handle: PolishRequestHandle? = nil,
        allowLegacyFallback: Bool = true,
        failure: ((CloudFailure) -> Void)? = nil,
        completion: @escaping (String?) -> Void
    ) -> URLSessionDataTask? {
        let activeModel = allowLegacyFallback
            ? effectiveModel(provider: provider, model: model, endpoint: endpoint, key: key)
            : model
        guard !text.isEmpty,
              let request = try? request(text: text, key: key, model: activeModel, endpoint: endpoint, provider: provider, options: options, glossary: glossary) else {
            IMicLog.write("mac.polish", "skipped provider=\(provider.rawValue) reason=invalid_configuration")
            DispatchQueue.main.async { failure?(.service); completion(nil) }
            return nil
        }
        let started = Date()
        let modelIsSafe = activeModel.count <= 80 && activeModel != key && !activeModel.hasPrefix("sk-")
            && activeModel.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || $0 == 45 || $0 == 46 || $0 == 47 || $0 == 58 || $0 == 95
            }
        let diagnosticModel = modelIsSafe ? activeModel : "redacted"
        let task = (session ?? Self.session).dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let result = error == nil ? acceptedContent(data: data, status: status, raw: text, options: options) : nil
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            // Never log endpoints, response bodies, error descriptions or credentials.
            let code = (error as NSError?)?.code ?? 0
            if result == nil, allowLegacyFallback,
               handle?.isCancelled != true,
               shouldFallbackToLegacyBailianModel(provider: provider, model: activeModel, status: status, data: data, error: error) {
                rememberLegacyBailianFallback(endpoint: endpoint, key: key)
                IMicLog.write("mac.polish", "fallback_legacy_model from=\(diagnosticModel) to=\(DeepSeekConfiguration.legacyBailianModel) status=\(status) ms=\(milliseconds)")
                let retryTask = polish(
                    text: text, key: key, model: DeepSeekConfiguration.legacyBailianModel, endpoint: endpoint,
                    provider: provider, options: options, glossary: glossary, session: session,
                    handle: handle, allowLegacyFallback: false,
                    failure: failure, completion: completion
                )
                handle?.track(retryTask)
                return
            }
            IMicLog.write("mac.polish", "\(result == nil ? "fallback" : "ok") provider=\(provider.rawValue) model=\(diagnosticModel) glossary=\(glossary.count) status=\(status) code=\(code) in=\(text.count) out=\(result?.count ?? 0) ms=\(milliseconds)")
            DispatchQueue.main.async {
                if result == nil {
                    let issue = provider == .bailian
                        ? CloudFailure.from(BailianIssue.response(status: status, data: data, error: error))
                        : status == 401 || status == 403 ? .key : CloudFailure.classify(status: status, error: error)
                    failure?(issue)
                }
                completion(result)
            }
        }
        task.resume()
        return task
    }

    static func acceptedContent(data: Data?, status: Int, raw: String, output: PolishOutput = .original, options: PolishOptions? = nil) -> String? {
        guard (200..<300).contains(status), let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil,
              let choices = object["choices"] as? [[String: Any]],
              let choice = choices.first, choice["finish_reason"] as? String == "stop",
              let message = choice["message"] as? [String: Any] else { return nil }
        let toolCalls = message["tool_calls"]
        let functionCall = message["function_call"]
        guard toolCalls == nil || toolCalls is NSNull || (toolCalls as? [Any])?.isEmpty == true,
              functionCall == nil || functionCall is NSNull,
              let content = message["content"] as? String else { return nil }
        // reasoning_content is deliberately ignored. Reject inline thinking rather than insert it.
        let result = (options?.isCommand ?? (output == .command)) ? cleanCommand(content) : clean(content)
        guard result.range(of: #"</?(think|thinking|reasoning)(?:\s|>)"#, options: [.regularExpression, .caseInsensitive]) == nil,
              (options.map { DeepSeekPolicy.isAcceptable(raw: raw, polished: result, options: $0) }
                ?? DeepSeekPolicy.isAcceptable(raw: raw, polished: result, output: output)) else { return nil }
        return result
    }

    /// 去掉模型常见的包装（代码围栏、行内反引号、`$ ` 提示符）。不合并多行：
    /// 多行结果交给策略拒绝，避免把模型的多条建议悄悄拼成一条命令。
    static func cleanCommand(_ text: String) -> String {
        var value = clean(text)
        if value.count >= 2, value.first == "`", value.last == "`",
           !value.dropFirst().dropLast().contains("`") {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if value.hasPrefix("$ ") {
            value = String(value.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    private static func clean(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("```"), value.hasSuffix("```") {
            var lines = value.components(separatedBy: "\n")
            if lines.count >= 2 {
                lines.removeFirst()
                lines.removeLast()
                value = lines.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return value
    }
}
