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
    func testFolderPayloadWinsOverStaleTabDrag() {
        XCTAssertEqual(
            TabBarDropRouting.decision(isDraggingTab: true, carriesFolder: true),
            .openFoldersInNewTabs
        )
    }

    func testTabDragWithoutFoldersReorders() {
        XCTAssertEqual(
            TabBarDropRouting.decision(isDraggingTab: true, carriesFolder: false),
            .reorderTabs
        )
    }

    func testFolderDropOpensNewTabs() {
        XCTAssertEqual(
            TabBarDropRouting.decision(isDraggingTab: false, carriesFolder: true),
            .openFoldersInNewTabs
        )
    }

    func testNonFolderDropIsIgnored() {
        XCTAssertEqual(
            TabBarDropRouting.decision(isDraggingTab: false, carriesFolder: false),
            .ignore
        )
    }
}
