import Foundation

/// 后端 BIGINT 字段在 JSON 里 string/number 混用，需要能同时吃下两种形态。
///
/// Phase 0 实测（20 条样本，`SPIKE.md` §3）：
/// - number：`id`、`db_id`、`uid`
/// - string：`bangumi_id`、`timestamp`、`reply_to_id`
///
/// 各字段形态**稳定，未出现同字段混用**，但仍统一用本类型解码 ——
/// 后端未做约束，形态随时可能变，且成本极低。
struct FlexInt64: Hashable, Sendable, Codable {

    let value: Int64

    /// 原始 JSON 形态。回写时按原形态编码，避免把后端认字符串的字段写成数字。
    let wasString: Bool

    init(_ value: Int64, wasString: Bool = false) {
        self.value = value
        self.wasString = wasString
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()

        if let intValue = try? container.decode(Int64.self) {
            value = intValue
            wasString = false
            return
        }

        if let stringValue = try? container.decode(String.self) {
            guard let parsed = Int64(stringValue) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "FlexInt64: 字符串 \"\(stringValue)\" 不是合法整数"
                )
            }
            value = parsed
            wasString = true
            return
        }

        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "FlexInt64: 既不是数字也不是字符串"
        )
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if wasString {
            try container.encode(String(value))
        } else {
            try container.encode(value)
        }
    }
}

extension FlexInt64: CustomStringConvertible {
    var description: String { String(value) }
}

extension FlexInt64: Comparable {
    static func < (lhs: FlexInt64, rhs: FlexInt64) -> Bool { lhs.value < rhs.value }
}

extension FlexInt64: ExpressibleByIntegerLiteral {
    init(integerLiteral value: Int64) {
        self.init(value)
    }
}
