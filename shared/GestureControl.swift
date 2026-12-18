import Foundation

/// A ready revision is a lease for the current idle pipeline, never a timer estimate.
public struct LinkGestureLease {
    public private(set) var revision = 0
    public private(set) var ready = false
    public init() {}
    public mutating func update(ready: Bool) {
        revision += 1
        self.ready = ready
    }
    public func permits(_ revision: Int?) -> Bool { ready && revision == self.revision }
}

/// Upward movement keeps the normal delete feel, then progressively extends to the top.
public struct StringClearStretch {
    public let distance: CGFloat
    public let depth: CGFloat
    public init(distance: CGFloat, depth: CGFloat) {
        self.distance = max(100, distance)
        self.depth = max(0, depth)
    }
    public func pull(normal: CGFloat, translation: CGFloat, limit: CGFloat, origin: CGFloat = 0) -> CGFloat {
        guard translation < 0 else { return normal }
        let free = min(distance * 0.35, limit / 0.72)
        let p = min(1, max(0, (-translation - free) / max(1, distance - free)))
        let blend = p * p * (3 - 2 * p)
        return normal + (-depth - origin - normal) * blend
    }
}

/// Contact, dissolve, then a finite elastic return. Sampled on the existing display clock.
public struct StringClearFeedback {
    public struct Frame {
        public let pull: CGFloat
        public let opacity: Double
        public let zone: Double
        public let finished: Bool
    }
    public let initialPull: CGFloat
    public let depth: CGFloat
    public init(initialPull: CGFloat, depth: CGFloat) {
        self.initialPull = initialPull
        self.depth = max(0, depth)
    }
    public func frame(at elapsed: Double, reducedMotion: Bool) -> Frame {
        let t = max(0, elapsed)
        func smooth(_ p: Double) -> Double {
            let p = min(1, max(0, p))
            return p * p * (3 - 2 * p)
        }
        if t < 0.22 {
            let arrival = CGFloat(smooth(t / 0.065))
            let shake = reducedMotion ? 0 : CGFloat(sin(t * 95) * 3 * exp(-t * 24))
            return Frame(pull: initialPull + (-depth - initialPull) * arrival + shake,
                         opacity: 1 - smooth((t - 0.08) / 0.14),
                         zone: 1 - smooth((t - 0.08) / 0.18), finished: false)
        }
        guard t < 0.70 else { return Frame(pull: 0, opacity: 1, zone: 0, finished: true) }
        let r = t - 0.22
        let response = reducedMotion ? (1 + 22 * r) * exp(-22 * r)
            : exp(-16 * r) * (cos(28 * r) + 16 / 28 * sin(28 * r))
        return Frame(pull: -depth * CGFloat(response), opacity: smooth(r / 0.055),
                     zone: 1 - smooth((t - 0.08) / 0.18), finished: false)
    }
}

/// Outward-only teeth: one pulse per new distance notch, no catch-up buzz or jitter replay.
public struct StringPullRatchet {
    private var highest = 0
    private var lastPulse = -Double.infinity
    public init() {}
    public mutating func advance(distance: CGFloat, now: Double) -> Bool {
        let notch = max(0, Int((distance - 24) / 22))
        guard notch > highest else { return false }
        highest = notch
        guard now - lastPulse >= 0.045 else { return false }
        lastPulse = now
        return true
    }
}

/// Accumulates visual characters on the string across consecutive utterances until
/// the user explicitly launches (`fire`) or clears (`reset`). Separates tentative
/// live-preview characters of the active utterance from:
/// 1) committed (pasted on Mac) load that arms Return launch, and
/// 2) pending-resend (retained on focus loss) load that stays on the string without
///    arming a bare Return until explicitly redelivered or discarded.
public struct ReceiverLoadBuffer: Equatable {
    public static let maximumVisualLoad = 512

    public private(set) var previous = ""
    public private(set) var previousCount = 0
    public private(set) var queued: [Character] = []
    public private(set) var head = 0
    public private(set) var currentUtteranceID: UInt64 = 0
    public private(set) var hasActiveUtterance = false
    public private(set) var activeUtteranceCommitted = false
    public private(set) var activeUtteranceRetained = false
    public private(set) var currentUtteranceDeposited = 0
    public private(set) var committedDeposited = 0
    public private(set) var committedUtteranceCount = 0
    public private(set) var pendingResendDeposited = 0
    public private(set) var pendingResendSegments: [String] = []
    public private(set) var pendingResendUtteranceIDs: [UInt64] = []
    public private(set) var suspended = false

    public var hasPending: Bool { head < queued.count }
    public var pendingCount: Int { queued.count - head }
    public var totalDeposited: Int {
        min(Self.maximumVisualLoad, committedDeposited + pendingResendDeposited + currentUtteranceDeposited)
    }
    /// True only when at least one utterance has been confirmed pasted on Mac and not yet launched/cleared.
    public var hasCommittedLoad: Bool { committedUtteranceCount > 0 || committedDeposited > 0 }
    public var hasUnlaunchedLoad: Bool { hasCommittedLoad }
    /// True when one or more recognized utterances were retained on the string because Mac did not type them.
    public var hasPendingResend: Bool { !pendingResendSegments.isEmpty }
    public var pendingResendCount: Int { pendingResendSegments.count }
    public var pendingResendText: String { Self.joinPendingSegments(pendingResendSegments) }

    public init() {}

    public static func joinPendingSegments(_ segments: [String]) -> String {
        var result = ""
        for raw in segments {
            let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if result.isEmpty {
                result = piece
            } else if needsSpaceBetween(result, piece) {
                result += " " + piece
            } else {
                result += piece
            }
        }
        return result
    }

    private static func needsSpaceBetween(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = lhs.last, let right = rhs.first else { return false }
        if left.isASCII && right.isASCII {
            return !left.isWhitespace && !right.isWhitespace
        }
        return false
    }

    /// Start a new tentative utterance without wiping committed or pending-resend characters already on the string.
    @discardableResult
    public mutating func beginUtterance() -> UInt64 {
        currentUtteranceID &+= 1
        hasActiveUtterance = true
        activeUtteranceCommitted = false
        activeUtteranceRetained = false
        currentUtteranceDeposited = 0
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        suspended = false
        return currentUtteranceID
    }

    /// Confirm the active utterance was actually delivered to Mac; its dots become committed load.
    public mutating func commitUtterance() {
        guard hasActiveUtterance, !activeUtteranceCommitted, !activeUtteranceRetained else { return }
        committedDeposited = min(Self.maximumVisualLoad, committedDeposited + currentUtteranceDeposited)
        currentUtteranceDeposited = 0
        committedUtteranceCount += 1
        activeUtteranceCommitted = true
    }

    /// Retain the active utterance on the string because Mac blocked typing (e.g. focus lost).
    /// Preserves dots and full text for resending without arming bare Return (`hasCommittedLoad`).
    @discardableResult
    public mutating func retainUtterance(text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        if !hasActiveUtterance {
            _ = beginUtterance()
        }
        guard !activeUtteranceCommitted, !activeUtteranceRetained else { return false }
        if currentUtteranceDeposited == 0 && !hasPending {
            let wasSuspended = suspended
            suspended = false
            _ = update(text: clean)
            suspended = wasSuspended
        }
        pendingResendDeposited = min(Self.maximumVisualLoad, pendingResendDeposited + currentUtteranceDeposited)
        currentUtteranceDeposited = 0
        pendingResendSegments.append(clean)
        pendingResendUtteranceIDs.append(currentUtteranceID)
        activeUtteranceRetained = true
        return true
    }

    /// Promote retained pending-resend text to committed load after Mac confirms typing (without Return).
    public mutating func promotePendingResendToCommitted() {
        guard hasPendingResend else { return }
        committedDeposited = min(Self.maximumVisualLoad, committedDeposited + pendingResendDeposited)
        committedUtteranceCount += pendingResendSegments.count
        pendingResendDeposited = 0
        pendingResendSegments.removeAll(keepingCapacity: true)
        pendingResendUtteranceIDs.removeAll(keepingCapacity: true)
        if activeUtteranceRetained {
            activeUtteranceRetained = false
            activeUtteranceCommitted = true
        }
    }

    /// Discard pending-resend text without affecting earlier committed load already typed on Mac.
    /// Returns the discarded utterance IDs so the surface can remove only those dots.
    @discardableResult
    public mutating func discardPendingResend() -> [UInt64] {
        guard !pendingResendSegments.isEmpty || pendingResendDeposited > 0 else { return [] }
        let discardedIDs = pendingResendUtteranceIDs
        pendingResendSegments.removeAll(keepingCapacity: true)
        pendingResendUtteranceIDs.removeAll(keepingCapacity: true)
        pendingResendDeposited = 0
        if activeUtteranceRetained {
            previous = ""
            previousCount = 0
            queued.removeAll(keepingCapacity: true)
            head = 0
            currentUtteranceDeposited = 0
            hasActiveUtterance = false
            activeUtteranceRetained = false
        }
        return discardedIDs
    }

    /// Roll back an uncommitted/unretained utterance (cancelled, too short, failed, or auto-typing off).
    /// Returns the rolled-back utteranceID so the surface can remove only that utterance's dots,
    /// leaving all previously committed and pending-resend dots intact.
    @discardableResult
    public mutating func rollbackUtterance() -> UInt64? {
        guard hasActiveUtterance, !activeUtteranceCommitted, !activeUtteranceRetained else { return nil }
        let rolledBackID = currentUtteranceID
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        currentUtteranceDeposited = 0
        hasActiveUtterance = false
        activeUtteranceCommitted = false
        activeUtteranceRetained = false
        suspended = true
        return rolledBackID
    }

    /// Resume ingestion after a transient UI or lifecycle pause while preserving settled dots.
    public mutating func resume() {
        suspended = false
    }

    @discardableResult
    public mutating func update(text: String) -> [Character] {
        guard hasActiveUtterance, !activeUtteranceRetained, !suspended, text != previous else { return [] }
        let revision = TextRevision(from: previous, to: text)
        let count = previousCount - revision.deleteCount + revision.insertion.count
        let appended = max(0, count - previousCount)
        var added: [Character] = []
        if appended > 0 {
            if head == queued.count {
                queued.removeAll(keepingCapacity: true)
                head = 0
            } else if head > 512, head > queued.count / 2 {
                queued.removeFirst(head)
                head = 0
            }
            for character in revision.insertion.suffix(appended)
                where !character.isWhitespace && !character.isPunctuation {
                queued.append(character)
                added.append(character)
            }
            // Keep pending queue bounded so bursty transcripts cannot grow unboundedly.
            let overflow = (queued.count - head) - Self.maximumVisualLoad
            if overflow > 0 {
                head += overflow
            }
        }
        previous = text
        previousCount = count
        return added
    }

    public func peek(offset: Int = 0) -> Character? {
        let index = head + offset
        return index < queued.count ? queued[index] : nil
    }

    @discardableResult
    public mutating func consume() -> Character? {
        guard head < queued.count else { return nil }
        let character = queued[head]
        head += 1
        if hasActiveUtterance && activeUtteranceCommitted {
            committedDeposited = min(Self.maximumVisualLoad, committedDeposited + 1)
        } else if hasActiveUtterance && activeUtteranceRetained {
            pendingResendDeposited = min(Self.maximumVisualLoad, pendingResendDeposited + 1)
        } else if hasActiveUtterance {
            currentUtteranceDeposited = min(Self.maximumVisualLoad, currentUtteranceDeposited + 1)
        }
        return character
    }

    /// Launch (`return` gesture or `type_and_return` resend) shoots and clears all accumulated load.
    public mutating func fire() {
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        committedDeposited = 0
        committedUtteranceCount = 0
        pendingResendDeposited = 0
        pendingResendSegments.removeAll(keepingCapacity: true)
        pendingResendUtteranceIDs.removeAll(keepingCapacity: true)
        currentUtteranceDeposited = 0
        hasActiveUtterance = false
        activeUtteranceCommitted = false
        activeUtteranceRetained = false
        suspended = true
    }

    /// Pause ingestion and drop unconsumed transient queue without wiping settled or held load.
    public mutating func suspendInFlight() {
        if head < queued.count {
            let dropped = queued.count - head
            previousCount = max(0, previousCount - dropped)
        }
        queued.removeAll(keepingCapacity: true)
        head = 0
        suspended = true
    }

    /// Explicit clear (`clear` gesture, target Mac switch, or full reset).
    public mutating func reset() {
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        hasActiveUtterance = false
        activeUtteranceCommitted = false
        activeUtteranceRetained = false
        currentUtteranceDeposited = 0
        committedDeposited = 0
        committedUtteranceCount = 0
        pendingResendDeposited = 0
        pendingResendSegments.removeAll(keepingCapacity: true)
        pendingResendUtteranceIDs.removeAll(keepingCapacity: true)
        suspended = false
    }
}
