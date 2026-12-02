import XCTest

/// The Made badge rule the sweep uses (MenuMadeQAChecks), on made-up card labels: no app launch.
final class MenuMadeQAChecksTests: XCTestCase {
    private func card(_ label: String, addOn: Bool = false) throws -> MenuMadeQAChecks.Card {
        try XCTUnwrap(MenuMadeQAChecks.card(label: label, isAddOn: addOn))
    }

    func testAnAddOnWithoutMadeBesideAMadeDinnerIsAProblem() throws {
        let flautas = try card("Beef Flautas Supreme, Sunday, 30 minutes, Serves 2, Made")
        let bread = try card("Garlic Bread, Sunday, 15 minutes, quick, add-on, Serves 2", addOn: true)
        XCTAssertTrue(flautas.isMade)
        XCTAssertFalse(bread.isMade)
        XCTAssertEqual(
            MenuMadeQAChecks.problems([flautas, bread], screen: "Menu"),
            ["Menu: Garlic Bread has no Made badge beside its Sunday dinner’s"])
    }

    func testAnAddOnThatSaysMadeIsFine() throws {
        let flautas = try card("Beef Flautas Supreme, Sunday, 30 minutes, Serves 2, Made")
        let bread = try card("Garlic Bread, Sunday, 15 minutes, quick, add-on, Serves 2, Made", addOn: true)
        XCTAssertEqual(MenuMadeQAChecks.problems([flautas, bread], screen: "Menu"), [])
    }

    func testAnAddOnOnAnotherNightIsNotHeldToIt() throws {
        let flautas = try card("Beef Flautas Supreme, Sunday, 30 minutes, Serves 2, Made")
        let bread = try card("Garlic Bread, Wednesday, 15 minutes, quick, add-on, Serves 2", addOn: true)
        XCTAssertEqual(MenuMadeQAChecks.problems([flautas, bread], screen: "Menu"), [])
    }
}
