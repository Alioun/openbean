// SPDX-License-Identifier: Apache-2.0

import Foundation

/// 文字相近：去掉空白标点后，一条包含另一条，或者两两相邻字（bigram）的重合度够高
public enum TextSimilarity {
    public static func similar(_ a: String, _ b: String, threshold: Double = 0.7) -> Bool {
        closeness(a, b, threshold: threshold) != nil
    }

    /// 相近的两条有多近：共有几个 bigram，去掉空白标点后一样的最近。不相近时 nil
    static func closeness(_ a: String, _ b: String, threshold: Double = 0.7) -> Int? {
        let x = normalized(a), y = normalized(b)
        guard !x.isEmpty, !y.isEmpty else { return nil }
        if x == y { return numbers(in: a) == numbers(in: b) ? .max : nil }
        if numbersDiffer(a, b) { return nil }
        let bx = bigrams(x), by = bigrams(y), shared = bx.intersection(by).count
        if min(x.count, y.count) >= 4, x.contains(y) || y.contains(x) { return shared }
        // 按短的那条算：短的大部分都在长的里面，就算同一件事
        return Double(shared) / Double(min(bx.count, by.count)) >= threshold ? shared : nil
    }

    /// 去掉空白标点后一样，数字也一样：「1/11」不是「11/1」，「$10.00」不是「$1,000」
    static func isSame(_ a: String, _ b: String) -> Bool { normalized(a) == normalized(b) && numbers(in: a) == numbers(in: b) }

    /// 阿拉伯数字，按顺序。数字里分组用的空白和千位符不算：「1,000」和「1000」一样
    private static func numbers(in s: String) -> [Substring] {
        s.replacingOccurrences(of: #"(?<=\d)(\s+|[.,'’](?=\d{3}(?!\d)))(?=\d)"#, with: "", options: .regularExpression)
            .split { !$0.isNumber || $0.unicodeScalars.allSatisfy(\.properties.isIdeographic) }
    }

    /// 数字对不上就不是同一件事：「发票 101」不是「发票 102」。阿拉伯数字两边要一样；
    /// 中文数字也出现在「周三」「一份」这样的词里，一边可以比另一边多说几个，各说各的才算对不上
    static func numbersDiffer(_ a: String, _ b: String) -> Bool {
        func numbers(_ s: String, chinese: Bool) -> Set<Substring> {
            Set(s.split { !$0.isNumber || $0.unicodeScalars.allSatisfy(\.properties.isIdeographic) != chinese })
        }
        let x = numbers(a, chinese: true), y = numbers(b, chinese: true)
        return numbers(a, chinese: false) != numbers(b, chinese: false) || !(x.isSubset(of: y) || y.isSubset(of: x))
    }

    static func bigrams(_ s: String) -> Set<String> {
        let c = Array(s)
        guard c.count > 1 else { return c.isEmpty ? [] : [String(c)] }
        return Set((0..<(c.count - 1)).map { String(c[$0...$0 + 1]) })
    }

    /// 去掉和前面相近的条目（保留先出现的）
    public static func dedupe(_ items: [String]) -> [String] {
        var out: [String] = []
        for i in items where !out.contains(where: { similar($0, i) }) { out.append(i) }
        return out
    }

    /// 对比用：去掉空白和标点、转小写
    public static func normalized(_ s: String) -> String {
        String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
        }))
    }
}
