import XCTest
import KanaKanjiConverterModule

@testable import hazkey_server

/// 予測表示時の候補並び (補完的予測 → タイポ修正の補完的予測 → 単漢字ブロック → 通常変換 → タイポ修正) のテスト
///
/// numSuggestions は未フォーカスのサジェスト表示数、numCandidatesPerPage は
/// 変換モード (候補リストへフォーカスした状態) の1ページ表示数を意味する
/// 未フォーカスでは単漢字ブロックを除く4段の優先順位のまま全体で numSuggestions 件までしか表示せず、
/// 変換モードでは補完的予測と単漢字ブロックを numCandidatesPerPage 件 (1ページ分) まで表示し、
/// 通常変換はページ数で切らず項目自体をフルに返して、タイポ修正候補はその後ろへ追加する
/// numSuggestions は変換モードの予測段の上限には使わない
/// 非補完的な予測候補は除去して通常変換 (mainResults) を優先する
/// 単漢字ブロックは変換モードのみで、通常変換 (Henkan) の並びは変えない
final class CandidateOrderingTests: HazkeyTestCase {
    private func makeCandidate(text: String, ruby: String) -> Candidate {
        Candidate(
            text: text,
            value: 0,
            composingCount: .surfaceCount(ruby.count),
            lastMid: MIDData.一般.mid,
            data: [
                .init(word: text, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: 0)
            ]
        )
    }

    func testComplementaryPredictionsKeepsOnlyLongerThanReading() {
        // 読み長3に対して、rubyCount 5と4が補完的、3と2は非補完的
        let predictions = [
            makeCandidate(text: "補完1", ruby: "アイアイウ"),
            makeCandidate(text: "通常相当", ruby: "アイウ"),
            makeCandidate(text: "部分読み", ruby: "アイ"),
            makeCandidate(text: "補完2", ruby: "アイアイ"),
        ]
        let kept = HazkeyServerState.complementaryPredictions(
            in: predictions, readingLength: 3, limit: 10)
        XCTAssertEqual(kept.map(\.text), ["補完1", "補完2"])
    }

    func testComplementaryPredictionsRespectsRankLimit() {
        let predictions = [
            makeCandidate(text: "補完1", ruby: "アイアイウ"),
            makeCandidate(text: "補完2", ruby: "アイアイ"),
            makeCandidate(text: "補完3", ruby: "アイアイエ"),
        ]
        let kept = HazkeyServerState.complementaryPredictions(
            in: predictions, readingLength: 3, limit: 2)
        XCTAssertEqual(kept.map(\.text), ["補完1", "補完2"])
    }

    func testComplementaryPredictionsFillsLimitAfterFiltering() {
        // 非補完的な予測候補が上位に並んでも、補完的予測だけで上限まで埋める
        let predictions = [
            makeCandidate(text: "通常相当1", ruby: "アイウ"),
            makeCandidate(text: "通常相当2", ruby: "アイウ"),
            makeCandidate(text: "補完1", ruby: "アイアイウ"),
            makeCandidate(text: "補完2", ruby: "アイアイ"),
            makeCandidate(text: "補完3", ruby: "アイアイエ"),
        ]
        let kept = HazkeyServerState.complementaryPredictions(
            in: predictions, readingLength: 3, limit: 3)
        XCTAssertEqual(kept.map(\.text), ["補完1", "補完2", "補完3"])
    }

    func testFocusedSuggestionShowsFullTiersWithConversionPageSize() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.numSuggestions = 3
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "かんじ" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        let response = state.getCandidates(is_suggest: true, focused: true)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        // 変換モードの1ページ表示数は numCandidatesPerPage
        // 候補総数はそれを超え、ページ送りで全段へ到達できる
        XCTAssertEqual(result.pageSize, 9)
        XCTAssertGreaterThan(result.candidates.count, Int(result.pageSize))
        // 変換モードの総数は numSuggestions + numCandidatesPerPage で止まらない
        let nonTypoCount = result.candidates.filter { !$0.isTypoCorrection }.count
        XCTAssertGreaterThan(
            nonTypoCount, 12,
            "focused tiers must not stop at numSuggestions + numCandidatesPerPage: \(result.candidates.map(\.text))")
        // 通常変換候補が予測枠に押し出されず表示される
        XCTAssertTrue(
            result.candidates.map(\.text).contains("漢字"),
            "main conversion candidate missing: \(result.candidates.map(\.text))")
        // 同じ表記が段をまたいで重複しない
        XCTAssertEqual(
            Set(result.candidates.map(\.text)).count, result.candidates.count,
            "duplicate candidate texts across tiers: \(result.candidates.map(\.text))")
    }

    func testUnfocusedSuggestionShowsOnlyNumSuggestions() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.numSuggestions = 3
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "かんじ" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        let response = state.getCandidates(is_suggest: true)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        // 未フォーカスでは全体で numSuggestions 件までしか表示しない
        XCTAssertEqual(result.pageSize, 3)
        XCTAssertLessThanOrEqual(
            result.candidates.count, 3,
            "unfocused suggestion must be capped: \(result.candidates.map(\.text))")
    }

    func testNormalConversionPageSizeUnchanged() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.numSuggestions = 3
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "かんじ" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        let response = state.getCandidates(is_suggest: false)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        XCTAssertEqual(result.pageSize, 9)
    }

    /// タイポ修正の補完的予測が2段目として通常変換より前に並ぶことを検証する
    ///
    /// ありがっっとう (促音の連打がトリガー) は ありがとう への訂正が提示され、訂正後の読みからの補完的予測
    /// (ありがとうございます等) がタイポ修正候補として通常変換の段より前に現れる
    /// 4段目の訂正候補 (ありがとう) は通常変換の後ろに残る
    func testTypoComplementaryPredictionIsSecondTierWhenFocused() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.useTypoCorrection = true
        state.serverConfig.currentProfile.numSuggestions = 3
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults
        // 打鍵時の時間予算による省略で結果が揺れないよう、予算は十分に長くする
        state.typoTimeBudget = .seconds(10)
        state.typoEvaluationBudget = .seconds(10)

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "ありがっっとう" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        // 最初の冷えた変換は時間予算を超えることがあるため、通常変換を1回実行して温める
        XCTAssertEqual(state.getCandidates(is_suggest: false).status, .success)
        let response = state.getCandidates(is_suggest: true, focused: true)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        let typoIndices = result.candidates.indices.filter { result.candidates[$0].isTypoCorrection }
        let nonTypoIndices = result.candidates.indices.filter { !result.candidates[$0].isTypoCorrection }
        XCTAssertFalse(
            typoIndices.isEmpty,
            "typo correction candidates missing: \(result.candidates.map(\.text))")
        // 2段目があるため、最初のタイポ修正候補は通常変換の末尾より前に現れる
        if let firstTypo = typoIndices.first, let lastNonTypo = nonTypoIndices.last {
            XCTAssertLessThan(
                firstTypo, lastNonTypo,
                "typo complementary predictions must precede the main tier: \(result.candidates.map(\.text))")
        }
        // 同じ表記が段をまたいで重複しない
        XCTAssertEqual(
            Set(result.candidates.map(\.text)).count, result.candidates.count,
            "duplicate candidate texts across tiers: \(result.candidates.map(\.text))")
    }

    /// 読みベース訂正 (同一かな重複) の補完的予測も2段目として通常変換より前に並ぶことを検証する
    ///
    /// ありががとう はトリガーを持たないが、重複除去で ありがとう への訂正が提示され、
    /// 訂正後の読みからの補完的予測がタイポ修正候補として通常変換の段より前に現れる
    func testReadingBasedTypoComplementaryPredictionIsSecondTierWhenFocused() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.useTypoCorrection = true
        state.serverConfig.currentProfile.numSuggestions = 3
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults
        state.typoTimeBudget = .seconds(10)
        state.typoEvaluationBudget = .seconds(10)

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "ありががとう" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        XCTAssertEqual(state.getCandidates(is_suggest: false).status, .success)
        let response = state.getCandidates(is_suggest: true, focused: true)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        let typoIndices = result.candidates.indices.filter { result.candidates[$0].isTypoCorrection }
        let nonTypoIndices = result.candidates.indices.filter { !result.candidates[$0].isTypoCorrection }
        XCTAssertFalse(
            typoIndices.isEmpty,
            "typo correction candidates missing: \(result.candidates.map(\.text))")
        if let firstTypo = typoIndices.first, let lastNonTypo = nonTypoIndices.last {
            XCTAssertLessThan(
                firstTypo, lastNonTypo,
                "typo complementary predictions must precede the main tier: \(result.candidates.map(\.text))")
        }
        XCTAssertEqual(
            Set(result.candidates.map(\.text)).count, result.candidates.count,
            "duplicate candidate texts across tiers: \(result.candidates.map(\.text))")
    }

    /// 未フォーカスではタイポ修正の補完的予測も含めて全体で numSuggestions 件までになることを検証する
    func testUnfocusedSuggestionKeepsTypoPredictionWithinNumSuggestions() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.useTypoCorrection = true
        state.serverConfig.currentProfile.numSuggestions = 5
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults
        state.typoTimeBudget = .seconds(10)
        state.typoEvaluationBudget = .seconds(10)

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "ありがっっとう" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        XCTAssertEqual(state.getCandidates(is_suggest: false).status, .success)
        let response = state.getCandidates(is_suggest: true)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        XCTAssertEqual(result.pageSize, 5)
        XCTAssertLessThanOrEqual(
            result.candidates.count, 5,
            "unfocused suggestion must be capped: \(result.candidates.map(\.text))")
        XCTAssertTrue(
            result.candidates.contains(where: \.isTypoCorrection),
            "typo correction candidate must fit in the unfocused frame: \(result.candidates.map(\.text))")
        XCTAssertEqual(
            Set(result.candidates.map(\.text)).count, result.candidates.count,
            "duplicate candidate texts across tiers: \(result.candidates.map(\.text))")
    }

    func testSingleKanjiCandidatesKeepsOnlyExactReadingSingleKanji() {
        // 読み長2に対して、漢字1文字かつ読み全体一致だけが単漢字ブロックの対象
        let main = [
            makeCandidate(text: "漢字", ruby: "カンジ"),
            makeCandidate(text: "漢", ruby: "カン"),
            makeCandidate(text: "カン", ruby: "カン"),
            makeCandidate(text: "感", ruby: "カン"),
            makeCandidate(text: "管", ruby: "カンイ"),
            makeCandidate(text: "7", ruby: "カン"),
            makeCandidate(text: "幹", ruby: "カン"),
        ]
        let kept = HazkeyServerState.singleKanjiCandidates(
            in: main, readingLength: 2, limit: 10)
        XCTAssertEqual(kept.map(\.text), ["漢", "感", "幹"])
    }

    func testSingleKanjiCandidatesRespectsLimitAndExcluding() {
        // 先行段で出力済みの表記は除き、後続で補って上限まで埋める
        let main = [
            makeCandidate(text: "漢", ruby: "カン"),
            makeCandidate(text: "感", ruby: "カン"),
            makeCandidate(text: "幹", ruby: "カン"),
            makeCandidate(text: "管", ruby: "カン"),
            makeCandidate(text: "感", ruby: "カン"),
        ]
        let kept = HazkeyServerState.singleKanjiCandidates(
            in: main, readingLength: 2, limit: 2, excluding: ["漢"])
        XCTAssertEqual(kept.map(\.text), ["感", "幹"])
    }

    /// 変換モードでは単漢字ブロックが予測段の直後 (先頭から予測上限3件以内) に来ることを検証する
    ///
    /// かん は単漢字が多い読みで、辞書に漢・感・幹・管等が読み全体一致で含まれる前提
    /// ブロックに出た表記は通常変換段に重複して残らない
    func testSingleKanjiBlockFollowsPredictionWhenFocused() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.numSuggestions = 3
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "かん" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        let response = state.getCandidates(is_suggest: true, focused: true)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        let texts = result.candidates.map(\.text)
        let singleKanjiIndices = texts.indices.filter {
            HazkeyServerState.isSingleKanji(texts[$0])
        }
        XCTAssertFalse(
            singleKanjiIndices.isEmpty,
            "single kanji candidates missing: \(texts)")
        // 予測段は最大3件のため、単漢字ブロックの先頭は先頭から3件以内に現れる
        if let firstSingleKanji = singleKanjiIndices.first {
            XCTAssertLessThanOrEqual(
                firstSingleKanji, 3,
                "single kanji block must follow the prediction tier: \(texts)")
        }
        // 予測段 (最大3件) と単漢字ブロック (1ページ分9件) の範囲に単漢字がまとまって現れる
        let headSingleKanjiCount = texts.prefix(12).filter {
            HazkeyServerState.isSingleKanji($0)
        }.count
        XCTAssertGreaterThanOrEqual(
            headSingleKanjiCount, 5,
            "single kanji block must be gathered after the prediction tier: \(texts)")
        // ブロックに出た表記が通常変換段に重複して残らない
        XCTAssertEqual(
            Set(texts).count, texts.count,
            "duplicate candidate texts across tiers: \(texts)")
    }

    /// 未フォーカスでは単漢字ブロックを入れず、全体で numSuggestions 件までになることを検証する
    func testUnfocusedSuggestionHasNoSingleKanjiBlock() throws {
        let state = HazkeyServerState()
        state.serverConfig.currentProfile.zenzaiEnable = false
        state.serverConfig.currentProfile.numSuggestions = 3
        state.serverConfig.currentProfile.numCandidatesPerPage = 9
        state.serverConfig.currentProfile.suggestionListMode =
            .suggestionListShowPredictiveResults

        XCTAssertEqual(state.createComposingTextInstanse().status, .success)
        for character in "かん" {
            XCTAssertEqual(state.inputChar(inputString: String(character)).status, .success)
        }
        let response = state.getCandidates(is_suggest: true)
        XCTAssertEqual(response.status, .success)
        guard case .candidates(let result)? = response.payload else {
            XCTFail("Expected candidates response")
            return
        }
        XCTAssertEqual(result.pageSize, 3)
        XCTAssertLessThanOrEqual(
            result.candidates.count, 3,
            "unfocused suggestion must be capped without the single kanji block: \(result.candidates.map(\.text))")
    }
}
