import XCTest
@testable import Tagivy

final class GridReflowTests: XCTestCase {
    func testAspectRatioGridRowsAreAsTallAsTheirTallestPicture() {
        XCTAssertEqual(GridRowLayout.slotHeight(slotWidth: 160, aspects: [16.0 / 9, 16.0 / 9]), 90)
        // A wider picture in the row doesn't shrink it below the tallest one.
        XCTAssertEqual(GridRowLayout.slotHeight(slotWidth: 160, aspects: [16.0 / 9, 2.39, 4.0 / 3]), 120)
        // A portrait, square, or unknown shape keeps the row square.
        XCTAssertEqual(GridRowLayout.slotHeight(slotWidth: 160, aspects: [16.0 / 9, 9.0 / 16]), 160)
        XCTAssertEqual(GridRowLayout.slotHeight(slotWidth: 160, aspects: [16.0 / 9, 1]), 160)
        XCTAssertEqual(GridRowLayout.slotHeight(slotWidth: 160, aspects: [16.0 / 9, nil]), 160)
        XCTAssertEqual(GridRowLayout.slotHeight(slotWidth: 160, aspects: []), 160)
    }

    @MainActor
    func testSquareGridWithoutNamesSpacesRowsLikeColumns() {
        XCTAssertEqual(
            VideoGridViewController.lineSpacing(showsFileNames: false),
            VideoGridViewController.interitemSpacing
        )
        XCTAssertGreaterThan(
            VideoGridViewController.lineSpacing(showsFileNames: true),
            VideoGridViewController.interitemSpacing
        )
    }

    func testColumnCountFitsItemsWithSpacingBetweenThem() {
        XCTAssertEqual(GridReflow.columnCount(availableWidth: 1000, itemWidth: 180, interitemSpacing: 16), 5)
        XCTAssertEqual(GridReflow.columnCount(availableWidth: 4 * 180 + 3 * 16, itemWidth: 180, interitemSpacing: 16), 4)
        XCTAssertEqual(GridReflow.columnCount(availableWidth: 4 * 180 + 3 * 16 - 1, itemWidth: 180, interitemSpacing: 16), 3)
    }

    func testNarrowGridStillShowsOneColumn() {
        XCTAssertEqual(GridReflow.columnCount(availableWidth: 100, itemWidth: 280, interitemSpacing: 16), 1)
        XCTAssertEqual(GridReflow.columnCount(availableWidth: 0, itemWidth: 150, interitemSpacing: 16), 1)
    }

    func testOnlyAColumnChangeGlides() {
        XCTAssertFalse(GridReflow.shouldGlide(fromColumns: 5, toColumns: 5, reduceMotion: false))
        XCTAssertTrue(GridReflow.shouldGlide(fromColumns: 5, toColumns: 4, reduceMotion: false))
        XCTAssertTrue(GridReflow.shouldGlide(fromColumns: 4, toColumns: 5, reduceMotion: false))
    }

    func testReduceMotionNeverGlides() {
        XCTAssertFalse(GridReflow.shouldGlide(fromColumns: 5, toColumns: 4, reduceMotion: true))
    }

    func testGlideIsShortEnoughNotToDelayResizing() {
        XCTAssertLessThanOrEqual(GridReflow.duration, 0.25)
    }

    @MainActor
    func testGlideMovesOnlyTheTopLeftCornerInAStraightLine() throws {
        let layer = CALayer()
        GridReflow.glide(layer, from: CGSize(width: 780, height: -222))
        let animation = try XCTUnwrap(layer.animation(forKey: GridReflow.glideAnimationKey) as? CABasicAnimation)
        XCTAssertEqual(animation.keyPath, "transform.translation")
        XCTAssertEqual((animation.fromValue as? NSValue)?.sizeValue, CGSize(width: 780, height: -222))
        XCTAssertEqual((animation.toValue as? NSValue)?.sizeValue, .zero)
        XCTAssertEqual(layer.animationKeys(), [GridReflow.glideAnimationKey])

        GridReflow.glide(layer, from: CGSize(width: 0.2, height: 0))
        XCTAssertNil(layer.animationKeys())
    }

    func testZoomTransformDrawsTheNewFrameOverTheOldOne() {
        let end = CGRect(x: 300, y: 500, width: 309, height: 220)
        let start = CGRect(x: 20, y: 260, width: 228, height: 170)
        for position in [CGPoint(x: end.minX, y: end.minY), CGPoint(x: end.midX, y: end.midY)] {
            let transform = GridReflow.transform(drawing: end, at: start, position: position)
            XCTAssertEqual(apply(transform, to: end, position: position), start, accuracy: 0.001)
        }
        XCTAssertTrue(CATransform3DIsIdentity(GridReflow.transform(drawing: end, at: end, position: .zero)))
    }

    @MainActor
    func testResizingDoesNotZoomAndAZoomStepGrowsEachThumbnailFromWhereItWas() throws {
        guard NSWorkspace.shared.accessibilityDisplayShouldReduceMotion == false else { return }
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(180.0, forKey: "VideoGridItemWidth")
        let (grid, collection) = makeGrid(defaults: defaults, count: 12)

        // 960 points for thumbnails: a saved 180-point width becomes 5 columns, applied without zooming.
        let before = itemViews(collection).mapValues(\.frame)
        XCTAssertEqual(grid.displayedColumnCount, 5)
        XCTAssertTrue(itemViews(collection).values.allSatisfy { $0.layer?.animationKeys() == nil })

        grid.zoomIn()
        XCTAssertEqual(grid.displayedColumnCount, 4)
        let after = itemViews(collection)
        XCTAssertFalse(after.isEmpty)
        for (index, view) in after {
            let layer = try XCTUnwrap(view.layer)
            XCTAssertEqual(layer.animationKeys() ?? [], [GridReflow.glideAnimationKey], "item \(index)")
            guard let start = before[index] else { continue }
            // The cell's outline moves and resizes from where it was drawn.
            let group = try XCTUnwrap(layer.animation(forKey: GridReflow.glideAnimationKey) as? CAAnimationGroup)
            let animations = (group.animations ?? []).compactMap { $0 as? CABasicAnimation }
            let move = try XCTUnwrap(animations.first { $0.keyPath == "transform.translation" })
            let resize = try XCTUnwrap(animations.first { $0.keyPath == "bounds.size" })
            let startSize = try XCTUnwrap(resize.fromValue as? NSValue).sizeValue
            let offset = try XCTUnwrap(move.fromValue as? NSValue).sizeValue
            let drawn = CGRect(
                x: view.frame.minX + layer.anchorPoint.x * (view.frame.width - startSize.width) + offset.width,
                y: view.frame.minY + layer.anchorPoint.y * (view.frame.height - startSize.height) + offset.height,
                width: startSize.width,
                height: startSize.height
            )
            XCTAssertEqual(drawn, start, accuracy: 0.5, "item \(index)")

            // The square picture stays square, and the text only moves.
            let thumbnail = try XCTUnwrap(view.subviews.first)
            let thumbnailLayer = try XCTUnwrap(thumbnail.layer)
            let zoomGroup = try XCTUnwrap(thumbnailLayer.animation(forKey: GridReflow.glideAnimationKey) as? CAAnimationGroup)
            let zoom = try XCTUnwrap(zoomGroup.animations?.first as? CABasicAnimation)
            let transform = try XCTUnwrap(zoom.fromValue as? NSValue).caTransform3DValue
            let picture = apply(transform, to: thumbnail.frame, position: GridReflow.position(of: thumbnailLayer, frame: thumbnail.frame))
            XCTAssertEqual(picture, CGRect(x: 6, y: 6, width: start.width - 12, height: start.width - 12), accuracy: 0.5)
            for label in view.subviews.compactMap({ $0 as? NSTextField }) {
                let glide = try XCTUnwrap(label.layer?.animation(forKey: GridReflow.glideAnimationKey) as? CABasicAnimation)
                XCTAssertEqual(glide.keyPath, "transform.translation")
            }
        }
    }

    func testRoundedCornersLookTheSameThroughoutAZoom() throws {
        let layer = CALayer()
        layer.cornerRadius = 6
        let corners = try XCTUnwrap(GridReflow.steadyCorners(of: layer, startScale: 0.5))
        let values = try XCTUnwrap(corners.values as? [CGFloat])
        let times = try XCTUnwrap(corners.keyTimes).map { CGFloat($0.doubleValue) }
        for (value, time) in zip(values, times) {
            XCTAssertEqual(value * (0.5 + 0.5 * time), 6, accuracy: 0.0001)
        }
        XCTAssertNil(GridReflow.steadyCorners(of: layer, startScale: 1))
        layer.cornerRadius = 0
        XCTAssertNil(GridReflow.steadyCorners(of: layer, startScale: 0.5))
    }

    @MainActor
    func testZoomKeepsTheSelectedThumbnailWhereItWas() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(5, forKey: "VideoGridColumnCount")
        let (grid, collection) = makeGrid(defaults: defaults, count: 400)
        collection.scroll(NSPoint(x: 0, y: 2000))
        collection.layoutSubtreeIfNeeded()
        XCTAssertEqual(collection.visibleRect.minY, 2000, accuracy: 0.5)

        for zoom in [grid.zoomIn, grid.zoomIn, grid.zoomOut] {
            let visible = collection.visibleRect
            let onScreen = itemViews(collection).filter { $0.value.frame.intersects(visible) }.keys.sorted()
            let selected = try XCTUnwrap(onScreen.dropFirst(onScreen.count / 3).first)
            collection.selectionIndexPaths = [IndexPath(item: selected, section: 0)]
            let distance = try XCTUnwrap(itemViews(collection)[selected]).frame.midY - visible.minY
            zoom()
            let view = try XCTUnwrap(itemViews(collection)[selected])
            XCTAssertEqual(view.frame.midY - collection.visibleRect.minY, distance, accuracy: 1)
        }
    }

    @MainActor
    func testRemovedVideosShrinkAwayEvenWhenTheGridGetsShorter() throws {
        guard NSWorkspace.shared.accessibilityDisplayShouldReduceMotion == false else { return }
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 40)
        func leaving() -> [CALayer] {
            grid.view.descendants
                .filter { $0 is FilterResultOverlayView }
                .flatMap { $0.layer?.sublayers ?? [] }
                .filter { $0.animation(forKey: "filterResultRemoval") != nil }
        }

        grid.removeVideosAhead(ids: ["v1", "v2"])
        XCTAssertEqual(collection.numberOfItems(inSection: 0), 38)
        XCTAssertEqual(leaving().count, 2)

        // The removal notice appearing above the grid makes it shorter without scrolling it.
        let window = try XCTUnwrap(grid.view.window)
        window.setContentSize(NSSize(width: 1000, height: 748))
        grid.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(leaving().count, 2)

        collection.scroll(NSPoint(x: 0, y: 40))
        XCTAssertEqual(leaving().count, 0)
    }

    @MainActor
    func testRevealedVideosCanBeActedOnFromTheKeyboard() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, _) = makeGrid(defaults: defaults, count: 12)
        let window = try XCTUnwrap(grid.view.window)
        window.makeFirstResponder(nil)
        XCTAssertFalse(grid.hasKeyboardFocus)

        XCTAssertTrue(grid.selectAndRevealVideos(ids: ["v3", "v4"]))
        XCTAssertTrue(grid.hasKeyboardFocus)
        XCTAssertEqual(Set(grid.selectedVideos().map(\.id)), ["v3", "v4"])
    }

    @MainActor
    func testAspectRatioGridShowsWholeFramesAndIsRemembered() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 12)
        func gravities(_ collection: NSCollectionView) -> Set<CALayerContentsGravity> {
            Set(itemViews(collection).values.compactMap { $0.subviews.first?.layer?.contentsGravity })
        }
        XCTAssertFalse(grid.showsAspectRatioGrid)
        XCTAssertEqual(gravities(collection), [.resizeAspectFill])

        grid.toggleAspectRatioGrid()
        XCTAssertTrue(grid.showsAspectRatioGrid)
        XCTAssertEqual(gravities(collection), [.resizeAspect])

        let (reopened, reopenedCollection) = makeGrid(defaults: defaults, count: 12)
        XCTAssertTrue(reopened.showsAspectRatioGrid)
        XCTAssertEqual(gravities(reopenedCollection), [.resizeAspect])
    }

    @MainActor
    func testHidingFileNamesLeavesNoRoomBelowThePicturesAndIsRemembered() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 12)
        func itemSize(_ collection: NSCollectionView) throws -> NSSize {
            try XCTUnwrap(collection.collectionViewLayout as? NSCollectionViewFlowLayout).itemSize
        }
        XCTAssertTrue(grid.showsFileNames)
        let withNames = try itemSize(collection)

        grid.toggleFileNames()
        XCTAssertFalse(grid.showsFileNames)
        let withoutNames = try itemSize(collection)
        XCTAssertEqual(withoutNames.width, withNames.width)
        XCTAssertLessThan(withoutNames.height, withNames.height)

        let (reopened, reopenedCollection) = makeGrid(defaults: defaults, count: 12)
        XCTAssertFalse(reopened.showsFileNames)
        XCTAssertEqual(try itemSize(reopenedCollection), withoutNames)
    }

    @MainActor
    func testZoomAtTheTopKeepsTheTop() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(5, forKey: "VideoGridColumnCount")
        let (grid, collection) = makeGrid(defaults: defaults, count: 400)
        grid.zoomIn()
        XCTAssertEqual(collection.visibleRect.minY, 0, accuracy: 0.5)
    }

    @MainActor
    func testCollapsingAllGroupsLeavesOnlyHeadersOneUnderAnother() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 0)
        grid.setVideos((0..<9).map { index in
            let portrait = index % 3 == 1, square = index % 3 == 2
            return VideoRecord(
                id: "v\(index)", libraryID: "test", relativePath: "V\(index).mov", filename: "V\(index).mov",
                fileExtension: "mov", fileSize: 1, creationDate: nil, modificationDate: nil,
                duration: 1, width: square ? 500 : (portrait ? 180 : 320), height: square ? 500 : (portrait ? 320 : 180),
                thumbnailID: nil, metadataStatus: .completed,
                thumbnailStatus: .completed, firstIndexedAt: .distantPast, availability: .available
            )
        })
        grid.setGrouping(.init(key: .orientation))
        XCTAssertFalse(grid.canExpandAllGroups)
        XCTAssertTrue(grid.canCollapseAllGroups)

        grid.setAllGroupsExpanded(false)
        collection.layoutSubtreeIfNeeded()
        XCTAssertTrue(grid.canExpandAllGroups)
        XCTAssertFalse(grid.canCollapseAllGroups)
        XCTAssertEqual(collection.numberOfSections, 3)
        let headerFrames = (0..<3).compactMap {
            collection.collectionViewLayout?.layoutAttributesForSupplementaryView(
                ofKind: NSCollectionView.elementKindSectionHeader,
                at: IndexPath(item: 0, section: $0)
            )?.frame
        }
        XCTAssertEqual(headerFrames.count, 3)
        for (upper, lower) in zip(headerFrames, headerFrames.dropFirst()) {
            XCTAssertEqual(lower.minY, upper.maxY, accuracy: 0.5)
        }

        grid.setAllGroupsExpanded(true)
        XCTAssertFalse(grid.canExpandAllGroups)
        XCTAssertEqual(collection.numberOfItems(inSection: 0), 3)
    }

    @MainActor
    func testTheWholeGroupHeaderRowTogglesItsGroup() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 6)
        grid.setGrouping(.init(key: .orientation))
        collection.layoutSubtreeIfNeeded()
        let headerPath = IndexPath(item: 0, section: 0)
        let header = try XCTUnwrap(collection.supplementaryView(
            forElementKind: NSCollectionView.elementKindSectionHeader,
            at: headerPath
        ))
        // The count and the empty space at the far end belong to the row as much as the arrow does.
        let farEnd = NSPoint(x: header.frame.maxX - 30, y: header.frame.midY)
        XCTAssertTrue(header.hitTest(farEnd) === header)
        XCTAssertNil(header.hitTest(NSPoint(x: header.frame.midX, y: header.frame.maxY + 10)))

        XCTAssertTrue(header.accessibilityPerformPress())
        XCTAssertEqual(collection.numberOfItems(inSection: 0), 0)
    }

    @MainActor
    func testEveryPictureTakesThePointerAfterLeavingGroupedDuplicates() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 0)
        func video(_ index: Int) -> VideoRecord {
            VideoRecord(
                id: "v\(index)", libraryID: "test", relativePath: "V\(index).mov", filename: "V\(index).mov",
                fileExtension: "mov", fileSize: 1, creationDate: nil, modificationDate: nil,
                duration: 1, width: 320, height: 180, thumbnailID: nil, metadataStatus: .completed,
                thumbnailStatus: .completed, firstIndexedAt: .distantPast, availability: .available,
                contentFingerprint: Data([UInt8(index / 2)])
            )
        }
        let duplicates = (0..<16).map(video)
        // Duplicate Videos, a merge of the first pair, its undo, then a folder without groups.
        grid.setGroupsDuplicates(true)
        grid.setVideos(duplicates)
        collection.layoutSubtreeIfNeeded()
        grid.removeVideosAhead(ids: ["v1"])
        collection.layoutSubtreeIfNeeded()
        grid.setVideos(duplicates)
        collection.layoutSubtreeIfNeeded()
        grid.setGroupsDuplicates(false)
        grid.setVideos((0..<35).map(video))
        collection.layoutSubtreeIfNeeded()

        let window = try XCTUnwrap(collection.window)
        let contentView = try XCTUnwrap(window.contentView)
        var deadPoints: [String] = []
        for item in collection.visibleItems() {
            guard let path = collection.indexPath(for: item),
                  let cell = collection.layoutAttributesForItem(at: path)?.frame,
                  collection.visibleRect.contains(cell) else { continue }
            for row in 0..<10 {
                let point = NSPoint(x: cell.midX, y: cell.minY + 12 + CGFloat(row) * cell.width * 0.04)
                let hit = contentView.hitTest(contentView.convert(point, from: collection))
                if hit?.isDescendant(of: item.view) != true || collection.indexPathForItem(at: point) != path {
                    deadPoints.append("\(path.item)@\(Int(point.y)) hit \(hit.map { "\(type(of: $0)) hidden=\($0.isHiddenOrHasHiddenAncestor) alpha=\($0.alphaValue)" } ?? "nil")")
                }
            }
        }
        let others = collection.subviews
            .filter { view in collection.visibleItems().contains { $0.view === view } == false }
            .map { "\(type(of: $0)) hidden=\($0.isHidden) frame=\($0.frame)" }
        XCTAssertEqual(deadPoints, [], "Other views in the grid: \(others)")
    }

    @MainActor
    func testTheRoomAroundAPictureIsEmptySpaceAsInFinder() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 12)
        let path = IndexPath(item: 4, section: 0)
        let cell = try XCTUnwrap(collection.layoutAttributesForItem(at: path)?.frame)
        let picture = NSPoint(x: cell.midX, y: cell.minY + cell.width / 2)
        let besidePicture = NSPoint(x: cell.minX + 1, y: picture.y)
        XCTAssertEqual(collection.indexPathForItem(at: picture), path)
        XCTAssertNil(collection.indexPathForItem(at: besidePicture))

        // A click beside the pictures deselects everything.
        grid.selectAllVisibleVideos()
        click(collection, at: besidePicture)
        XCTAssertEqual(collection.selectionIndexPaths, [])

        // A click on one of the selected videos leaves only it selected once the button comes up.
        grid.selectAllVisibleVideos()
        click(collection, at: picture)
        XCTAssertEqual(collection.selectionIndexPaths, [path])
    }

    @MainActor
    func testShiftArrowGrowsTheRangeAShiftPageStepMade() throws {
        let suiteName = "GridReflowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, collection) = makeGrid(defaults: defaults, count: 60)
        grid.focusGrid()
        XCTAssertEqual(collection.selectionIndexPaths, [IndexPath(item: 0, section: 0)])

        press(VideoGridScrollKey.pageDownKeyCode, modifiers: [.function, .shift], in: collection)
        let paged = collection.selectionIndexPaths.map(\.item).sorted()
        XCTAssertGreaterThan(paged.count, 1)
        XCTAssertEqual(paged, Array(0...paged.last!))

        press(VideoGridScrollKey.rightArrowKeyCode, modifiers: [.function, .numericPad, .shift], in: collection)
        XCTAssertEqual(collection.selectionIndexPaths.map(\.item).sorted(), Array(0...(paged.last! + 1)))

        press(VideoGridScrollKey.leftArrowKeyCode, modifiers: [.function, .numericPad, .shift], in: collection)
        press(VideoGridScrollKey.leftArrowKeyCode, modifiers: [.function, .numericPad, .shift], in: collection)
        XCTAssertEqual(collection.selectionIndexPaths.map(\.item).sorted(), Array(0...(paged.last! - 1)))
    }

    /// A click whose button comes up right away, as the collection view's own tracking will read it.
    @MainActor
    private func click(_ collection: NSCollectionView, at point: NSPoint) {
        guard let window = collection.window else { return XCTFail("The grid has no window") }
        let location = collection.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return XCTFail("No mouse event") }
        NSApp.postEvent(up, atStart: false)
        collection.mouseDown(with: down)
        // Delivered here only when the collection view didn't take it while following the click.
        if let pending = NSApp.nextEvent(matching: .leftMouseUp, until: .now, inMode: .default, dequeue: true) {
            collection.mouseUp(with: pending)
        }
    }

    @MainActor
    private func press(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags, in collection: NSCollectionView) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: collection.window?.windowNumber ?? 0, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
        ) else { return XCTFail("No key event") }
        collection.keyDown(with: event)
    }

    @MainActor
    private func makeGrid(defaults: UserDefaults, count: Int) -> (VideoGridViewController, NSCollectionView) {
        let grid = VideoGridViewController(
            onOpenVideo: { _ in }, onRevealVideos: { _ in }, onCopyPaths: { _ in },
            onRelinkVideos: { _ in }, onRetryRelinkVideo: { _ in }, onPreviewVideos: { _ in },
            onSelectionChanged: { _ in }, thumbnailURL: { _ in nil }, resolveVideos: { _ in .empty },
            onAssignTagID: { _, _ in },
            onCancelImport: {}, onImportDroppedItems: { _ in }, onRemoveVideos: { _, _ in },
            onUndoLastMutation: {}, onDismissNotification: {},
            defaults: defaults
        )
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.contentViewController = grid
        window.setContentSize(NSSize(width: 1000, height: 800))
        grid.setVideos((0..<count).map { index in
            VideoRecord(
                id: "v\(index)", libraryID: "test", relativePath: "V\(index).mov", filename: "V\(index).mov",
                fileExtension: "mov", fileSize: 1, creationDate: nil, modificationDate: nil,
                duration: 1, width: 320, height: 180, thumbnailID: nil, metadataStatus: .completed,
                thumbnailStatus: .completed, firstIndexedAt: .distantPast, availability: .available
            )
        })
        retainedWindows.append(window)
        let collection = grid.view.descendants.compactMap { $0 as? NSCollectionView }.first!
        collection.layoutSubtreeIfNeeded()
        return (grid, collection)
    }

    @MainActor
    private func itemViews(_ collection: NSCollectionView) -> [Int: NSView] {
        collection.layoutSubtreeIfNeeded()
        return Dictionary(uniqueKeysWithValues: collection.visibleItems().compactMap { item in
            collection.indexPath(for: item).map { ($0.item, item.view) }
        })
    }

    private var retainedWindows: [NSWindow] = []

    private func apply(_ transform: CATransform3D, to rect: CGRect, position: CGPoint) -> CGRect {
        GridReflow.apply(transform, to: rect, position: position)
    }
}

private func XCTAssertEqual(
    _ lhs: CGRect, _ rhs: CGRect, accuracy: CGFloat, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertEqual(lhs.minX, rhs.minX, accuracy: accuracy, message, file: file, line: line)
    XCTAssertEqual(lhs.minY, rhs.minY, accuracy: accuracy, message, file: file, line: line)
    XCTAssertEqual(lhs.width, rhs.width, accuracy: accuracy, message, file: file, line: line)
    XCTAssertEqual(lhs.height, rhs.height, accuracy: accuracy, message, file: file, line: line)
}

@MainActor
final class GridColumnZoomTests: XCTestCase {
    func testItemWidthFillsTheRowExactly() {
        // 4 × 228 + 3 × 16 = 960
        XCTAssertEqual(GridColumns.itemWidth(columns: 4, availableWidth: 960, interitemSpacing: 16), 228)
        XCTAssertEqual(GridColumns.itemWidth(columns: 1, availableWidth: 960, interitemSpacing: 16), 960)
        // Fractions round down so the last thumbnail never wraps.
        XCTAssertEqual(GridColumns.itemWidth(columns: 3, availableWidth: 961, interitemSpacing: 16), 309)
        for columns in 1...6 {
            let width = GridColumns.itemWidth(columns: columns, availableWidth: 961, interitemSpacing: 16)
            XCTAssertEqual(GridReflow.columnCount(availableWidth: 961, itemWidth: width, interitemSpacing: 16), columns)
        }
    }

    func testMaximumColumnsKeepThumbnailsAtLeastTheMinimumWidth() {
        XCTAssertEqual(GridColumns.maximumCount(availableWidth: 960, minimumItemWidth: 150, interitemSpacing: 16), 5)
        XCTAssertEqual(GridColumns.maximumCount(availableWidth: 100, minimumItemWidth: 150, interitemSpacing: 16), 1)
    }

    func testZoomStepsOneColumnAndStopsAtTheEnds() {
        XCTAssertEqual(GridColumns.zoomedIn(from: 4, maximum: 5), 3)
        XCTAssertEqual(GridColumns.zoomedIn(from: 1, maximum: 5), 1)
        XCTAssertEqual(GridColumns.zoomedOut(from: 4, maximum: 5), 5)
        XCTAssertEqual(GridColumns.zoomedOut(from: 5, maximum: 5), 5)
        // A narrower window lowers the maximum; the count follows it down.
        XCTAssertEqual(GridColumns.zoomedOut(from: 7, maximum: 5), 5)
    }

    func testSliderRunsFromMostColumnsToOneAndSnaps() {
        XCTAssertEqual(GridColumns.columns(forSliderValue: 1, maximum: 5), 5)
        XCTAssertEqual(GridColumns.columns(forSliderValue: 5, maximum: 5), 1)
        XCTAssertEqual(GridColumns.columns(forSliderValue: 2.4, maximum: 5), 4)
        XCTAssertEqual(GridColumns.columns(forSliderValue: 2.6, maximum: 5), 3)
        for columns in 1...5 {
            XCTAssertEqual(GridColumns.columns(
                forSliderValue: GridColumns.sliderValue(forColumns: columns, maximum: 5),
                maximum: 5
            ), columns)
        }
    }

    func testResizingKeepsTheColumnCountAndFillsTheWidth() throws {
        let suiteName = "GridColumnZoomTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let (grid, window) = makeGrid(defaults: defaults, width: 1000)
        grid.setColumnCount(3)
        XCTAssertEqual(defaults.integer(forKey: "VideoGridColumnCount"), 3)

        window.setContentSize(NSSize(width: 1300, height: 800))
        XCTAssertEqual(grid.displayedColumnCount, 3)
        XCTAssertEqual(try itemWidth(grid), GridColumns.itemWidth(
            columns: 3, availableWidth: 1260, interitemSpacing: Double(VideoGridViewController.interitemSpacing)
        ))

        // Too narrow for 3 thumbnails of the minimum width: fewer columns, and 3 again when it widens.
        window.setContentSize(NSSize(width: 400, height: 800))
        XCTAssertEqual(grid.displayedColumnCount, 2)
        window.setContentSize(NSSize(width: 1000, height: 800))
        XCTAssertEqual(grid.displayedColumnCount, 3)
    }

    func testSavedColumnCountIsRestored() throws {
        let suiteName = "GridColumnZoomTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(2, forKey: "VideoGridColumnCount")
        defaults.set(150.0, forKey: "VideoGridItemWidth")

        XCTAssertEqual(makeGrid(defaults: defaults, width: 1000).0.displayedColumnCount, 2)
    }

    func testActualSizeReturnsToTheDefaultWidthsColumns() throws {
        let suiteName = "GridColumnZoomTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let grid = makeGrid(defaults: defaults, width: 1000).0
        XCTAssertEqual(grid.displayedColumnCount, 5)
        XCTAssertFalse(grid.canResetZoom)

        grid.zoomOut()
        XCTAssertEqual(grid.displayedColumnCount, 6)
        XCTAssertFalse(grid.canZoomOut)
        XCTAssertTrue(grid.canResetZoom)

        grid.resetZoom()
        XCTAssertEqual(grid.displayedColumnCount, 5)
    }

    private func itemWidth(_ grid: VideoGridViewController) throws -> Double {
        let collection = try XCTUnwrap(grid.view.descendants.compactMap { $0 as? NSCollectionView }.first)
        return try XCTUnwrap(collection.collectionViewLayout as? NSCollectionViewFlowLayout).itemSize.width
    }

    private func makeGrid(defaults: UserDefaults, width: CGFloat) -> (VideoGridViewController, NSWindow) {
        let grid = VideoGridViewController(
            onOpenVideo: { _ in }, onRevealVideos: { _ in }, onCopyPaths: { _ in },
            onRelinkVideos: { _ in }, onRetryRelinkVideo: { _ in }, onPreviewVideos: { _ in },
            onSelectionChanged: { _ in }, thumbnailURL: { _ in nil }, resolveVideos: { _ in .empty },
            onAssignTagID: { _, _ in },
            onCancelImport: {}, onImportDroppedItems: { _ in }, onRemoveVideos: { _, _ in },
            onUndoLastMutation: {}, onDismissNotification: {},
            defaults: defaults
        )
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: width, height: 800),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.contentViewController = grid
        window.setContentSize(NSSize(width: width, height: 800))
        grid.view.layoutSubtreeIfNeeded()
        return (grid, window)
    }
}

private extension NSView {
    var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }
}

final class VideoGroupBucketTests: XCTestCase {
    func testResolutionGroupsFollowTheFilterTiers() {
        func title(_ width: Int?, _ height: Int?) -> String {
            let bucket = VideoGroupBucket.bucket(for: video(width: width, height: height), key: .resolution)
            return bucket.isUnknown ? "unknown" : bucket.title
        }
        XCTAssertEqual(title(640, 480), "720p or Lower")
        XCTAssertEqual(title(1280, 720), "720p or Lower")
        XCTAssertEqual(title(1920, 1080), "1080p")
        XCTAssertEqual(title(1080, 1920), "1080p")
        XCTAssertEqual(title(2560, 1440), "1440p")
        XCTAssertEqual(title(3840, 1608), "4K")
        XCTAssertEqual(title(4096, 2160), "4K")
        XCTAssertEqual(title(7680, 4320), "8K")
        XCTAssertEqual(title(nil, nil), "unknown")
    }

    func testOrientationGroupsKeepLandscapePortraitSquareOrder() {
        let buckets = [(1920, 1080), (1080, 1920), (1080, 1080)].map {
            VideoGroupBucket.bucket(for: video(width: $0.0, height: $0.1), key: .orientation)
        }
        XCTAssertEqual(buckets.map(\.title), ["Landscape", "Portrait", "Square"])
        XCTAssertEqual(buckets.map(\.rank), [0, 1, 2])
        XCTAssertTrue(VideoGroupBucket.bucket(for: video(width: nil, height: nil), key: .orientation).isUnknown)
        XCTAssertFalse(VideoGroupingKey.orientation.hasDirection)
    }

    func testCodecGroupsJoinTagsOfOneCodecAndSortByName() {
        let hvc1 = VideoGroupBucket.bucket(for: video(codecTag: "hvc1"), key: .codec)
        let hev1 = VideoGroupBucket.bucket(for: video(codecTag: "hev1"), key: .codec)
        let odd = VideoGroupBucket.bucket(for: video(codecTag: "xyz1"), key: .codec)
        XCTAssertEqual(hvc1.id, hev1.id)
        XCTAssertEqual(hvc1.title, "HEVC / H.265")
        XCTAssertEqual(hvc1.sortName, "HEVC / H.265")
        XCTAssertEqual(odd.title, "xyz1")
        XCTAssertTrue(VideoGroupBucket.bucket(for: video(), key: .codec).isUnknown)
        XCTAssertTrue(VideoGroupBucket.bucket(for: video(codecTag: ""), key: .codec).isUnknown)
    }

    func testFrameRateGroupsFoldNTSCRatesAndHighRates() {
        func title(_ rate: Double?) -> String {
            let bucket = VideoGroupBucket.bucket(for: video(frameRate: rate), key: .frameRate)
            return bucket.isUnknown ? "unknown" : bucket.title
        }
        XCTAssertEqual(title(23.976), "24 fps")
        XCTAssertEqual(title(25), "25 fps")
        XCTAssertEqual(title(29.97), "30 fps")
        XCTAssertEqual(title(30.02), "30 fps")
        XCTAssertEqual(title(59.94), "60 fps")
        XCTAssertEqual(title(15), "15 fps")
        XCTAssertEqual(title(119.88), "120 fps or More")
        XCTAssertEqual(title(240), "120 fps or More")
        XCTAssertEqual(title(nil), "unknown")
        let ranks = [23.976, 29.97, 240].map {
            VideoGroupBucket.bucket(for: video(frameRate: $0), key: .frameRate).rank
        }
        XCTAssertEqual(ranks, ranks.sorted())
    }

    private func video(
        width: Int? = 1920,
        height: Int? = 1080,
        codecTag: String? = nil,
        frameRate: Double? = nil
    ) -> VideoRecord {
        VideoRecord(
            id: "v", libraryID: "test", relativePath: "V.mov", filename: "V.mov",
            fileExtension: "mov", fileSize: 1, creationDate: nil, modificationDate: nil,
            duration: 1, width: width, height: height, thumbnailID: nil, metadataStatus: .completed,
            thumbnailStatus: .completed, firstIndexedAt: .distantPast, availability: .available,
            mediaSourceInfo: codecTag == nil && frameRate == nil
                ? nil
                : MediaSourceInfo(videoCodecTag: codecTag, frameRate: frameRate)
        )
    }
}

final class VideoGroupingPreferenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "VideoGroupingPreferenceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testEachGroupingKeepsItsOwnOrder() {
        var grouping = VideoGroupingPreference.standard
        grouping.select(.fileSize)
        XCTAssertEqual(grouping.direction, .descending)
        grouping.direction = .ascending
        grouping.select(.codec)
        XCTAssertEqual(grouping.direction, .ascending, "Codecs start A to Z")
        grouping.direction = .descending
        grouping.select(.addedDate)
        XCTAssertEqual(grouping.direction, .descending)
        grouping.select(.fileSize)
        XCTAssertEqual(grouping.direction, .ascending)
        grouping.select(.codec)
        XCTAssertEqual(grouping.direction, .descending)
    }

    func testOrdersArePersistedPerGrouping() {
        var grouping = VideoGroupingPreference.standard
        grouping.select(.duration)
        grouping.direction = .ascending
        grouping.select(.codec)
        grouping.persist(defaults: defaults)

        var restored = VideoGroupingPreference.persisted(defaults: defaults)
        XCTAssertEqual(restored.key, .codec)
        XCTAssertEqual(restored.direction, .ascending)
        restored.select(.duration)
        XCTAssertEqual(restored.direction, .ascending)
        restored.select(.createdDate)
        XCTAssertEqual(restored.direction, .descending)
    }

    func testEarlierSingleOrderBelongsToTheGroupingInUse() {
        defaults.set("resolution", forKey: "VideoGroupingKey")
        defaults.set("ascending", forKey: "VideoGroupingDirection")

        var restored = VideoGroupingPreference.persisted(defaults: defaults)
        XCTAssertEqual(restored.key, .resolution)
        XCTAssertEqual(restored.direction, .ascending)
        restored.select(.addedDate)
        XCTAssertEqual(restored.direction, .descending)
        restored.select(.codec)
        XCTAssertEqual(restored.direction, .ascending)
    }
}
