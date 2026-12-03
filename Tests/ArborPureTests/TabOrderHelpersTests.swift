import XCTest

@testable import ArborPure

final class TabOrderHelpersTests: XCTestCase {
    func testReorderMovesBeforeTarget() {
        XCTAssertEqual(
            TabOrderHelpers.reordered(["a", "b", "c", "d"], moving: "d", before: "b"),
            ["a", "d", "b", "c"]
        )
    }

    func testReorderAppendsWhenBeforeIsNil() {
        XCTAssertEqual(
            TabOrderHelpers.reordered(["a", "b", "c"], moving: "a", before: nil),
            ["b", "c", "a"]
        )
    }

    func testReorderNoopsForUnknownID() {
        XCTAssertEqual(
            TabOrderHelpers.reordered(["a", "b"], moving: "z", before: "a"),
            ["a", "b"]
        )
    }

    func testReorderOntoSelfIsStable() {
        XCTAssertEqual(
            TabOrderHelpers.reordered(["a", "b", "c"], moving: "b", before: "b"),
            ["a", "b", "c"]
        )
    }

    func testMoveIndexSkipsNoOpNeighbor() {
        XCTAssertNil(TabOrderHelpers.moveIndex(from: 1, to: 2, count: 3))
    }

    func testMovingItemForwardAndBack() {
        XCTAssertEqual(
            TabOrderHelpers.movingItem(in: ["a", "b", "c", "d"], from: 0, to: 3),
            ["b", "c", "a", "d"]
        )
        XCTAssertEqual(
            TabOrderHelpers.movingItem(in: ["a", "b", "c", "d"], from: 3, to: 1),
            ["a", "d", "b", "c"]
        )
    }
}

final class TabBarDropRoutingTests: XCTestCase {
    func testFilePayloadWinsOverTabDrag() {
        XCTAssertEqual(
            TabBarDropRouting.decision(carriesTabID: true, carriesFilePayload: true),
            .openFoldersInNewTabs
        )
    }

    func testTabDragWithoutFilesReorders() {
        XCTAssertEqual(
            TabBarDropRouting.decision(carriesTabID: true, carriesFilePayload: false),
            .reorderTabs
        )
    }

    func testFolderDropOpensNewTabs() {
        XCTAssertEqual(
            TabBarDropRouting.decision(carriesTabID: false, carriesFilePayload: true),
            .openFoldersInNewTabs
        )
    }

    func testNonFolderDropIsIgnored() {
        XCTAssertEqual(
            TabBarDropRouting.decision(carriesTabID: false, carriesFilePayload: false),
            .ignore
        )
    }
}
