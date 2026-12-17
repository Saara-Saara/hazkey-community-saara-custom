import XCTest
import KanaKanjiConverterModule

@testable import hazkey_server

/// 予測表示時の候補3段並び (補完的予測 → 通常変換 → タイポ修正) のテスト
///
/// 従来はサジェスト上限が numSuggestions (既定3) で、予測候補が枠を食って
/// 通常変換候補がほぼ表示されなかった。第1段階では枠を
/// numSuggestions + numCandidatesPerPage へ広げ、非補完的な予測候補を除去して
/// 通常変換 (mainResults) を優先し、タイポ修正候補を末尾へ移す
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

    func testSuggestionPageSizeExpandsWithPrediction() throws {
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
        // 予測枠3 + 通常変換枠9 = 12 が1ページ分になる
        XCTAssertEqual(result.pageSize, 12)
        XCTAssertLessThanOrEqual(result.candidates.count, 12)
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
