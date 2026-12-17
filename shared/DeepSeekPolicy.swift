import Foundation

/// DeepSeek 润色的结果守门员：转写整理器绝不应该回答或执行用户口述中的问题。
public enum DeepSeekPolicy {
    private static let questionMarkers = [
        "吗", "呢", "？", "?", "是否", "能不能", "可不可以", "怎么", "为什么", "如何"
    ]
    private static let requestMarkers = [
        "帮我", "帮忙", "麻烦", "给我", "替我"
    ]
    private static let answerPrefixes = [
        "可以", "好的", "行", "不行", "当然", "是的", "没问题", "明白", "收到"
    ]

    /// 译文中的问句标记：各语言问号，以及日语、韩语、中文常见的句末疑问词。
    private static let translatedQuestionMarkers = [
        "?", "？", "か", "까", "나요", "니", "吗", "呢", "乎", "耶", "否"
    ]

    /// 高置信度口语反悔/改口过渡短语：不含容易出现在普通叙述中的宽泛词（如裸「说错了」「重说」「算了还是」）。
    /// 命中时不对整段关闭守门，而是仅以最后一个改口标记之后的「最终意图片段」作为基线执行原有守门。
    private static let chineseSelfCorrectionMarkers = [
        "不不不", "不对不对", "不对，我是", "不对,我是", "不对，应该", "不对，改", "不对，换",
        "不对，算了", "不是，我是说", "不是,我是说", "不是我是说", "，说错了，", ",说错了,",
        "算了改成", "算了，改成", "算了,改成", "算了直接", "算了，直接", "算了,直接",
        "算了换", "算了，换", "算了取消", "算了，取消", "撤回刚才"
    ]

    private static let englishSelfCorrectionMarkers = [
        "no no no", "wait no", "wait, no", "scratch that",
        "actually, never mind", "i meant to say", "sorry, i mean", "no, i mean"
    ]

    private static let trimSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "，,。！？!?：:、；;"))

    /// 返回最后一个高置信度口语改口标记之后的最终意图片段；若无改口或尾部为空则返回 nil。
    public static func effectiveSelfCorrectionTail(_ source: String) -> String? {
        var latestEnd: String.Index?
        for marker in chineseSelfCorrectionMarkers {
            if let range = source.range(of: marker, options: .backwards) {
                if latestEnd == nil || range.upperBound > latestEnd! {
                    latestEnd = range.upperBound
                }
            }
        }
        for marker in englishSelfCorrectionMarkers {
            if let range = source.range(of: marker, options: [.backwards, .caseInsensitive]) {
                if latestEnd == nil || range.upperBound > latestEnd! {
                    latestEnd = range.upperBound
                }
            }
        }
        guard let latestEnd else { return nil }
        let tail = source[latestEnd...].trimmingCharacters(in: trimSet)
        return tail.isEmpty ? nil : tail
    }

    /// 判断口述中是否包含高置信度的自我纠正/撤回前半句信号。
    public static func hasSpokenSelfCorrection(_ source: String) -> Bool {
        effectiveSelfCorrectionTail(source) != nil
    }

    /// 文言文允许凝练压缩；其他模式沿用翻译守门，终端始终使用单行校验。
    public static func isAcceptable(raw: String, polished: String, options: PolishOptions) -> Bool {
        if options.isCommand { return isAcceptable(raw: raw, polished: polished, output: .command) }
        if options.mode != .classical || options.output != .chinese {
            return isAcceptable(raw: raw, polished: polished, output: options.output)
        }
        let source = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = polished.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !result.isEmpty else { return false }
        let baseline = effectiveSelfCorrectionTail(source) ?? source
        return isAcceptableTranslation(source: baseline, result: result, minimumRatio: 0.12)
    }

    public static func isAcceptable(raw: String, polished: String, output: PolishOutput = .original) -> Bool {
        let source = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = polished.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !result.isEmpty else { return false }

        // 命中高置信度改口时，以最后一个改口标记之后的「最终意图片段」作为基线执行全套守门，
        // 既允许剔除被否定的前半句，也不放过最终意图中的代答、丢问句或过度压缩。
        let baseline = effectiveSelfCorrectionTail(source) ?? source

        switch output {
        case .command: return isAcceptableCommand(result)
        case .chinese, .english, .japanese, .korean:
            return isAcceptableTranslation(source: baseline, result: result)
        case .original: break
        }

        // 过度缩短通常意味着模型在总结/回答，而不是整理。
        if baseline.count >= 12, Double(result.count) < Double(baseline.count) * 0.45 {
            return false
        }

        let sourceHasQuestion = questionMarkers.contains { baseline.contains($0) }
        let resultHasQuestion = questionMarkers.contains { result.contains($0) }
        if sourceHasQuestion, !resultHasQuestion {
            return false
        }

        let sourceHasRequest = requestMarkers.contains { baseline.contains($0) }
        let resultHasRequest = requestMarkers.contains { result.contains($0) }
        if sourceHasRequest, !resultHasRequest,
           Double(result.count) < Double(baseline.count) * 0.80 {
            return false
        }

        // 原句是问句时，结果不能突然以“可以/好的/当然”等答复开头。
        if sourceHasQuestion,
           answerPrefixes.contains(where: { result.hasPrefix($0) }),
           !answerPrefixes.contains(where: { baseline.hasPrefix($0) }) {
            return false
        }

        return true
    }

    /// 终端命令必须是单行：输入路径会把换行当作回车投递，多行结果可能被 shell 直接执行。
    static func isAcceptableCommand(_ result: String) -> Bool {
        guard result.rangeOfCharacter(from: .newlines) == nil,
              // No tabs either: zsh completion would rewrite the line being typed.
              result.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              result.count <= 1_000,
              !result.contains("```"),
              !result.hasPrefix("$ ") else { return false }
        return true
    }

    /// 跨语言时字符数不可比（中文一字三字节、英文一词多字母），用 UTF-8 字节量判断是否被总结或代答。
    static func isAcceptableTranslation(source: String, result: String, minimumRatio: Double = 0.3) -> Bool {
        if source.count >= 12, Double(result.utf8.count) < Double(source.utf8.count) * minimumRatio {
            return false
        }
        // 只看问号、「吗」与句末「呢」；「然后呢，」「这个呢，」等句中停顿语气词不是问句，
        // 润色去掉后不应触发拒收。「怎么」「如何」常出现在陈述句里，译文没有问号也属正常。
        let sourceHasQuestion = source.contains("?") || source.contains("？")
            || source.contains("吗") || source.hasSuffix("呢")
        let resultHasQuestion = translatedQuestionMarkers.contains { result.contains($0) }
        return !sourceHasQuestion || resultHasQuestion
    }
}
