// SPDX-License-Identifier: GPL-3.0-or-later
// Derived from Meltype mac/Sources/MeltypeIME/NativeCore.swift.
import Foundation
struct ImeOutput: Decodable {
    let state: ImeState
    let result: SessionResult
}

/// 打ったら効く言語モード (表示する「あ / A」)
enum LanguageMode: String, Decodable {
    case japanese = "Japanese"
    case alphanumeric = "Alphanumeric"
}

struct ImeState: Decodable {
    let languageMode: LanguageMode
    /// 入力モードを表示する時間 (ミリ秒。0 なら出さない)
    let modeIndicatorMs: Int
}

struct SessionResult: Decodable {
    let consumed: Bool
    let commits: [TextEdit]
    let view: CompositionView?
}

/// キャレットの前の removeBefore (本体が照合済み) を消してから text を入れる
struct TextEdit: Decodable {
    let text: String
    let removeBefore: String?
    let moveCaretBack: Int?
}

struct CompositionView: Decodable {
    let text: String
    let converting: Bool
    let clauses: [String]
    let selectedClause: Int
    /// 変換中の文字の中のカーソルを、末尾から何文字 (UTF-16) 前に置くか
    let caretBack: Int
    let hint: String
    let spellingSuggestion: String?
    /// 打ったキー (見えている文字と違うときだけ)
    let typedKeys: String?
    /// 一覧に出す候補 (出さないなら nil)
    let candidates: CandidateList?
}

struct CandidateList: Decodable {
    let items: [String]
    /// 候補ごとの注記 (無ければ nil)
    let notes: [String?]
    /// 候補ごとの色見本 (#rrggbbaa。無ければ nil)
    let colors: [String?]?
    let numbered: Bool
    let selected: Int
    /// 選んでいる候補の意味。候補で meaningDelayMs 止まったら注釈に出す
    let selectedMeaning: String?
    let meaningDelayMs: Int

    init(items: [String], notes: [String?], colors: [String?]? = nil, numbered: Bool, selected: Int,
         selectedMeaning: String?, meaningDelayMs: Int) {
        self.items = items
        self.notes = notes
        self.colors = colors
        self.numbered = numbered
        self.selected = selected
        self.selectedMeaning = selectedMeaning
        self.meaningDelayMs = meaningDelayMs
    }
}
