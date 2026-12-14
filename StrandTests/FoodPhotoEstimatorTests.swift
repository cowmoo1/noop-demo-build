import XCTest
@testable import Strand

/// 12.1.8: the food-photo estimate parser and the per-gram calorie arithmetic.
final class FoodPhotoEstimatorTests: XCTestCase {

    func testParsesFencedJSONAndDoesTheGramMath() {
        let reply = """
        Here you go:
        ```json
        {"items":[{"name":"Rice","grams":180,"kcal_per_100g":130,"kcal":999,"protein_g":4.8,"carbs_g":50,"fat_g":0.5},
                  {"name":"Chicken breast","grams":"150 g","kcal_per_100g":"165","protein_g":46}]}
        ```
        """
        let items = FoodPhotoEstimator.parse(reply)
        XCTAssertEqual(items?.count, 2)
        // NOOP's math wins over the model's own total: 180 g × 130 / 100 = 234.
        XCTAssertEqual(items?[0].resolvedKcal, 234)
        XCTAssertEqual(items?[1].grams, 150)
        XCTAssertEqual(items?[1].resolvedKcal, 248)   // 247.5 rounded
    }

    func testFallsBackToModelTotalWithoutWeight() {
        let items = FoodPhotoEstimator.parse(#"[{"name":"Apple","kcal":95}]"#)
        XCTAssertEqual(items?.first?.resolvedKcal, 95)
    }

    func testEmptyAndGarbage() {
        XCTAssertEqual(FoodPhotoEstimator.parse(#"{"items":[]}"#)?.count, 0)
        XCTAssertNil(FoodPhotoEstimator.parse("no json here"))
    }

    func testDayTotalsKeepMissingMacrosMissing() {
        let d = Date()
        let t = FoodLogMath.totals([
            FoodEntry(at: d, name: "A", kcal: 200, proteinG: 10),
            FoodEntry(at: d, name: "B", kcal: 300),
        ])
        XCTAssertEqual(t.kcal, 500)
        XCTAssertEqual(t.proteinG, 10)
        XCTAssertTrue(t.hasProtein)
        XCTAssertFalse(t.hasCarbs)
    }

    @MainActor
    func testPendingNotesStayOutOfTotalsAndGoToTheTable() {
        let d = Date()
        let list = [FoodEntry(at: d, name: "eggs, \"big\"", kcal: 0, source: "note", note: "eggs, \"big\""),
                    FoodEntry(at: d, name: "Toast", kcal: 90, source: "ai-text")]
        XCTAssertEqual(FoodLogMath.totals(list).kcal, 90)
        let csv = FoodLogStore.csv(list)
        XCTAssertTrue(csv.hasPrefix("date,time,typed,item"))
        XCTAssertTrue(csv.contains("\"eggs, \"\"big\"\"\""))
    }

    func testOldEntriesStillDecode() throws {
        let old = #"[{"at":0,"edited":false,"id":"00000000-0000-0000-0000-000000000001","kcal":95,"name":"Apple","source":"manual"}]"#
        let list = try JSONDecoder.foodLog.decode([FoodEntry].self, from: Data(old.utf8))
        XCTAssertNil(list.first?.note)
    }

    func testUserPromptCarriesScaleWeightAndNote() {
        let p = FoodPhotoEstimator.userPrompt(note: "fried in butter", scaleGrams: 212.4)
        XCTAssertTrue(p.contains("212 g"))
        XCTAssertTrue(p.contains("fried in butter"))
    }
}
