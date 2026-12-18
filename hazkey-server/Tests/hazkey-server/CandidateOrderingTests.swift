import XCTest
import KanaKanjiConverterModule

@testable import hazkey_server

/// 予測表示時の候補3段並び (補完的予測 → 通常変換 → タイポ修正) のテスト
///
/// numSuggestions は未フォーカスのサジェスト表示数、numCandidatesPerPage は
/// 変換モード (候補リストへフォーカスした状態) の1ページ表示数を意味する
/// 未フォーカスでは3段の優先順位のまま全体で numSuggestions 件までしか表示せず、
/// 変換モードでは補完的予測を numCandidatesPerPage 件 (1ページ分) まで表示し、
/// 通常変換はページ数で切らず項目自体をフルに返して、タイポ修正候補はその後ろへ追加する
/// numSuggestions は変換モードの予測段の上限には使わない
/// 非補完的な予測候補は除去して通常変換 (mainResults) を優先する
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
        // タイポ修正候補が出る場合は、非訂正候補より後ろに並ぶ
        let typoIndices = result.candidates.indices.filter { result.candidates[$0].isTypoCorrection }
        if let firstTypo = typoIndices.first {
            XCTAssertTrue(
                result.candidates[firstTypo...].allSatisfy(\.isTypoCorrection),
                "typo correction candidates must be the last tier: \(result.candidates.map(\.text))")
        }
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
}
