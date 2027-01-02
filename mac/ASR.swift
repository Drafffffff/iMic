import Foundation

enum ASRConfiguration {
    static let model="qwen-audio-3.1-asr-flash-message"
    static let defaultEndpoint="wss://dashscope.aliyuncs.com/api-ws/v1/inference"
    private static let migrationKey="asrMessageProtocolVersion"
    static let finalResultTimeout: TimeInterval = 60
    static func uploadTimeout(audioSeconds: TimeInterval) -> TimeInterval {
        max(30, min(Double(IMicLink.maxSessionSeconds), max(0, audioSeconds)) * 2 + 15)
    }
    static var resourceTimeout: TimeInterval {
        Double(IMicLink.maxSessionSeconds) + 2 * uploadTimeout(audioSeconds: Double(IMicLink.maxSessionSeconds)) + finalResultTimeout + 15
    }

    // Preserve the configured region/workspace host and credentials. Message ASR
    // uses a different WebSocket path and a run-task payload, not ?model=.
    static func inferenceEndpoint(_ endpoint:String)->String {
        guard var parts=URLComponents(string:endpoint),parts.scheme=="wss",parts.host != nil else{return endpoint}
        if parts.path=="/api-ws/v1/realtime" {parts.path="/api-ws/v1/inference"}
        parts.queryItems=parts.queryItems?.filter{$0.name != "model"}
        if parts.queryItems?.isEmpty==true {parts.queryItems=nil}
        return parts.url?.absoluteString ?? endpoint
    }
    static func migrateDefaults(_ defaults:UserDefaults = .standard) {
        guard defaults.integer(forKey:migrationKey)<1 else{return}
        defaults.set(model,forKey:"asrModel")
        let endpoint=defaults.string(forKey:"asrEndpoint") ?? defaultEndpoint
        defaults.set(inferenceEndpoint(endpoint),forKey:"asrEndpoint")
        defaults.set(1,forKey:migrationKey)
    }
    static func current(_ defaults:UserDefaults = .standard)->(model:String,endpoint:String) {
        let endpoint=defaults.string(forKey:"asrEndpoint") ?? defaultEndpoint
        if defaults.integer(forKey:migrationKey)<1{return (model,inferenceEndpoint(endpoint))}
        return (defaults.string(forKey:"asrModel") ?? model,endpoint)
    }
}

struct ASRMetrics {
    var connectionMS:Double
    var queuedAtEndMS:Double
    var uploadTailMS:Double
    var serverFinalMS:Double
    var endToFinalMS:Double
    var previews:Int
}

enum ASRWireMessage {
    case text(String)
    case audio(Data)
}

struct ASRTransportSnapshot: Equatable {
    var httpStatus: Int = 0
    var closeCode: Int = 0
    var closeReason: String? = nil
    var taskState: String = "unknown"
    var didOpen: Bool = false
    var negotiatedProtocol: String? = nil
}

enum ASRDiagnostics {
    static func sanitize(_ raw: String?, maxLength: Int = 160) -> String {
        guard let raw, !raw.isEmpty else { return "-" }
        var cleaned = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "-" }
        if cleaned.range(of: "bearer ", options: .caseInsensitive) != nil
            || cleaned.range(of: "sk-", options: .caseInsensitive) != nil {
            cleaned = cleaned.replacingOccurrences(
                of: #"(?i)bearer\s+\S+"#,
                with: "Bearer [redacted]",
                options: .regularExpression
            )
            cleaned = cleaned.replacingOccurrences(
                of: #"(?i)sk-[A-Za-z0-9_-]+"#,
                with: "[redacted]",
                options: .regularExpression
            )
        }
        if cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength)) + "..."
        }
        return cleaned
    }

    static func taskStateName(_ state: URLSessionTask.State) -> String {
        switch state {
        case .running: return "running"
        case .suspended: return "suspended"
        case .canceling: return "canceling"
        case .completed: return "completed"
        @unknown default: return "unknown"
        }
    }

    static func formatError(
        _ error: Error,
        phase: String,
        payloadBytes: Int?,
        snapshot: ASRTransportSnapshot,
        state: String
    ) -> String {
        let ns = error as NSError
        let desc = sanitize(ns.localizedDescription)
        let underlying: String
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            underlying = "\(under.domain):\(under.code)"
        } else {
            underlying = "none"
        }
        let bytesText = payloadBytes.map(String.init) ?? "-"
        let reason = sanitize(snapshot.closeReason)
        return "transport error phase=\(phase) bytes=\(bytesText) domain=\(ns.domain) code=\(ns.code) desc=\"\(desc)\" underlying=\(underlying) http=\(snapshot.httpStatus) close_code=\(snapshot.closeCode) close_reason=\"\(reason)\" task_state=\(snapshot.taskState) opened=\(snapshot.didOpen) state=\"\(state)\""
    }

    static func formatClose(code: Int, reason: String?, state: String) -> String {
        "socket close code=\(code) reason=\"\(sanitize(reason))\" state=\"\(state)\""
    }
}

protocol ASRMessageTransport:AnyObject {
    func resume()
    func send(_ message:ASRWireMessage,completion:@escaping (Error?)->Void)
    func receive(completion:@escaping (Result<Data,Error>)->Void)
    func cancel()
    var diagnosticsSnapshot: ASRTransportSnapshot { get }
    var onClose: ((Int, String?) -> Void)? { get set }
}

extension ASRMessageTransport {
    var diagnosticsSnapshot: ASRTransportSnapshot { ASRTransportSnapshot() }
    var onClose: ((Int, String?) -> Void)? {
        get { nil }
        set {}
    }
}

private final class ASRWebSocketDelegate: NSObject, URLSessionTaskDelegate, URLSessionWebSocketDelegate {
    private let lock = NSLock()
    private var _didOpen = false
    private var _negotiatedProtocol: String?
    private var _closeCode = 0
    private var _closeReason: String?
    private var _onClose: ((Int, String?) -> Void)?
    var onClose: ((Int, String?) -> Void)? {
        get {
            lock.lock(); defer { lock.unlock() }
            return _onClose
        }
        set {
            lock.lock(); defer { lock.unlock() }
            _onClose = newValue
        }
    }

    func snapshot(for socket: URLSessionWebSocketTask) -> ASRTransportSnapshot {
        lock.lock()
        let didOpen = _didOpen
        let proto = _negotiatedProtocol
        let delegateCloseCode = _closeCode
        let delegateCloseReason = _closeReason
        lock.unlock()

        let httpStatus = (socket.response as? HTTPURLResponse)?.statusCode ?? 0
        let socketCloseCode = socket.closeCode.rawValue
        let closeCode = socketCloseCode != 0 ? socketCloseCode : delegateCloseCode
        let socketCloseReason = socket.closeReason.flatMap { String(data: $0, encoding: .utf8) }
        let closeReason = socketCloseReason ?? delegateCloseReason
        return ASRTransportSnapshot(
            httpStatus: httpStatus,
            closeCode: closeCode,
            closeReason: closeReason,
            taskState: ASRDiagnostics.taskStateName(socket.state),
            didOpen: didOpen,
            negotiatedProtocol: proto
        )
    }

    /// Never forward a Bearer credential through a redirect, including same-host redirects.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        lock.lock()
        _didOpen = true
        _negotiatedProtocol = `protocol`
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) }
        lock.lock()
        _closeCode = closeCode.rawValue
        _closeReason = reasonText
        let callback = _onClose
        lock.unlock()
        callback?(closeCode.rawValue, reasonText)
    }
}

private final class ASRWebSocketTransport:ASRMessageTransport {
    private let delegate = ASRWebSocketDelegate()
    private let session:URLSession
    private let socket:URLSessionWebSocketTask
    var onClose: ((Int, String?) -> Void)? {
        get { delegate.onClose }
        set { delegate.onClose = newValue }
    }
    var diagnosticsSnapshot: ASRTransportSnapshot {
        delegate.snapshot(for: socket)
    }
    init(_ request:URLRequest) {
        let config=URLSessionConfiguration.ephemeral
        // WebSocket 可能长时间只上传音频；不能把单次 HTTP 的 15/90 秒用于整段任务。
        config.timeoutIntervalForRequest=ASRConfiguration.resourceTimeout
        config.timeoutIntervalForResource=ASRConfiguration.resourceTimeout
        session=URLSession(configuration:config, delegate:delegate, delegateQueue:nil)
        socket=session.webSocketTask(with:request)
    }
    func resume(){socket.resume()}
    func send(_ message:ASRWireMessage,completion:@escaping (Error?)->Void) {
        let frame:URLSessionWebSocketTask.Message
        switch message {case .text(let text):frame = .string(text);case .audio(let pcm):frame = .data(pcm)}
        socket.send(frame){error in
            let status = (self.socket.response as? HTTPURLResponse)?.statusCode ?? 0
            completion(error != nil && (status == 401 || status == 403) ? NSError(domain: "iMic.ASR.HTTP", code: status) : error)
        }
    }
    func receive(completion:@escaping (Result<Data,Error>)->Void) {
        socket.receive{result in
            switch result {
            case .failure(let error):
                let status = (self.socket.response as? HTTPURLResponse)?.statusCode ?? 0
                completion(.failure(status == 401 || status == 403 ? NSError(domain: "iMic.ASR.HTTP", code: status) : error))
            case .success(let message):
                switch message {
                case .string(let text):completion(.success(Data(text.utf8)))
                case .data(let data):completion(.success(data))
                @unknown default:completion(.failure(NSError(domain:"iMic.ASR",code:1)))
                }
            }
        }
    }
    func cancel(){delegate.onClose=nil;socket.cancel(with:.normalClosure,reason:nil);session.invalidateAndCancel()}
}

final class BailianASR {
    // All audio queue state, WebSocket send/receive and timers run on one serial
    // queue; only public callbacks hop back to the main thread.
    private let workQueue: DispatchQueue
    private let stateLock = NSLock()
    private var callbacksCancelled = false
    private var _onPreview: ((String)->Void)?
    private var _onConfirmed: ((String)->Void)?
    private var _previewEnabled = false
    private var _onFinal: ((String,Double)->Void)?
    private var _failureCode = "asr"
    private var _onError: ((String)->Void)?
    private var _onMetrics: ((ASRMetrics)->Void)?
    private var _onVocabularyRejected: (()->Void)?
    private var _onFailure: ((CloudFailure) -> Void)?
    private var _completionDeadline: Date?

    // Interim hypotheses and confirmed prefixes are separate callbacks; the caller
    // chooses its preview/input policy. onFinal represents the complete utterance.
    var onPreview: ((String)->Void)? {
        get { locked { _onPreview } }
        set { locked { _onPreview = newValue } }
    }
    var onPartial: ((String)->Void)? { get { onPreview } set { onPreview = newValue } }
    var onConfirmed: ((String)->Void)? {
        get { locked { _onConfirmed } }
        set { locked { _onConfirmed = newValue } }
    }
    var previewEnabled: Bool {
        get { locked { _previewEnabled } }
        set { locked { _previewEnabled = newValue } }
    }
    var onFinal: ((String,Double)->Void)? {
        get { locked { _onFinal } }
        set { locked { _onFinal = newValue } }
    }
    var failureCode: String { locked { _failureCode } }
    var onError: ((String)->Void)? {
        get { locked { _onError } }
        set { locked { _onError = newValue } }
    }
    var onMetrics: ((ASRMetrics)->Void)? {
        get { locked { _onMetrics } }
        set { locked { _onMetrics = newValue } }
    }
    var onVocabularyRejected: (()->Void)? {
        get { locked { _onVocabularyRejected } }
        set { locked { _onVocabularyRejected = newValue } }
    }
    var onFailure: ((CloudFailure) -> Void)? {
        get { locked { _onFailure } }
        set { locked { _onFailure = newValue } }
    }
    /// audio.end 后先等上传，finish-task 送达后才进入最终识别期限。
    var completionDeadline: Date? { locked { _completionDeadline } }

    private let transportFactory:(URLRequest)->ASRMessageTransport
    private var taskID=UUID().uuidString
    private var started=false
    private var startedAt=Date()
    private var readyAt:Date?
    private var finishAt:Date?
    private var queuedAtEndMS=0.0
    private var transport:ASRMessageTransport?
    private var queue: [Data] = []
    private var queueHead=0
    private var queueOffset=0
    private var queuedBytes=0
    private var sending=false
    private var ready=false
    private var ended=false
    private var cancelled=false
    private var finishSent=false
    private var endAt:Date?
    private var results:[Int:String]=[:]
    private var confirmedThrough = 0
    private var confirmedText = ""
    private var previewCount = 0
    private var timer: DispatchWorkItem?
    private var startupTimer: DispatchWorkItem?
    private var deadlineID = 0
    private var totalBytes=0
    private var request:URLRequest?
    private var model=ASRConfiguration.model
    /// 本地词库生成的即时热词；为空时 run-task 不写 vocabulary 字段，与无词库时完全一致。
    private var vocabulary:[String:Int]=[:]
    private var retriedWithoutVocabulary=false
    /// 每次（重新）连接递增；旧连接迟到的回调一律丢弃。
    private var generation=0

    // manual remains source-compatible with the old benchmark entry point.
    // Message ASR always aggregates VAD sentences until explicit end().
    init(manual:Bool=true,workQueue:DispatchQueue? = nil,transportFactory:@escaping (URLRequest)->ASRMessageTransport = {ASRWebSocketTransport($0)}) {
        self.workQueue = workQueue ?? DispatchQueue(label: "imic.asr", qos: .userInitiated)
        self.transportFactory=transportFactory
    }
    private func locked<T>(_ body: () -> T) -> T {
        stateLock.lock(); defer { stateLock.unlock() }
        return body()
    }
    private func clearCallbacks() {
        locked {
            _onPreview=nil; _onConfirmed=nil; _onFinal=nil; _onError=nil
            _onFailure=nil; _onMetrics=nil; _onVocabularyRejected=nil
        }
    }
    // Explicit cancellation invalidates even callbacks already queued behind
    // typing on main. Normal socket teardown must still deliver the final event.
    private func deliver(_ callback: @escaping () -> Void) {
        DispatchQueue.main.async {
            guard !self.locked({ self.callbacksCancelled }) else { return }
            callback()
        }
    }
    private func emitPreview(_ text:String) {
        if let callback = onPreview { deliver { callback(text) } }
    }
    private func emitConfirmed(_ text:String) {
        if let callback = onConfirmed { deliver { callback(text) } }
    }
    private func emitVocabularyRejected() {
        if let callback = onVocabularyRejected { deliver(callback) }
    }
    private func reportFailure(_ issue: CloudFailure) {
        if let callback = onFailure { deliver { callback(issue) } }
    }
    private func emitMetrics(_ metrics: ASRMetrics) {
        if let callback = onMetrics { deliver { callback(metrics) } }
    }
    func start(key:String,endpoint:String,model:String,vocabulary:[String:Int]=[:]) {
        workQueue.async {
            self.startOnQueue(key:key,endpoint:endpoint,model:model,vocabulary:vocabulary)
        }
    }
    private func startOnQueue(key:String,endpoint:String,model:String,vocabulary:[String:Int]) {
        guard !started,!cancelled else{return}
        started=true;startedAt=Date()
        guard !key.isEmpty else{failOnQueue(L10n.text("Configure your Model Studio API Key first"), code: "key");return}
        guard model==ASRConfiguration.model else{failOnQueue(L10n.text("Set the recognition model to %@", L10n.argument(ASRConfiguration.model)), code: "asr_model");return}
        IMicLog.write("mac.asr", "start model=\(model) vocabulary=\(vocabulary.count)")
        guard let url = BailianAddress.url(ASRConfiguration.inferenceEndpoint(endpoint), scheme: "wss", path: "/api-ws/v1/inference") else {
            reportFailure(.address); failOnQueue(BailianIssue.address.message, code: "cloud_address"); return
        }
        var request=URLRequest(url:url);request.timeoutInterval=ASRConfiguration.resourceTimeout
        request.setValue("Bearer \(key)",forHTTPHeaderField:"Authorization")
        request.setValue("iMic/1.0",forHTTPHeaderField:"User-Agent")
        self.request=request;self.model=model;self.vocabulary=vocabulary
        connect()
    }
    private var diagnosticStateSummary: String {
        "ready=\(ready) ended=\(ended) finishSent=\(finishSent) sending=\(sending) queued=\(queuedBytes) total=\(totalBytes)"
    }

    private func connect() {
        guard let request,!cancelled else{return}
        generation+=1;let current=generation
        let transport=transportFactory(request);self.transport=transport
        transport.onClose = { [weak self] code, reason in
            guard let self else { return }
            self.workQueue.async {
                guard !self.cancelled, self.generation == current else { return }
                IMicLog.write("mac.asr", ASRDiagnostics.formatClose(code: code, reason: reason, state: self.diagnosticStateSummary))
            }
        }
        transport.resume();receive(current)
        sending=true
        var parameters:[String:Any] = ["format":"pcm","sample_rate":16000,"intermediate_result_enabled":true,
            "vad_model":"near_meeting_16k","heartbeat":true]
        if !vocabulary.isEmpty {parameters["vocabulary"]=vocabulary}
        sendJSON(["header":header("run-task"),"payload":["task_group":"audio","task":"asr",
            "function":"recognition","model":model,"input":[:],
            "parameters":parameters]]){[weak self] bytes, error in
            guard let self=self,!self.cancelled,self.generation==current else{return}
            self.sending=false
            if let error {
                IMicLog.write("mac.asr", ASRDiagnostics.formatError(
                    error,
                    phase: "run_task_send",
                    payloadBytes: bytes,
                    snapshot: transport.diagnosticsSnapshot,
                    state: self.diagnosticStateSummary
                ))
                self.failTransport(error)
            }else{self.pump()}
        }
        startupTimer?.cancel();startupTimer=nil
        if !cancelled && !ready {
            let item = DispatchWorkItem { [weak self] in
                guard let self,!self.cancelled,self.generation==current else{return}
                if !self.ready{
                    let timeoutError = URLError(.timedOut)
                    IMicLog.write("mac.asr", ASRDiagnostics.formatError(
                        timeoutError,
                        phase: "startup_timeout",
                        payloadBytes: nil,
                        snapshot: self.transport?.diagnosticsSnapshot ?? ASRTransportSnapshot(),
                        state: self.diagnosticStateSummary
                    ))
                    self.failTransport(timeoutError)
                }
            }
            startupTimer=item
            workQueue.asyncAfter(deadline: .now()+10,execute: item)
        }
    }
    /// 词库在 task-started 之前被拒绝时，音频仍全部在本地队列里，换一个任务不带词库重试一次，
    /// 保证这段话不丢。只重试一次；不带词库仍失败时按原错误处理。
    private func retryWithoutVocabulary(code:String)->Bool {
        guard !ready,!vocabulary.isEmpty,!retriedWithoutVocabulary,request != nil else{return false}
        retriedWithoutVocabulary=true;vocabulary=[:]
        IMicLog.write("mac.asr", "task failed before start code=\(code); retry without vocabulary queued=\(queuedBytes)")
        transport?.cancel();transport=nil
        taskID=UUID().uuidString;sending=false
        connect()
        return true
    }
    private func header(_ action:String)->[String:Any]{["action":action,"task_id":taskID,"streaming":"duplex"]}
    private func sendJSON(_ value:[String:Any],completion:@escaping (Int, Error?)->Void) {
        guard let transport=transport,!cancelled else{return}
        guard let data=try? JSONSerialization.data(withJSONObject:value),let text=String(data:data,encoding:.utf8) else{
            failOnQueue(L10n.text("Could not encode the recognition request"), code: "asr_encoding");return
        }
        let byteCount = text.utf8.count
        transport.send(.text(text)){ [weak self] error in
            guard let self else { return }
            self.workQueue.async { completion(byteCount, error) }
        }
    }
    func append(_ pcm:Data) {
        workQueue.async { self.appendOnQueue(pcm) }
    }
    private func appendOnQueue(_ pcm:Data) {
        guard started,!cancelled,!ended,!pcm.isEmpty else{return}
        guard pcm.count%2==0 else{failOnQueue(L10n.text("Invalid recording data format"), code: "asr_audio");return}
        // 累计音频与共享会话上限一致，队列只是尚未上传的子集，不能靠排空绕过上限。
        let limit = IMicLink.maxSessionSeconds * IMicLink.sampleRate * 2
        guard pcm.count<=limit-totalBytes else{
            IMicLog.write("mac.asr", "audio overflow total=\(totalBytes) incoming=\(pcm.count) limit=\(limit)")
            failOnQueue(L10n.text("Recording exceeded the session limit. This input has stopped."), code: "recording_limit");return
        }
        totalBytes+=pcm.count
        queue.append(pcm);queuedBytes+=pcm.count
        if queuedBytes > 320_000 && queuedBytes % 64_000 < pcm.count {
            IMicLog.write("mac.asr", "queue high queued=\(queuedBytes)")
        }
        pump()
    }
    func end() {
        workQueue.async { self.endOnQueue() }
    }
    private func endOnQueue() {
        guard started,!cancelled,!ended else{return}
        ended=true;endAt=Date();queuedAtEndMS=Double(queuedBytes)/32
        let wait=ASRConfiguration.uploadTimeout(audioSeconds:Double(queuedBytes)/Double(IMicLink.sampleRate*2))
        armDeadline(wait,code:"asr_upload_timeout",message:L10n.text("Model Studio audio upload timed out"))
        IMicLog.write("mac.asr", "end queued=\(queuedBytes) at=\(String(format: "%.1f", queuedAtEndMS))ms upload_timeout=\(Int(wait))")
        pump()
    }
    private func armDeadline(_ interval:TimeInterval,code:String,message:String) {
        timer?.cancel()
        deadlineID += 1
        let id = deadlineID
        locked { _completionDeadline = Date().addingTimeInterval(interval) }
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.cancelled, self.deadlineID == id else { return }
            self.failOnQueue(message, code: code)
        }
        timer=item
        workQueue.asyncAfter(deadline: .now()+interval,execute: item)
    }
    private func pump() {
        guard ready,!sending,!cancelled,let transport=transport else{return}
        let current = generation
        if queueHead<queue.count {
            // Binary PCM16 at 16 kHz mono is 32 bytes/ms. Keep 100 ms
            // (3,200 B) chunks while live; once audio has backed up (or is
            // draining after end), coalesce queued bytes up to 500 ms
            // (16,000 B) per frame to cut serial send round trips. All limits
            // are even, preserving 2-byte sample alignment.
            let frameLimit = min(queuedBytes, 16_000)
            // Binary PCM, not base64 JSON. Avoid repeatedly shifting a long
            // recording's frame array; compact only after a substantial prefix.
            var pcm=Data(capacity:frameLimit)
            while queueHead<queue.count && pcm.count<frameLimit {
                let count=min(frameLimit-pcm.count,queue[queueHead].count-queueOffset)
                pcm.append(queue[queueHead].dropFirst(queueOffset).prefix(count))
                queuedBytes-=count;queueOffset+=count
                if queueOffset==queue[queueHead].count {
                    queue[queueHead]=Data();queueHead+=1;queueOffset=0
                }
            }
            if queueHead==queue.count {
                queue.removeAll(keepingCapacity:true);queueHead=0
            } else if queueHead>=128 && queueHead>=queue.count/2 {
                queue.removeFirst(queueHead);queueHead=0
            }
            let payloadBytes = pcm.count
            sending=true
            transport.send(.audio(pcm)){[weak self] error in
                guard let self else{return}
                self.workQueue.async {
                    guard !self.cancelled,self.generation==current else{return}
                    self.sending=false
                    if let error {
                        IMicLog.write("mac.asr", ASRDiagnostics.formatError(
                            error,
                            phase: "audio_send",
                            payloadBytes: payloadBytes,
                            snapshot: transport.diagnosticsSnapshot,
                            state: self.diagnosticStateSummary
                        ))
                        self.failOnQueue(L10n.text("Model Studio audio upload failed"), code: "asr_upload")
                    }else{self.pump()}
                }
            }
        }else if ended && !finishSent {
            finishSent=true;finishAt=Date();sending=true
            sendJSON(["header":header("finish-task"),"payload":["input":[:]]]){[weak self] bytes, error in
                guard let self=self,!self.cancelled,self.generation==current else{return};self.sending=false
                if let error {
                    IMicLog.write("mac.asr", ASRDiagnostics.formatError(
                        error,
                        phase: "finish_task_send",
                        payloadBytes: bytes,
                        snapshot: transport.diagnosticsSnapshot,
                        state: self.diagnosticStateSummary
                    ))
                    self.failOnQueue(L10n.text("Could not finish recognition"), code: "asr_end")
                }else{
                    self.finishAt=Date()
                    self.armDeadline(ASRConfiguration.finalResultTimeout,code:"asr_final_timeout",message:L10n.text("Timed out waiting for the final recognition result"))
                    IMicLog.write("mac.asr", "finish-task drained final_timeout=\(Int(ASRConfiguration.finalResultTimeout))")
                }
            }
        }
    }
    private func receive(_ current:Int) {
        transport?.receive{[weak self] result in
            guard let self else{return}
            self.workQueue.async { self.handleReceive(result,current:current) }
        }
    }
    private func handleReceive(_ result:Result<Data,Error>,current:Int) {
        guard !cancelled,generation==current else{return}
        switch result {
        case .failure(let error):
            IMicLog.write("mac.asr", ASRDiagnostics.formatError(
                error,
                phase: "receive",
                payloadBytes: nil,
                snapshot: self.transport?.diagnosticsSnapshot ?? ASRTransportSnapshot(),
                state: self.diagnosticStateSummary
            ))
            self.failTransport(error)
        case .success(let data):
            guard data.count<=1_000_000,let object=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{
                self.failOnQueue(L10n.text("Model Studio returned an invalid recognition event"), code: "asr_event");return
            }
            self.handle(object)
            if !self.cancelled,self.generation==current{self.receive(current)}
        }
    }
    private func handle(_ value:[String:Any]) {
        guard let header=value["header"] as? [String:Any],header["task_id"] as? String==taskID else{return}
        switch header["event"] as? String ?? "" {
        case "task-started":
            guard !ready else{return};ready=true;readyAt=Date()
            startupTimer?.cancel();startupTimer=nil
            if retriedWithoutVocabulary {emitVocabularyRejected()}
            IMicLog.write("mac.asr", "task started after_ms=\(Int((readyAt ?? Date()).timeIntervalSince(startedAt)*1000)) queued=\(queuedBytes)")
            pump()
        case "result-generated":
            guard ready,let payload=value["payload"] as? [String:Any],let output=payload["output"] as? [String:Any],
                  let sentence=output["sentence"] as? [String:Any],sentence["heartbeat"] as? Bool != true,
                  let text=sentence["text"] as? String else{return}
            let ended=sentence["sentence_end"] as? Bool==true
            IMicLog.write("mac.asr", "sentence ended=\(ended) chars=\(text.count)")
            if ended {
                guard let id=sentence["sentence_id"] as? Int,id>0 else{return}
                guard id<=4096,text.count<=24000 else{failOnQueue(L10n.text("Recognition result too long. Please make a shorter recording."), code: "asr_long");return}
                guard results[id] != text else { return }
                let previous = confirmedText
                results[id]=text
                guard results.values.reduce(0,{$0+$1.count})<=24000 else{failOnQueue(L10n.text("Recognition result too long. Please make a shorter recording."), code: "asr_long");return}
                if id <= confirmedThrough {
                    confirmedText = (1...confirmedThrough).compactMap { results[$0] }.joined()
                }
                while let next = results[confirmedThrough + 1] {
                    confirmedThrough += 1
                    confirmedText += next
                }
                if !confirmedText.isEmpty, confirmedText != previous {
                    emitConfirmed(confirmedText.trimmingCharacters(in:.whitespacesAndNewlines))
                    if previewEnabled {
                        previewCount += 1
                        emitPreview(confirmedText.trimmingCharacters(in:.whitespacesAndNewlines))
                    }
                }
            } else if previewEnabled {
                if let id = sentence["sentence_id"] as? Int, id != confirmedThrough + 1 { return }
                previewCount += 1
                emitPreview((confirmedText+text).trimmingCharacters(in:.whitespacesAndNewlines))
            }
        case "task-finished":
            guard finishSent else{failOnQueue(L10n.text("Recognition ended early. Please retry."), code: "asr_early");return}
            guard confirmedThrough == (results.keys.max() ?? 0) else {
                failOnQueue(L10n.text("Recognition ended early. Please retry."), code: "asr_early"); return
            }
            let text=confirmedText,now=Date()
            IMicLog.write("mac.asr", "task finished chars=\(text.count) sentences=\(results.count) queued=\(queuedBytes)")
            let latency=endAt.map{now.timeIntervalSince($0)*1000} ?? 0
            let finalCallback = onFinal
            let metrics = ASRMetrics(connectionMS:readyAt.map{$0.timeIntervalSince(startedAt)*1000} ?? 0,
                queuedAtEndMS:queuedAtEndMS,uploadTailMS:finishAt.flatMap{finish in endAt.map{finish.timeIntervalSince($0)*1000}} ?? 0,
                serverFinalMS:finishAt.map{now.timeIntervalSince($0)*1000} ?? 0,endToFinalMS:latency,previews:previewCount)
            emitMetrics(metrics)
            cancelOnQueue()
            if let finalCallback { deliver { finalCallback(text,latency) } }
        case "task-failed":
            // Display bounded code identifiers only; never echo error_message
            // or request payloads, which can contain credential/audio data.
            let raw=header["error_code"] as? String ?? "unknown"
            let safeRaw = raw.hasPrefix("sk-") ? "redacted" : raw
            let code=String(safeRaw.prefix(64).filter{$0.isASCII && ($0.isLetter || $0.isNumber || $0=="_" || $0=="-" || $0==".")})
            IMicLog.write("mac.asr", "task failed code=\(code) queued=\(queuedBytes)")
            if retryWithoutVocabulary(code:code) {return}
            let issue = CloudFailure.classify(code: code, message: header["error_message"] as? String ?? "")
            reportFailure(issue)
            failOnQueue(issue.title(service: L10n.text("Model Studio")), code: issue.linkCode)
        default:break
        }
    }
    func cancel() {
        locked { callbacksCancelled = true }
        workQueue.async { self.cancelOnQueue() }
    }
    private func cancelOnQueue() {
        cancelled=true;timer?.cancel();timer=nil;startupTimer?.cancel();startupTimer=nil
        deadlineID += 1
        locked { _completionDeadline=nil }
        queue.removeAll();queueHead=0;queueOffset=0;queuedBytes=0
        transport?.cancel();transport=nil
        clearCallbacks()
    }
    private func failTransport(_ error: Error) {
        guard !cancelled else { return }
        let ns = error as NSError
        let issue = CloudFailure.classify(status: ns.domain == "iMic.ASR.HTTP" ? ns.code : 0, error: error)
        reportFailure(issue)
        failOnQueue(issue.title(service: L10n.text("Model Studio")), code: issue.linkCode)
    }
    private func failOnQueue(_ message:String, code: String = "asr"){
        guard !cancelled else{return}
        IMicLog.write("mac.asr", "fail reason=\(message) queued=\(queuedBytes)")
        locked { _failureCode = code }
        let errorCallback = onError
        cancelOnQueue()
        if let errorCallback { deliver { errorCallback(message) } }
    }
}
