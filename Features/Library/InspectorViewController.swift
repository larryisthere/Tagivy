import AppKit
import Combine
import MapKit

enum InspectorBrowsingContext: Equatable {
    case library
    case unavailable
    case scanResults
}

@MainActor
final class InspectorViewController: NSViewController {
    enum Mode: Equatable {
        case tags
        case resolve
        case details
    }

    private enum DetailSection: Int, CaseIterable {
        case file
        case video
        case audio
        case capture
        case location

        var title: String {
            switch self {
            case .capture: String(localized: "detail.section.capture", defaultValue: "Capture")
            case .location: String(localized: "detail.location", defaultValue: "Location")
            case .file: String(localized: .detailSectionFile)
            case .video: String(localized: .detailSectionVideo)
            case .audio: String(localized: .detailSectionAudio)
            }
        }
    }

    private static let horizontalInset: CGFloat = 16
    private static let documentTopInset: CGFloat = 10
    private static let documentBottomInset: CGFloat = 16

    private let stack = NSStackView()
    private let contentScrollView = NSScrollView()
    private let scrollDocument = InspectorScrollDocumentView()
    private let contentStack = NSStackView()
    private lazy var contentWidth = contentStack.widthAnchor.constraint(equalToConstant: 1)
    /// Tags, Details and, for Unavailable Videos, Resolve.
    private(set) lazy var sectionControl: NSSegmentedControl = {
        let control = NSSegmentedControl(
            labels: [
                String(localized: .inspectorTags),
                String(localized: .inspectorDetails),
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(changeSection(_:))
        )
        control.segmentStyle = .rounded
        control.selectedSegment = 0
        control.setAccessibilityLabel(String(localized: .accessibilityInspectorContent))
        return control
    }()
    private lazy var tagSearchField: NSSearchField = {
        let field = NSSearchField()
        field.placeholderString = String(localized: .tagSearch)
        field.target = self
        field.action = #selector(searchTags(_:))
        field.sendsSearchStringImmediately = true
        field.delegate = self
        return field
    }()
    private lazy var tagLayoutControl: NSSegmentedControl = {
        let control = NSSegmentedControl(
            images: [
                NSImage(systemSymbolName: "list.bullet", accessibilityDescription: String(localized: "inspector.tagLayout.list", defaultValue: "List")) ?? NSImage(),
                NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: String(localized: "inspector.tagLayout.compact", defaultValue: "Compact")) ?? NSImage(),
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(changeTagLayout(_:))
        )
        control.segmentStyle = .roundRect
        control.setToolTip(String(localized: "inspector.tagLayout.list", defaultValue: "List"), forSegment: 0)
        control.setToolTip(String(localized: "inspector.tagLayout.compact", defaultValue: "Compact"), forSegment: 1)
        control.setAccessibilityLabel(String(localized: "inspector.tagLayout", defaultValue: "Tag Layout"))
        control.selectedSegment = tagLayout == .list ? 0 : 1
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }()
    private lazy var tagToolbar: NSStackView = {
        let row = NSStackView(views: [tagSearchField, tagLayoutControl])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.isHidden = true
        return row
    }()
    private var tagLayout = InspectorTagLayout.persisted()
    private let onApplyTagDraft: ([TagCreationDraft], [String: Bool], [String], @escaping (Bool) -> Void) -> Void
    private let loadTagStates: ([String], @escaping ([String: TagAssignmentState]) -> Void) -> Void
    private let filePath: (VideoRecord) -> String?
    private let offlineSourceName: (VideoRecord) -> String?
    private let onRelinkVideos: ([VideoRecord]) -> Void
    private let onRemoveVideos: ([String], @escaping (Bool) -> Void) -> Void
    private var selectedVideo: VideoRecord?
    private var selectedVideos: [VideoRecord] = []
    private var scannedCandidates: [ScannedVideoCandidate] = []
    private var tags: [TagRecord] = []
    private var tagStates: [String: TagAssignmentState] = [:]
    private var tagStateVideoIDs: [String] = []
    private var tagStateRequestRevision = 0
    private var tagCapsules: [String: TagCapsuleButton] = [:]
    private var tagCapsuleFocusOrder: [TagCapsuleButton] = []
    /// Tags the selected videos have come first. The order is set when a selection's states load,
    /// and clicks within that selection leave rows where they are, so a row never moves under the pointer.
    private var tagOrderIDs: [String] = []
    /// The recently assigned tags at the head of that order, shown under Recently Used.
    private var recentTagIDs: Set<String> = []
    private var isShowingTagList = false
    private var tagListWasOnScreen = false
    private var tagSearchText = ""
    private var newTagPopover: NSPopover?
    private var collapsedDetailSections: Set<DetailSection> = []
    /// The sections Details shows for the current video, in order.
    private var renderedDetailSections: [DetailSection] = []
    private let detailDisclosureButton: NSButton = {
        let button = NSButton(title: "", target: nil, action: nil)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        return button
    }()
    private var browsingContext: InspectorBrowsingContext = .library
    private var relinkingVideoIDs = Set<String>()
    var onVideoRemoved: ((Int) -> Void)?
    /// Escape in the inspector gives the keyboard back to the videos.
    var onReleaseFocus: (() -> Void)?
    var onShowFormatsSettings: (() -> Void)?
    /// Reads where and with what the video was shot; nil when the file can't be read now.
    var loadCaptureInfo: ((VideoRecord) async -> VideoCaptureInfo?)?
    /// The library's tags, the most recently assigned first.
    var loadRecentlyAssignedTagIDs: (() async -> [String])?
    private var captureInfoCache: [String: VideoCaptureInfo] = [:]
    private var captureInfoLoadingKey: String?
    private var captureInfoUnreadableKey: String?
    private var captureInfoTask: Task<Void, Never>?
    private var mapCoordinate: CaptureCoordinate?
    private var copyFeedbackGeneration = 0
    private weak var copyButtonOnScreen: NSButton?
    /// The video whose file name was just copied, and until when its copy button shows a checkmark,
    /// kept across redraws of Details.
    private var copyFeedback: (videoID: String, until: Date)?
    /// One map, reused for each video, so Details doesn't load a new map on every redraw.
    private lazy var locationMapView: LocationMapView = {
        let map = LocationMapView()
        map.isZoomEnabled = false
        map.isScrollEnabled = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.showsZoomControls = false
        map.wantsLayer = true
        map.layer?.cornerRadius = 6
        map.layer?.masksToBounds = true
        map.toolTip = String(localized: "detail.showInMaps", defaultValue: "Show in Maps")
        map.setAccessibilityLabel(String(localized: "detail.showInMaps", defaultValue: "Show in Maps"))
        map.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showLocationInMaps)))
        map.onPress = { [weak self] in self?.showLocationInMaps() }
        map.heightAnchor.constraint(equalToConstant: 140).isActive = true
        return map
    }()
    /// A field Tagivy couldn't read. One the video's media just doesn't have is a dash, as in Finder's
    /// Get Info; the full sentence is for a video whose media couldn't be read at all.
    private var unknownFieldValue = "—"
    private var formatExtensionSubscription: AnyCancellable?
    /// The video's files, read when Details shows a video that has more than one.
    var loadVideoCopies: ((VideoRecord) async -> [VideoCopy])?
    var onRevealCopy: ((VideoCopy) -> Void)?
    var onSetPrimaryCopy: ((VideoCopy, @escaping (Bool) -> Void) -> Void)?
    var onRemoveCopy: ((VideoCopy, @escaping (Bool) -> Void) -> Void)?
    private var videoCopiesCache: (key: String, copies: [VideoCopy])?
    private var videoCopiesLoadingKey: String?
    /// Changes when files may have come or gone, so copy statuses are checked again.
    private var videoCopiesRevision = 0
    private var videoCopiesTask: Task<Void, Never>?
    /// The copies the rows on screen show, which their menus act on.
    private var shownVideoCopies: [VideoCopy] = []
    var selectedVideoIDs: [String] { selectedVideos.map(\.id) }

    init(
        onApplyTagDraft: @escaping ([TagCreationDraft], [String: Bool], [String], @escaping (Bool) -> Void) -> Void,
        loadTagStates: @escaping ([String], @escaping ([String: TagAssignmentState]) -> Void) -> Void,
        filePath: @escaping (VideoRecord) -> String?,
        offlineSourceName: @escaping (VideoRecord) -> String?,
        onRelinkVideos: @escaping ([VideoRecord]) -> Void,
        onRemoveVideos: @escaping ([String], @escaping (Bool) -> Void) -> Void
    ) {
        self.onApplyTagDraft = onApplyTagDraft
        self.loadTagStates = loadTagStates
        self.filePath = filePath
        self.offlineSourceName = offlineSourceName
        self.onRelinkVideos = onRelinkVideos
        self.onRemoveVideos = onRemoveVideos
        super.init(nibName: nil, bundle: nil)
        // Installing a format extension changes whether Details asks for one.
        formatExtensionSubscription = FormatExtensionMonitor.shared.$state
            .map(\.readableFileExtensions)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, isViewLoaded else { return }
                renderSelection()
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 9
        scrollDocument.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: scrollDocument.leadingAnchor,
                                                  constant: Self.horizontalInset),
            contentStack.topAnchor.constraint(equalTo: scrollDocument.topAnchor,
                                              constant: Self.documentTopInset),
            contentWidth,
        ])
        contentScrollView.translatesAutoresizingMaskIntoConstraints = false
        contentScrollView.hasVerticalScroller = true
        contentScrollView.hasHorizontalScroller = false
        contentScrollView.autohidesScrollers = true
        contentScrollView.drawsBackground = false
        contentScrollView.documentView = scrollDocument
        contentScrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        contentScrollView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        stack.addArrangedSubview(sectionControl)
        stack.addArrangedSubview(tagToolbar)
        stack.addArrangedSubview(contentScrollView)
        // The document owns the body padding so the end of the list scrolls clear of the viewport edge.
        stack.setCustomSpacing(0, after: tagToolbar)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor),
            sectionControl.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: Self.horizontalInset),
            sectionControl.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -Self.horizontalInset),
            tagToolbar.leadingAnchor.constraint(equalTo: sectionControl.leadingAnchor),
            tagToolbar.trailingAnchor.constraint(equalTo: sectionControl.trailingAnchor),
            contentScrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = container
        setSelection([])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateScrollDocumentSize()
    }

    func setSelection(_ videos: [VideoRecord]) {
        let selectionChanged = selectedVideos.map(\.id) != videos.map(\.id)
        selectedVideos = videos
        selectedVideo = videos.count == 1 ? videos[0] : nil
        if selectionChanged {
            captureInfoUnreadableKey = nil
        }
        // Clicking another video deselects the old one before selecting the new one. Hold the tag list
        // through that momentary empty selection; show the empty state only if it is still empty after.
        // The New Tag popover closes by itself when the user clicks elsewhere, so only a selection that
        // stays empty closes it here; library refreshes during imports must not.
        if videos.isEmpty {
            let holdsTagList = isShowingTagList && browsingContext != .scanResults && mode == .tags
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectedVideos.isEmpty else { return }
                self.closeNewTagPopover()
                if holdsTagList { self.renderSelection() }
            }
            if holdsTagList { return }
        }
        // The tag list does not depend on which videos are selected; only the check marks do.
        if keepsTagListAcrossSelection {
            if selectionChanged {
                refreshTagAssignments()
            }
            return
        }
        renderSelection()
        scheduleInitialTagStateLoadIfNeeded()
    }

    private var keepsTagListAcrossSelection: Bool {
        isShowingTagList
            && browsingContext != .scanResults
            && mode == .tags
            && selectedVideos.isEmpty == false
    }

    func setScannedCandidates(_ candidates: [ScannedVideoCandidate]) {
        scannedCandidates = candidates
        renderSelection()
    }

    func setBrowsingContext(_ context: InspectorBrowsingContext) {
        guard browsingContext != context else { return }
        browsingContext = context
        closeNewTagPopover()
        sectionControl.isHidden = context == .scanResults
        sectionControl.segmentCount = Self.sectionCount(in: context)
        if context == .unavailable {
            sectionControl.setLabel(String(localized: "inspector.resolve", defaultValue: "Resolve"), forSegment: 2)
        }
        sectionControl.selectedSegment = Self.initialSegment(in: context)
        renderSelection()
        scheduleInitialTagStateLoadIfNeeded()
    }

    func setRelinkingVideoIDs(_ videoIDs: Set<String>) {
        guard relinkingVideoIDs != videoIDs else { return }
        relinkingVideoIDs = videoIDs
        renderSelection()
    }

    func setTags(_ tags: [TagRecord]) {
        let listChanged = InspectorTagList.entries(tags) != InspectorTagList.entries(self.tags)
        self.tags = tags
        if listChanged || keepsTagListAcrossSelection == false {
            renderSelection()
        }
        scheduleInitialTagStateLoadIfNeeded()
    }

    func refreshTagAssignments() {
        let videoIDs = selectedVideos.map(\.id)
        guard mode == .tags, videoIDs.isEmpty == false else {
            // Assignments changed while Tags isn't showing them: forget the cached states so they load again.
            tagStateRequestRevision += 1
            tagStateVideoIDs = []
            return
        }
        tagStateRequestRevision += 1
        let requestRevision = tagStateRequestRevision
        loadTagStates(videoIDs) { [weak self] states in
            guard let self,
                  self.tagStateRequestRevision == requestRevision,
                  self.selectedVideos.map(\.id) == videoIDs else { return }
            // Recent tags only matter when a selection's order is set.
            guard self.tagStateVideoIDs != videoIDs, let loadRecent = self.loadRecentlyAssignedTagIDs else {
                self.showLoadedTagStates(states, videoIDs: videoIDs, recentlyAssignedTagIDs: [])
                return
            }
            Task { [weak self] in
                let recentTagIDs = await loadRecent()
                guard let self,
                      self.tagStateRequestRevision == requestRevision,
                      self.selectedVideos.map(\.id) == videoIDs else { return }
                self.showLoadedTagStates(states, videoIDs: videoIDs, recentlyAssignedTagIDs: recentTagIDs)
            }
        }
    }

    private func showLoadedTagStates(_ states: [String: TagAssignmentState], videoIDs: [String], recentlyAssignedTagIDs: [String]) {
        let selectionChanged = tagStateVideoIDs != videoIDs
        tagStates = states
        tagStateVideoIDs = videoIDs
        if selectionChanged {
            recentTagIDs = Set(InspectorTagList.recentTags(tags, states: states, recentTagIDs: recentlyAssignedTagIDs).map(\.id))
            tagOrderIDs = InspectorTagList.order(tags, states: states, recentTagIDs: recentlyAssignedTagIDs).map(\.id)
        }
        if keepsTagListAcrossSelection {
            updateTagCapsuleStates()
            if selectionChanged {
                rebuildTagListMovingCapsules()
            }
        } else {
            renderSelection()
        }
    }

    private var orderedTags: [TagRecord] {
        let ordered = Set(tagOrderIDs)
        let tagsByID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        // Tags created after the order was set show first, where the new tag is easy to find.
        return tags.filter { ordered.contains($0.id) == false } + tagOrderIDs.compactMap { tagsByID[$0] }
    }

    /// Rebuilds the tag list and slides every capsule from where it was to where it is now, so a
    /// new order or layout reads as tags moving rather than the list reloading.
    private func rebuildTagListMovingCapsules() {
        let focusedTagID = (view.window?.firstResponder as? TagCapsuleButton)?.tagRecord.id
        let previousFrames = tagCapsules.mapValues { $0.convert($0.bounds, to: nil) }
        renderSelection()
        view.layoutSubtreeIfNeeded()
        for (tagID, capsule) in tagCapsules {
            guard let previousFrame = previousFrames[tagID], let layer = capsule.layer else { continue }
            let currentFrame = capsule.convert(capsule.bounds, to: nil)
            let dx = previousFrame.minX - currentFrame.minX
            let windowDY = previousFrame.minY - currentFrame.minY
            let dy = capsule.superview?.isFlipped == true ? -windowDY : windowDY
            guard dx != 0 || dy != 0 else { continue }
            let slide = CABasicAnimation(keyPath: "transform")
            slide.fromValue = CATransform3DMakeTranslation(dx, dy, 0)
            slide.toValue = CATransform3DIdentity
            slide.duration = InspectorTagList.reorderDuration
            slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(slide, forKey: "reorder")
        }
        if let focusedTagID, let capsule = tagCapsules[focusedTagID] {
            view.window?.makeFirstResponder(capsule)
        }
    }

    private func updateTagCapsuleStates() {
        for (tagID, capsule) in tagCapsules {
            capsule.state = InspectorTagList.controlState(tagStates[tagID] ?? .off)
        }
    }

    private func renderSelection() {
        loadViewIfNeeded()
        tagListWasOnScreen = isShowingTagList
        defer {
            updateTagSearchFieldVisibility()
        }
        clearContent()
        contentStack.spacing = 9
        if browsingContext == .scanResults {
            addScanCandidateDetails(scannedCandidates)
            updateScrollDocumentSize()
            return
        }
        let videos = selectedVideos

        if mode == .resolve {
            addResolveControls(for: videos)
            updateScrollDocumentSize()
            return
        }
        guard videos.isEmpty == false else {
            addSecondaryText(String(localized: .inspectorEmpty))
            updateScrollDocumentSize()
            return
        }
        guard mode == .details else {
            addTagControls()
            updateScrollDocumentSize()
            return
        }
        guard let video = selectedVideo else {
            addPrimaryText(String(localized: .selectionVideoCount(videos.count)))
            let totalBytes = videos.reduce(Int64(0)) { $0 + $1.fileSize }
            addField(
                title: String(localized: .detailTotalSize),
                value: ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            )
            updateScrollDocumentSize()
            return
        }

        unknownFieldValue = video.metadataStatus == .completed ? "—" : String(localized: .detailMediaUnavailable)
        detailDisclosureButton.target = self
        detailDisclosureButton.action = #selector(toggleAllDetailSections)
        addFilename(video.filename, trailing: detailDisclosureButton)
        let media = video.mediaSourceInfo
        let lastKnownLocation = lastKnownLocationDisplay(for: video)
        let fileFields: [(String, String)] = [
                (
                    String(localized: .detailContainerFormat),
                    formattedContainer(media)
                ),
                (String(localized: .detailExtension), video.fileExtension.uppercased()),
                (
                    String(localized: .detailSize),
                    ByteCountFormatter.string(fromByteCount: video.fileSize, countStyle: .file)
                ),
                (String(localized: .detailDuration), formattedDuration(video.duration)),
                (String(localized: .detailCreated), formattedDate(video.creationDate)),
                (String(localized: .detailModified), formattedDate(video.modificationDate)),
        ]
        let pathField = video.availability == .unavailable
            ? (lastKnownLocation.title, lastKnownLocation.value)
            : (String(localized: .detailPath), filePath(video) ?? String(localized: .detailPathUnavailable))
        if let copies = videoCopies(for: video), copies.count > 1,
           let primary = copies.first(where: \.isPrimary) {
            addDetailSection(
                .file,
                fields: fileFields,
                stackedField: (String(localized: .detailPath), primary.path ?? primary.relativePath),
                accessory: makeCopyList(copies.filter { $0.isPrimary == false })
            )
        } else {
            shownVideoCopies = []
            addDetailSection(.file, fields: fileFields, stackedField: pathField)
        }
        let providers = missingFormatProviders(video)
        if providers.isEmpty == false {
            addFormatExtensionHint(fileExtension: video.fileExtension, providers: providers)
        }
        addDetailSection(
            .video,
            fields: [
                (String(localized: .detailVideoCodec), valueOrUnavailable(
                    MediaProcessingService.videoCodecName(tag: media?.videoCodecTag) ?? media?.videoCodec
                )),
                (String(localized: .detailCodecTag), valueOrUnavailable(media?.videoCodecTag)),
                (String(localized: .detailCodecProfile), valueOrUnavailable(media?.videoProfile)),
                (String(localized: .detailResolution), formattedResolution(video)),
                (String(localized: .detailFrameRate), formattedFrameRate(media?.frameRate)),
                (String(localized: .detailBitRate), formattedBitRate(media?.videoBitRate)),
                (String(localized: .detailBitDepth), formattedBitDepth(media?.bitDepth)),
                (String(localized: .detailColorType), formattedColorInfo(media)),
                (String(localized: .detailRotation), formattedRotation(media?.rotationDegrees)),
            ]
        )
        addDetailSection(
            .audio,
            fields: [
                (String(localized: .detailAudioCodec), valueOrUnavailable(media?.audioCodec)),
                (String(localized: .detailCodecTag), valueOrUnavailable(media?.audioCodecTag)),
                (String(localized: .detailCodecProfile), valueOrUnavailable(media?.audioProfile)),
                (String(localized: .detailChannels), formattedChannels(media?.audioChannels)),
                (String(localized: .detailSampleRate), formattedSampleRate(media?.audioSampleRate)),
                (String(localized: .detailBitRate), formattedBitRate(media?.audioBitRate)),
            ]
        )
        // Shown only for some videos, so they come last and the sections above keep their place.
        if let captureInfo = captureInfo(for: video) {
            addCaptureSections(captureInfo)
        }
        updateDetailDisclosureButton()
        updateScrollDocumentSize()
    }

    private var mode: Mode {
        Self.mode(forSegment: sectionControl.selectedSegment, in: browsingContext)
    }

    /// The copies of a video with more than one, or nil while they load; Details redraws once they arrive.
    private func videoCopies(for video: VideoRecord) -> [VideoCopy]? {
        guard video.copyCount > 1, let loadVideoCopies else { return nil }
        let key = "\(video.id)|\(video.copyCount)|\(video.missingCopyCount)|\(video.relativePath)|\(video.availability)|\(videoCopiesRevision)"
        // Until the new statuses arrive, the same video keeps showing its list instead of flickering.
        let shownWhileLoading = videoCopiesCache.flatMap { $0.key.hasPrefix("\(video.id)|") ? $0.copies : nil }
        if let cached = videoCopiesCache, cached.key == key { return cached.copies }
        guard videoCopiesLoadingKey != key else { return shownWhileLoading }
        videoCopiesLoadingKey = key
        videoCopiesTask?.cancel()
        videoCopiesTask = Task { [weak self] in
            let copies = await loadVideoCopies(video)
            guard let self, !Task.isCancelled else { return }
            videoCopiesLoadingKey = nil
            let previous = videoCopiesCache?.copies ?? []
            videoCopiesCache = (key, copies)
            // A list already shown is redrawn even when it shrank to one copy, so it doesn't stay stale.
            guard previous != copies, copies.count > 1 || previous.count > 1,
                  selectedVideo?.id == video.id, mode == .details else { return }
            renderSelection()
        }
        return shownWhileLoading
    }

    /// Checks the shown video's copies again, such as after a drive is connected.
    func refreshVideoCopies() {
        videoCopiesRevision += 1
        guard let video = selectedVideo, mode == .details else { return }
        _ = videoCopies(for: video)
    }

    /// Each copy's path, whether it is the primary one or can't be opened, and its actions.
    private func makeCopyList(_ copies: [VideoCopy]) -> NSView {
        shownVideoCopies = copies
        let title = NSTextField(labelWithString: String(localized: "detail.otherCopies", defaultValue: "Other Copies"))
        title.font = .systemFont(ofSize: 11)
        title.textColor = .secondaryLabelColor
        let list = NSStackView(views: [title])
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        for (index, copy) in copies.enumerated() {
            let row = makeCopyRow(copy, index: index)
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        return list
    }

    private func makeCopyRow(_ copy: VideoCopy, index: Int) -> NSView {
        let pathLabel = NSTextField(wrappingLabelWithString: copy.path ?? copy.relativePath)
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = copy.status == .available ? .labelColor : .secondaryLabelColor
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [pathLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        var notes: [String] = []
        switch copy.status {
        case .available: break
        case .notConnected: notes.append(String(localized: "detail.copy.notConnected", defaultValue: "Not Connected"))
        case .noAccess: notes.append(String(localized: "detail.copy.noAccess", defaultValue: "No Access"))
        case .missing: notes.append(String(localized: "detail.copy.missing", defaultValue: "Can’t Be Found"))
        }
        if notes.isEmpty == false {
            let note = NSTextField(labelWithString: notes.joined(separator: " · "))
            note.font = .systemFont(ofSize: 10)
            note.textColor = copy.status == .missing ? .systemOrange : .secondaryLabelColor
            // Above the path, so it reads as the label of this copy and not of the one below.
            text.insertArrangedSubview(note, at: 0)
        }
        pathLabel.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true

        let menu = copyMenu(for: copy, index: index)
        let actions = NSButton(
            image: NSImage(
                systemSymbolName: "ellipsis.circle",
                accessibilityDescription: String(localized: "detail.copy.actions", defaultValue: "Copy Actions")
            ) ?? NSImage(),
            target: self,
            action: #selector(showCopyMenu(_:))
        )
        actions.isBordered = false
        actions.contentTintColor = .secondaryLabelColor
        actions.tag = index
        actions.toolTip = String(localized: "detail.copy.actions", defaultValue: "Copy Actions")
        actions.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [text, actions])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 6
        row.menu = menu
        return row
    }

    private func copyMenu(for copy: VideoCopy, index: Int) -> NSMenu {
        let menu = NSMenu()
        let reveal = NSMenuItem(
            title: String(localized: "video.action.reveal", defaultValue: "Show in Finder"),
            action: copy.status == .available ? #selector(revealCopy(_:)) : nil,
            keyEquivalent: ""
        )
        let primary = NSMenuItem(
            title: String(localized: "detail.copy.setPrimary", defaultValue: "Use as Primary Copy"),
            action: copy.isPrimary ? nil : #selector(setPrimaryCopy(_:)),
            keyEquivalent: ""
        )
        let remove = NSMenuItem(
            title: String(localized: "detail.copy.remove", defaultValue: "Remove Copy from Tagivy"),
            action: #selector(removeCopy(_:)),
            keyEquivalent: ""
        )
        for item in [reveal, primary, remove] {
            item.target = self
            item.tag = index
            menu.addItem(item)
            if item === primary { menu.addItem(.separator()) }
        }
        menu.autoenablesItems = false
        reveal.isEnabled = reveal.action != nil
        primary.isEnabled = primary.action != nil
        remove.isEnabled = remove.action != nil
        return menu
    }

    @objc private func showCopyMenu(_ sender: NSButton) {
        guard shownVideoCopies.indices.contains(sender.tag) else { return }
        let copy = shownVideoCopies[sender.tag]
        let menu = copyMenu(for: copy, index: sender.tag)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func revealCopy(_ sender: NSMenuItem) {
        guard shownVideoCopies.indices.contains(sender.tag) else { return }
        onRevealCopy?(shownVideoCopies[sender.tag])
    }

    @objc private func setPrimaryCopy(_ sender: NSMenuItem) {
        guard shownVideoCopies.indices.contains(sender.tag) else { return }
        onSetPrimaryCopy?(shownVideoCopies[sender.tag]) { [weak self] _ in self?.reloadVideoCopies() }
    }

    @objc private func removeCopy(_ sender: NSMenuItem) {
        guard shownVideoCopies.indices.contains(sender.tag) else { return }
        onRemoveCopy?(shownVideoCopies[sender.tag]) { [weak self] _ in self?.reloadVideoCopies() }
    }

    private func reloadVideoCopies() {
        videoCopiesCache = nil
        videoCopiesLoadingKey = nil
        guard selectedVideo != nil, mode == .details else { return }
        renderSelection()
    }

    /// Tags and Details are always the first two sections; Unavailable Videos adds Resolve after them,
    /// so a section keeps its position when the context changes.
    nonisolated static func sectionCount(in context: InspectorBrowsingContext) -> Int {
        context == .unavailable ? 3 : 2
    }

    /// Unavailable Videos opens on Resolve; elsewhere the Inspector opens on Tags.
    nonisolated static func initialSegment(in context: InspectorBrowsingContext) -> Int {
        context == .unavailable ? 2 : 0
    }

    nonisolated static func mode(forSegment segment: Int, in context: InspectorBrowsingContext) -> Mode {
        switch segment {
        case 1: .details
        case 2 where context == .unavailable: .resolve
        default: .tags
        }
    }

    private func addScanCandidateDetails(_ candidates: [ScannedVideoCandidate]) {
        guard candidates.isEmpty == false else {
            addSecondaryText(String(
                localized: "scan.inspector.empty",
                defaultValue: "Select a video to view its file information."
            ))
            return
        }
        guard candidates.count == 1, let candidate = candidates.first else {
            addPrimaryText(String(
                localized: "scan.inspector.selection",
                defaultValue: "\(candidates.count) Videos Selected"
            ))
            addField(
                title: String(localized: .detailTotalSize),
                value: ByteCountFormatter.string(
                    fromByteCount: candidates.reduce(Int64(0)) { $0 + $1.video.fileSize },
                    countStyle: .file
                )
            )
            return
        }
        addPrimaryText(candidate.video.filename)
        addField(
            title: String(localized: "scan.inspector.status", defaultValue: "Status"),
            value: String(localized: "scan.inspector.pending", defaultValue: "Waiting to Import")
        )
        let relativeFolder = (candidate.video.relativePath as NSString)
            .deletingLastPathComponent
        let location = relativeFolder.isEmpty
            ? candidate.sourceName
            : "\(candidate.sourceName) / \(relativeFolder)"
        addField(
            title: String(localized: .detailPath),
            value: location
        )
        addField(
            title: String(localized: .detailExtension),
            value: candidate.video.fileExtension.uppercased()
        )
        addField(
            title: String(localized: .detailSize),
            value: ByteCountFormatter.string(
                fromByteCount: candidate.video.fileSize,
                countStyle: .file
            )
        )
        addField(
            title: String(localized: .detailCreated),
            value: formattedDate(candidate.video.creationDate)
        )
        addField(
            title: String(localized: .detailModified),
            value: formattedDate(candidate.video.modificationDate)
        )
    }

    private func addResolveControls(for videos: [VideoRecord]) {
        guard videos.isEmpty == false else {
            addPrimaryText(String(
                localized: "unavailable.resolve.empty.title",
                defaultValue: "Select a video to resolve"
            ))
            addSecondaryText(String(
                localized: "unavailable.resolve.empty.detail",
                defaultValue: "Select a video to see its status and available actions."
            ))
            return
        }

        guard let video = selectedVideo else {
            addPrimaryText(String(
                format: String(
                    localized: "unavailable.resolve.selection.title",
                    defaultValue: "%lld Unavailable Videos Selected"
                ),
                videos.count
            ))
            addSecondaryText(String(
                localized: "unavailable.resolve.selection.relinkFolder",
                defaultValue: "Relink finds these videos in a folder or drive you choose."
            ))
            addUnavailableSelectionCounts(videos)
            addResolveActions(showsRelink: true)
            return
        }

        // Everything here is unavailable or offline, so no status line: the filename, where the
        // original was, and the actions.
        addFilename(video.filename)
        switch video.availability {
        case .unavailable:
            let lastKnownLocation = lastKnownLocationDisplay(for: video)
            let field = makeStackedField(title: lastKnownLocation.title, value: lastKnownLocation.value)
            contentStack.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
            addResolveActions(showsRelink: true)
        case .offline:
            let source = offlineSourceName(video).flatMap { $0.isEmpty ? nil : $0 }
            addFieldRows([(
                String(localized: "unavailable.resolve.source", defaultValue: "Source"),
                source.map {
                    String(
                        format: String(
                            localized: "unavailable.resolve.source.offline.named",
                            defaultValue: "“%@” is not connected"
                        ),
                        $0
                    )
                } ?? String(
                    localized: "unavailable.resolve.source.offline",
                    defaultValue: "The source is not connected"
                )
            )])
            addResolveActions(showsRelink: true)
        case .available:
            addSecondaryText(String(localized: .inspectorEmpty))
        }
    }

    private func lastKnownLocationDisplay(for video: VideoRecord) -> (title: String, value: String) {
        if let path = filePath(video), path.isEmpty == false {
            return (
                String(localized: "detail.lastKnownLocation", defaultValue: "Last Known Location"),
                path
            )
        }
        return (
            String(localized: "detail.lastKnownFile", defaultValue: "Last Known File"),
            video.filename
        )
    }

    private func addUnavailableSelectionCounts(_ videos: [VideoRecord]) {
        let counts: [(String, Int)] = [
            (String(localized: "detail.accessUnavailable", defaultValue: "Unavailable"),
             videos.filter { $0.availability == .unavailable }.count),
            (String(localized: .videoOfflineBadge),
             videos.filter { $0.availability == .offline }.count),
        ].filter { $0.1 > 0 }
        addFieldRows(counts.map { ($0.0, $0.1.formatted()) })
    }

    /// A path on its own line under its label, so a long path wraps across the full width.
    private func makeStackedField(title: String, value: String) -> NSStackView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 11)
        titleLabel.textColor = .secondaryLabelColor
        let valueLabel = NSTextField(wrappingLabelWithString: value)
        valueLabel.font = .systemFont(ofSize: 11)
        valueLabel.isSelectable = true
        let field = NSStackView(views: [titleLabel, valueLabel])
        field.orientation = .vertical
        field.alignment = .leading
        field.spacing = 3
        valueLabel.widthAnchor.constraint(equalTo: field.widthAnchor).isActive = true
        return field
    }

    /// Relink (in the accent color) and Remove side by side, as standard push buttons of one width.
    /// Remove's confirmation says what it deletes.
    private func addResolveActions(showsRelink: Bool) {
        var buttons: [NSButton] = []
        if showsRelink {
            let isRelinking = selectedVideos.contains { relinkingVideoIDs.contains($0.id) }
            let relinkButton = NSButton(
                title: !isRelinking
                    ? String(localized: "unavailable.inspector.relink", defaultValue: "Relink…")
                    : relinkingVideoIDs.count == 1
                    ? String(
                        localized: "unavailable.relink.checking",
                        defaultValue: "Checking the selected file…"
                    )
                    : String(localized: "unavailable.relinkFolder.finding", defaultValue: "Finding Videos…"),
                target: self,
                action: #selector(relinkSelectedVideo)
            )
            relinkButton.bezelColor = .controlAccentColor
            relinkButton.isEnabled = relinkingVideoIDs.isEmpty
            buttons.append(relinkButton)
        }
        let removeButton = NSButton(
            title: String(localized: "unavailable.inspector.remove", defaultValue: "Remove…"),
            target: self,
            action: #selector(removeSelectedUnavailableVideos)
        )
        removeButton.isEnabled = selectedVideos.contains { relinkingVideoIDs.contains($0.id) } == false
        buttons.append(removeButton)
        let row = NSStackView(views: buttons)
        row.orientation = .horizontal
        row.spacing = 8
        // Only once the buttons share the row can their widths be tied.
        for button in buttons.dropFirst() {
            button.widthAnchor.constraint(equalTo: buttons[0].widthAnchor).isActive = true
        }
        contentStack.addArrangedSubview(row)
        contentStack.setCustomSpacing(16, after: contentStack.arrangedSubviews[contentStack.arrangedSubviews.count - 2])
    }

    @objc private func relinkSelectedVideo() {
        let videos = selectedVideos
        guard videos.isEmpty == false, relinkingVideoIDs.isEmpty,
              videos.allSatisfy({ $0.availability != .available }) else { return }
        onRelinkVideos(videos)
    }

    @objc private func removeSelectedUnavailableVideos() {
        let videos = selectedVideos.filter { $0.availability != .available }
        guard browsingContext == .unavailable,
              videos.isEmpty == false,
              videos.count == selectedVideos.count,
              let window = view.window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if videos.count > 1 {
            alert.messageText = String(
                format: String(
                    localized: "unavailable.remove.title.multiple",
                    defaultValue: "Remove %lld records from Tagivy?"
                ),
                videos.count
            )
            alert.informativeText = String(
                localized: "unavailable.remove.detail.multiple",
                defaultValue: "The original tags and media information for these records will be deleted from Tagivy. This will not affect original files that may exist on your Mac."
            )
        } else {
            alert.messageText = String(
                localized: "unavailable.remove.title",
                defaultValue: "Remove this record from Tagivy?"
            )
            alert.informativeText = String(
                localized: "unavailable.remove.detail",
                defaultValue: "The original tags and media information will be deleted from Tagivy. This will not affect the original file that may exist on your Mac."
            )
        }
        alert.addRemoveAndCancelButtons()
        let videoIDs = videos.map(\.id)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.onRemoveVideos(videoIDs) { [weak self] succeeded in
                guard succeeded else { return }
                self?.onVideoRemoved?(videoIDs.count)
            }
        }
    }

    private func addPrimaryText(_ value: String) {
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        contentStack.addArrangedSubview(label)
    }

    /// The file name with its copy button, and an optional control at the end of the row.
    private func addFilename(_ filename: String, trailing: NSView? = nil) {
        let label = NSTextField(wrappingLabelWithString: filename)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.isSelectable = true

        let image = NSImage(
            systemSymbolName: "doc.on.doc",
            accessibilityDescription: String(localized: .accessibilityCopyFilename)
        ) ?? NSImage()
        let copyButton = NSButton(image: image, target: self, action: #selector(copyFilename(_:)))
        copyButtonOnScreen = copyButton
        copyButton.title = ""
        copyButton.imagePosition = .imageOnly
        copyButton.isBordered = false
        copyButton.controlSize = .small
        copyButton.contentTintColor = .secondaryLabelColor
        copyButton.toolTip = String(localized: .accessibilityCopyFilename)
        if let copyFeedback, copyFeedback.videoID == selectedVideo?.id, copyFeedback.until > Date() {
            let copied = String(localized: "detail.copied", defaultValue: "Copied")
            copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: copied)
            copyButton.toolTip = copied
        }
        copyButton.setAccessibilityLabel(String(localized: .accessibilityCopyFilename))
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let filenameRow = NSStackView(views: [label, copyButton])
        if let trailing {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            trailing.setContentHuggingPriority(.required, for: .horizontal)
            trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
            filenameRow.addArrangedSubview(spacer)
            filenameRow.addArrangedSubview(trailing)
        }
        filenameRow.orientation = .horizontal
        filenameRow.alignment = .centerY
        filenameRow.spacing = 6
        contentStack.addArrangedSubview(filenameRow)
        filenameRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    /// The media extensions that would read a video Tagivy could not read, in a format no installed
    /// extension reads yet.
    private func missingFormatProviders(_ video: VideoRecord) -> [FormatExtension] {
        guard video.metadataStatus == .failed || video.thumbnailStatus == .failed else { return [] }
        return FormatExtensionMonitor.shared.state.missingProviders(forFileExtension: video.fileExtension)
    }

    private func addFormatExtensionHint(fileExtension: String, providers: [FormatExtension]) {
        let format = AddedFormat.name(fileExtension: fileExtension)
        let message = String(
            localized: "detail.formatNeedsOne",
            defaultValue: "To read \(format) video, install \(providers[0].name)."
        )
        addSecondaryText(message)
        let button = NSButton(
            title: String(localized: "detail.openFormatsSettings", defaultValue: "Open Formats Settings"),
            target: self,
            action: #selector(showFormatsSettings)
        )
        button.controlSize = .small
        contentStack.addArrangedSubview(button)
    }

    @objc private func showFormatsSettings() {
        onShowFormatsSettings?()
    }

    private func addSecondaryText(_ value: String) {
        let label = InspectorWrappingHelpLabel(value)
        contentStack.addArrangedSubview(label)
        label.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        label.updateMeasuredWidth(contentWidth.constant)
    }

    private func addField(title: String, value: String) {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        let valueLabel = NSTextField(wrappingLabelWithString: value)
        valueLabel.isSelectable = true
        let fieldStack = NSStackView(views: [titleLabel, valueLabel])
        fieldStack.orientation = .vertical
        fieldStack.alignment = .leading
        fieldStack.spacing = 2
        contentStack.addArrangedSubview(fieldStack)
    }

    /// The capture info of the video, once read; the first call for a video starts reading it and shows
    /// Details again when it arrives.
    private func addCaptureSections(_ captureInfo: VideoCaptureInfo) {
        if let camera = captureInfo.camera {
            addDetailSection(.capture, fields: [(String(localized: "detail.camera", defaultValue: "Camera"), camera)])
        }
        if let coordinate = captureInfo.coordinate {
            // A collapsed Location doesn't load its map.
            addDetailSection(
                .location,
                fields: [],
                accessory: collapsedDetailSections.contains(.location) ? nil : locationView(showing: coordinate)
            )
        }
    }

    private func captureInfo(for video: VideoRecord) -> VideoCaptureInfo? {
        // The read status is part of the key: once a media extension makes the video readable, read again.
        let key = "\(video.id)|\(String(describing: video.modificationDate))|\(video.metadataStatus)|\(video.availability)"
        if let cached = captureInfoCache[key] { return cached }
        guard let loadCaptureInfo, captureInfoLoadingKey != key, captureInfoUnreadableKey != key else { return nil }
        captureInfoLoadingKey = key
        captureInfoTask?.cancel()
        captureInfoTask = Task { [weak self] in
            let loaded = await loadCaptureInfo(video)
            guard let self, !Task.isCancelled else { return }
            captureInfoLoadingKey = nil
            // A file that can't be read now, such as one still in iCloud, isn't read again on every
            // redraw, but is tried again the next time it's selected.
            guard let info = loaded else {
                captureInfoUnreadableKey = key
                return
            }
            if captureInfoCache.count > 500 { captureInfoCache.removeAll() }
            captureInfoCache[key] = info
            // The sections are added below the ones already shown, so a text selection there stays.
            guard !info.isEmpty, selectedVideo?.id == video.id, mode == .details,
                  renderedDetailSections.contains(.file),
                  !renderedDetailSections.contains(.capture), !renderedDetailSections.contains(.location)
            else { return }
            addCaptureSections(info)
            updateDetailDisclosureButton()
            updateScrollDocumentSize()
        }
        return nil
    }

    private func locationView(showing coordinate: CaptureCoordinate) -> NSView {
        let coordinates = NSTextField(labelWithString: coordinate.displayString)
        coordinates.font = .systemFont(ofSize: 11)
        coordinates.textColor = .secondaryLabelColor
        coordinates.isSelectable = true
        let stack = NSStackView(views: [locationMap(showing: coordinate), coordinates])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.arrangedSubviews[0].widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func locationMap(showing coordinate: CaptureCoordinate) -> NSView {
        let map = locationMapView
        if mapCoordinate != coordinate {
            mapCoordinate = coordinate
            map.removeAnnotations(map.annotations)
            let pin = MKPointAnnotation()
            pin.coordinate = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
            map.addAnnotation(pin)
            map.shownRegion = MKCoordinateRegion(center: pin.coordinate, latitudinalMeters: 2000, longitudinalMeters: 2000)
        }
        return map
    }

    @objc private func showLocationInMaps() {
        guard let mapCoordinate,
              let point = Optional(String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), mapCoordinate.latitude, mapCoordinate.longitude)),
              let url = URL(string: "maps://?q=\(point)&ll=\(point)")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// The section title's chevron, drawn in a fixed square so the title doesn't move when it turns.
    private static func disclosureImage(expanded: Bool) -> NSImage {
        let symbol = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)) ?? NSImage()
        let side: CGFloat = 12
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let size = symbol.size
            symbol.draw(in: NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2, width: size.width, height: size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    private func addDetailSection(
        _ section: DetailSection,
        fields: [(String, String)],
        stackedField: (String, String)? = nil,
        accessory: NSView? = nil
    ) {
        renderedDetailSections.append(section)
        let header = NSButton(
            title: section.title,
            target: self,
            action: #selector(toggleDetailSection(_:))
        )
        header.tag = section.rawValue
        header.isBordered = false
        header.bezelStyle = .inline
        header.font = .systemFont(ofSize: 12, weight: .semibold)
        header.alignment = .left
        header.imagePosition = .imageLeading
        header.image = Self.disclosureImage(expanded: !collapsedDetailSections.contains(section))
        header.contentTintColor = .secondaryLabelColor
        header.setAccessibilityLabel(section.title)

        let isCollapsed = collapsedDetailSections.contains(section)
        let group = NSStackView(views: [header])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 7
        contentStack.addArrangedSubview(group)
        group.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        header.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        // A section can hold only an accessory, such as Location's map; an empty grid has no columns to set up.
        if fields.isEmpty == false {
            let grid = makeFieldGrid(fields)
            grid.isHidden = isCollapsed
            group.addArrangedSubview(grid)
            grid.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        }
        if let (title, value) = stackedField {
            let field = makeStackedField(title: title, value: value)
            field.isHidden = isCollapsed
            group.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        }
        if let accessory {
            accessory.isHidden = isCollapsed
            group.addArrangedSubview(accessory)
            accessory.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        }

        let separator = NSBox()
        separator.boxType = .separator
        contentStack.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    /// Label on the left, value on the right, as in the Details sections.
    private func makeFieldGrid(_ fields: [(String, String)]) -> NSGridView {
        let rows = fields.map { title, value -> [NSView] in
            let titleLabel = NSTextField(labelWithString: title)
            titleLabel.font = .systemFont(ofSize: 11)
            titleLabel.textColor = .secondaryLabelColor
            titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            let valueLabel = NSTextField(wrappingLabelWithString: value)
            valueLabel.font = .systemFont(ofSize: 11)
            valueLabel.alignment = .right
            valueLabel.isSelectable = true
            valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return [titleLabel, valueLabel]
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 7
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .trailing
        return grid
    }

    private func addFieldRows(_ fields: [(String, String)]) {
        let grid = makeFieldGrid(fields)
        contentStack.addArrangedSubview(grid)
        grid.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private var allRenderedDetailSectionsCollapsed: Bool {
        renderedDetailSections.allSatisfy(collapsedDetailSections.contains)
    }

    private func updateDetailDisclosureButton() {
        let expands = allRenderedDetailSectionsCollapsed
        let title = expands
            ? String(localized: "detail.expandAll", defaultValue: "Expand All")
            : String(localized: "detail.collapseAll", defaultValue: "Collapse All")
        detailDisclosureButton.image = NSImage(
            systemSymbolName: expands ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
            accessibilityDescription: title
        )
        detailDisclosureButton.toolTip = title
    }

    @objc private func toggleAllDetailSections() {
        if allRenderedDetailSectionsCollapsed {
            collapsedDetailSections.removeAll()
        } else {
            collapsedDetailSections = Set(DetailSection.allCases)
        }
        renderSelection()
    }

    @objc private func toggleDetailSection(_ sender: NSButton) {
        guard let section = DetailSection(rawValue: sender.tag) else { return }
        // Option-click opens or closes every section, as disclosure triangles do across macOS.
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            collapsedDetailSections = collapsedDetailSections.contains(section) ? [] : Set(DetailSection.allCases)
            renderSelection()
            return
        }
        if collapsedDetailSections.contains(section) {
            collapsedDetailSections.remove(section)
        } else {
            collapsedDetailSections.insert(section)
        }
        renderSelection()
    }

    private func formattedDuration(_ duration: Double?) -> String {
        guard let duration, duration.isFinite else {
            return unknownFieldValue
        }
        let totalSeconds = max(0, Int(duration.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return String(localized: .detailUnknown) }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func valueOrUnavailable(_ value: String?) -> String {
        guard let value, value.isEmpty == false else {
            return unknownFieldValue
        }
        return value
    }

    private func formattedContainer(_ media: MediaSourceInfo?) -> String {
        guard let format = media?.containerFormat, format.isEmpty == false else {
            return unknownFieldValue
        }
        guard let brand = media?.containerBrand, brand.isEmpty == false else { return format }
        return "\(format) · \(brand)"
    }

    private func formattedResolution(_ video: VideoRecord) -> String {
        guard let width = video.width, let height = video.height else {
            return unknownFieldValue
        }
        return "\(width) × \(height)"
    }

    private func formattedFrameRate(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else {
            return unknownFieldValue
        }
        let number = value.formatted(.number.precision(.fractionLength(0...3)))
        return String(localized: .detailFramesPerSecond(number))
    }

    private func formattedBitRate(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else {
            return unknownFieldValue
        }
        if value >= 1_000_000 {
            let number = (value / 1_000_000).formatted(.number.precision(.fractionLength(0...2)))
            return String(localized: .detailMegabitsPerSecond(number))
        }
        let number = (value / 1_000).formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: .detailKilobitsPerSecond(number))
    }

    private func formattedBitDepth(_ value: Int?) -> String {
        guard let value, value > 0 else {
            return unknownFieldValue
        }
        return String(localized: .detailBitDepthValue(value))
    }

    private func formattedColorInfo(_ media: MediaSourceInfo?) -> String {
        guard let media else { return unknownFieldValue }
        let transfer = media.colorTransfer ?? ""
        let colorType: String
        if transfer.localizedCaseInsensitiveContains("2084")
            || transfer.localizedCaseInsensitiveContains("PQ") {
            colorType = "HDR10"
        } else if transfer.localizedCaseInsensitiveContains("2100")
            || transfer.localizedCaseInsensitiveContains("HLG") {
            colorType = "HLG"
        } else if transfer.isEmpty == false || media.colorPrimaries != nil {
            colorType = "SDR"
        } else {
            return unknownFieldValue
        }

        guard let primaries = media.colorPrimaries else { return colorType }
        let colorSpace: String?
        if primaries.localizedCaseInsensitiveContains("2020") {
            colorSpace = "BT.2020"
        } else if primaries.localizedCaseInsensitiveContains("709") {
            colorSpace = "BT.709"
        } else if primaries.localizedCaseInsensitiveContains("P3") {
            colorSpace = "Display P3"
        } else {
            colorSpace = nil
        }
        return [colorType, colorSpace].compactMap { $0 }.joined(separator: " · ")
    }

    private func formattedRotation(_ value: Double?) -> String {
        guard let value, value.isFinite else {
            return unknownFieldValue
        }
        return "\(value.formatted(.number.precision(.fractionLength(0...1))))°"
    }

    private func formattedChannels(_ value: Int?) -> String {
        guard let value, value > 0 else {
            return unknownFieldValue
        }
        let layout: String? = switch value {
        case 1: String(localized: .detailMono)
        case 2: String(localized: .detailStereo)
        case 6: String(localized: .detailSurroundFiveOne)
        default: nil
        }
        let count = String(localized: .detailChannelCount(value))
        return [layout, count].compactMap { $0 }.joined(separator: " · ")
    }

    private func formattedSampleRate(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else {
            return unknownFieldValue
        }
        let number = (value / 1_000).formatted(.number.precision(.fractionLength(0...2)))
        return String(localized: .detailKilohertz(number))
    }

    private func addTagControls() {
        guard selectedVideos.isEmpty == false else { return }
        // Check marks of another selection may only stay while the list they belong to is already on
        // screen and about to be updated; a list that appears fresh waits for its own states.
        guard tagStateVideoIDs == selectedVideos.map(\.id) || tagListWasOnScreen else {
            addSecondaryText(String(localized: .tagLoading))
            return
        }
        isShowingTagList = true
        let hasExactMatch = tags.contains(where: tagSearchMatchesName(of:))
        if tagSearchText.isEmpty == false, hasExactMatch == false, canBeginCreatingTag {
            addCreateTagHint(title: tagSearchText)
        }
        var visibleTags = orderedTags.filter {
            tagSearchText.isEmpty
                || $0.name.range(of: tagSearchText, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        // While searching, recent tags are just the first matches; with no search they get a section.
        var showsRecentSection = false
        if tagSearchText.isEmpty {
            let recentTags = visibleTags.filter { recentTagIDs.contains($0.id) }
            if recentTags.isEmpty == false {
                addTagGroupHeader(String(localized: .tagRecentlyUsed))
                addTagCapsules(recentTags, oneItemPerRow: tagLayout == .list)
                if let recentSection = contentStack.arrangedSubviews.last {
                    contentStack.setCustomSpacing(16, after: recentSection)
                }
                visibleTags.removeAll { recentTagIDs.contains($0.id) }
                showsRecentSection = true
            }
        }
        // Below Recently Used, the rest needs its own title so the two lists don't run together.
        let restTitle = String(localized: .tagAllTagsSection)
        switch tagLayout {
        case .list:
            if showsRecentSection, visibleTags.isEmpty == false { addTagGroupHeader(restTitle) }
            addTagCapsules(visibleTags, oneItemPerRow: true)
        case .compact:
            for group in InspectorTagList.groups(visibleTags, allTags: tags) {
                if let parent = group.parent {
                    addTagGroupHeader(tagPath(for: parent))
                } else if showsRecentSection {
                    addTagGroupHeader(restTitle)
                }
                addTagCapsules(group.tags, oneItemPerRow: false)
            }
        }
        if tagSearchText.isEmpty, tags.isEmpty {
            addSecondaryText(String(localized: .tagEmpty))
        } else if tagSearchText.isEmpty == false, visibleTags.isEmpty, hasExactMatch {
            addSecondaryText(String(localized: .tagNoMatches))
        }
    }

    private func tagSearchMatchesName(of tag: TagRecord) -> Bool {
        tag.name.compare(tagSearchText, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private func addTagGroupHeader(_ title: String) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contentStack.addArrangedSubview(label)
        label.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor).isActive = true
        contentStack.setCustomSpacing(5, after: label)
    }

    private func addTagCapsules(_ tags: [TagRecord], oneItemPerRow: Bool) {
        guard tags.isEmpty == false else { return }
        let capsules = tags.map { tag in
            let capsule = TagCapsuleButton(tag: tag, target: self, action: #selector(toggleTag(_:)))
            capsule.toolTip = tagPath(for: tag)
            capsule.state = InspectorTagList.controlState(tagStates[tag.id] ?? .off)
            capsule.onMoveFocus = { [weak self] capsule, step in self?.moveTagFocus(from: capsule, by: step) }
            capsule.onMoveFocusVertically = { [weak self] capsule, direction in
                self?.moveTagFocusVertically(from: capsule, direction: direction)
            }
            tagCapsules[tag.id] = capsule
            return capsule
        }
        tagCapsuleFocusOrder.append(contentsOf: capsules)
        let flow = TagCapsuleFlowView(items: capsules, oneItemPerRow: oneItemPerRow)
        contentStack.addArrangedSubview(flow)
        flow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func moveTagFocus(from capsule: TagCapsuleButton, by step: Int) {
        guard let index = tagCapsuleFocusOrder.firstIndex(where: { $0 === capsule }) else { return }
        let target = index + step
        if target < 0, tagToolbar.isHidden == false {
            view.window?.makeFirstResponder(tagSearchField)
            return
        }
        guard tagCapsuleFocusOrder.indices.contains(target) else { return }
        let next = tagCapsuleFocusOrder[target]
        view.window?.makeFirstResponder(next)
        next.scrollToVisible(next.bounds.insetBy(dx: 0, dy: -8))
    }

    /// In the compact layout Up and Down move between lines of capsules; Up from the first line
    /// goes back to the search field, as Down from the search field comes into the list.
    private func moveTagFocusVertically(from capsule: TagCapsuleButton, direction: Int) {
        guard let index = tagCapsuleFocusOrder.firstIndex(where: { $0 === capsule }) else { return }
        view.layoutSubtreeIfNeeded()
        // Window coordinates grow upward; flip them so lines further down have larger y.
        let frames = tagCapsuleFocusOrder.map { button -> CGRect in
            let frame = button.convert(button.bounds, to: nil)
            return CGRect(x: frame.minX, y: -frame.maxY, width: frame.width, height: frame.height)
        }
        guard let target = TagCapsuleNavigation.verticalTarget(from: index, direction: direction, frames: frames) else {
            if direction < 0, tagToolbar.isHidden == false {
                view.window?.makeFirstResponder(tagSearchField)
            }
            return
        }
        let next = tagCapsuleFocusOrder[target]
        view.window?.makeFirstResponder(next)
        next.scrollToVisible(next.bounds.insetBy(dx: 0, dy: -8))
    }

    @objc private func changeTagLayout(_ sender: NSSegmentedControl) {
        tagLayout = sender.selectedSegment == 0 ? .list : .compact
        tagLayout.persist()
        rebuildTagListMovingCapsules()
    }

    /// Return in the search field creates a tag that doesn't exist yet, so the list only says so.
    private func addCreateTagHint(title: String) {
        let label = NSTextField(labelWithString: String(localized: .tagCreateOnReturnHint(title)))
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contentStack.addArrangedSubview(label)
        label.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor).isActive = true
    }

    @objc private func changeSection(_ sender: NSSegmentedControl) {
        closeNewTagPopover()
        renderSelection()
        scheduleInitialTagStateLoadIfNeeded()
    }

    @objc private func toggleTag(_ sender: TagCapsuleButton) {
        let tagID = sender.tagRecord.id
        let videoIDs = selectedVideos.map(\.id)
        let previousState = tagStates[tagID] ?? .off
        // Check marks still belong to the previous selection until its states load.
        guard videoIDs.isEmpty == false, tagStateVideoIDs == videoIDs else {
            sender.state = InspectorTagList.controlState(previousState)
            return
        }
        let nextState = InspectorTagList.toggledState(previousState)
        tagStates[tagID] = nextState
        sender.state = InspectorTagList.controlState(nextState)
        // A load that started before this change would bring back the old check mark.
        tagStateRequestRevision += 1
        onApplyTagDraft([], [tagID: nextState == .on], videoIDs) { [weak self] succeeded in
            // Show what was actually saved; a captured earlier state can be stale after quick repeat clicks.
            guard succeeded == false, let self else { return }
            if self.mode == .tags, self.selectedVideos.isEmpty == false {
                self.refreshTagAssignments()
            } else {
                // Not on screen now: forget the optimistic states so Tags loads them again when shown.
                self.tagStateVideoIDs = []
            }
        }
    }

    @objc private func searchTags(_ sender: NSSearchField) {
        tagSearchText = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        renderSelection()
    }

    /// Escape on a tag in the list, or any other inspector control that doesn't use it.
    override func cancelOperation(_ sender: Any?) {
        guard let onReleaseFocus else { return super.cancelOperation(sender) }
        onReleaseFocus()
    }

    /// Add Tags in the Video menu: shows the Tags section and puts the cursor in its search field,
    /// where typing finds a tag or offers to create it.
    var canFocusTagInput: Bool {
        browsingContext != .scanResults && selectedVideos.isEmpty == false
    }

    func focusTagInput() {
        guard canFocusTagInput else { return }
        if sectionControl.selectedSegment != 0 {
            sectionControl.selectedSegment = 0
            closeNewTagPopover()
            renderSelection()
            scheduleInitialTagStateLoadIfNeeded()
        }
        guard tagToolbar.isHidden == false else { return }
        view.window?.makeFirstResponder(tagSearchField)
        tagSearchField.selectText(nil)
    }

    /// Unlike Add Tags, moving between panes never switches the inspector from Details to Tags.
    var canFocusTagSearchInPlace: Bool {
        canFocusTagInput && mode == .tags && tagToolbar.isHidden == false
    }

    func focusTagSearchInPlace() {
        view.window?.makeFirstResponder(tagSearchField)
        tagSearchField.selectText(nil)
    }

    var canBeginCreatingTag: Bool {
        mode == .tags && selectedVideos.isEmpty == false
    }

    func beginCreatingTag() {
        guard canBeginCreatingTag else { return }
        sectionControl.selectedSegment = 0
        renderSelection()
        showNewTagPopover(
            relativeTo: tagSearchField.bounds,
            of: tagSearchField,
            suggestedName: tagSearchText
        )
    }

    private func showNewTagPopover(relativeTo rect: NSRect, of positioningView: NSView, suggestedName: String) {
        guard canBeginCreatingTag else { return }
        closeNewTagPopover()
        // Library refreshes can change the selection while the popover is open; the tag goes to the
        // videos it was opened for.
        let videoIDs = selectedVideos.map(\.id)
        let controller = NewTagPopoverViewController(
            suggestedName: suggestedName,
            parentOptions: parentTagOptions
        )
        controller.onCancel = { [weak self] in self?.closeNewTagPopover() }
        controller.onCreate = { [weak self] name, parentID in
            guard let self else { return String(localized: .tagCreateFailed) }
            let duplicateExists = self.tags.contains {
                $0.parentID == parentID
                    && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            guard duplicateExists == false else {
                return String(localized: .tagCreateDuplicate)
            }
            let creation = TagCreationDraft(id: UUID().uuidString, name: name, parentID: parentID)
            self.tagSearchText = ""
            self.tagSearchField.stringValue = ""
            self.closeNewTagPopover()
            self.renderSelection()
            self.onApplyTagDraft([creation], [creation.id: true], videoIDs) { _ in }
            return nil
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = controller
        newTagPopover = popover
        popover.show(relativeTo: rect, of: positioningView, preferredEdge: .maxY)
    }

    private func closeNewTagPopover() {
        newTagPopover?.performClose(nil)
        newTagPopover = nil
    }

    private var parentTagOptions: [NewTagParentOption] {
        tags
            .map { NewTagParentOption(id: $0.id, title: tagPath(for: $0)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func tagPath(for tag: TagRecord) -> String {
        var names = [tag.name]
        var parentID = tag.parentID
        var visited = Set([tag.id])
        while let currentID = parentID,
              visited.insert(currentID).inserted,
              let parent = tags.first(where: { $0.id == currentID }) {
            names.insert(parent.name, at: 0)
            parentID = parent.parentID
        }
        return names.joined(separator: " › ")
    }

    @objc private func copyFilename(_ sender: NSButton) {
        guard let filename = selectedVideo?.filename else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(filename, forType: .string)
        showCopied(on: sender)
    }

    /// The copy button turns into a checkmark for a moment, so the copy is seen where it was clicked.
    private func showCopied(on button: NSButton) {
        let copied = String(localized: "detail.copied", defaultValue: "Copied")
        let copyTitle = String(localized: .accessibilityCopyFilename)
        copyFeedbackGeneration += 1
        let generation = copyFeedbackGeneration
        copyFeedback = selectedVideo.map { ($0.id, Date().addingTimeInterval(1.5)) }
        button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: copied)
        button.toolTip = copied
        NSAccessibility.post(
            element: button,
            notification: .announcementRequested,
            userInfo: [.announcement: copied, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
        // A second click restarts the moment rather than restoring the checkmark later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak button] in
            guard let self, generation == copyFeedbackGeneration else { return }
            copyFeedback = nil
            // Details may have been redrawn meanwhile, with a new button in the file name row.
            guard let button = self.copyButtonOnScreen ?? button else { return }
            button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: copyTitle)
            button.toolTip = copyTitle
        }
    }

    private func scheduleInitialTagStateLoadIfNeeded() {
        guard mode == .tags,
              selectedVideos.isEmpty == false,
              tagStateVideoIDs != selectedVideos.map(\.id) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.refreshTagAssignments()
        }
    }

    private func updateTagSearchFieldVisibility() {
        guard isViewLoaded else { return }
        tagToolbar.isHidden = browsingContext == .scanResults
            || mode != .tags
            || selectedVideos.isEmpty
    }

    private func clearContent() {
        renderedDetailSections = []
        tagCapsules = [:]
        tagCapsuleFocusOrder = []
        isShowingTagList = false
        contentStack.arrangedSubviews.forEach {
            contentStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
    }

    private func updateScrollDocumentSize() {
        guard isViewLoaded else { return }
        let clipWidth = contentScrollView.contentSize.width
        guard clipWidth > Self.horizontalInset else { return }

        // A legacy scrollbar may occupy part of the external trailing gutter.
        let documentWidth = max(0, contentScrollView.bounds.width - 2 * Self.horizontalInset)
        let width = min(documentWidth, clipWidth - Self.horizontalInset)
        guard width > 0 else { return }
        contentWidth.constant = width
        for view in contentStack.arrangedSubviews {
            (view as? InspectorWrappingHelpLabel)?.updateMeasuredWidth(width)
            (view as? TagCapsuleFlowView)?.updateMeasuredWidth(width)
        }
        let height = ceil(contentStack.fittingSize.height) + Self.documentTopInset + Self.documentBottomInset
        let size = NSSize(width: clipWidth, height: height)
        if scrollDocument.frame.size != size {
            scrollDocument.setFrameSize(size)
        }
        scrollDocument.layoutSubtreeIfNeeded()
        contentScrollView.reflectScrolledClipView(contentScrollView.contentView)
    }

}

// A frame-sized scroll document does not give its stack a horizontal
// fitting proposal. Measure its help text against the actual clip width.
final class InspectorWrappingHelpLabel: NSTextField {
    private var measuredHeight: NSLayoutConstraint?
    private var measuredWidth: CGFloat = 0

    init(_ text: String) {
        super.init(frame: .zero)
        stringValue = text
        isEditable = false
        isSelectable = false
        isBezeled = false
        isBordered = false
        drawsBackground = false
        font = .systemFont(ofSize: NSFont.systemFontSize)
        textColor = .secondaryLabelColor
        cell?.usesSingleLineMode = false
        maximumNumberOfLines = 0
        lineBreakMode = .byWordWrapping
        cell?.wraps = true
        cell?.isScrollable = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateMeasuredWidth(_ width: CGFloat) {
        guard width > 0, abs(measuredWidth - width) > 0.5 else { return }
        measuredWidth = width
        preferredMaxLayoutWidth = width
        let textFont = font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let textSize = (stringValue as NSString).boundingRect(
            with: NSSize(width: max(1, width - 6), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: textFont]
        ).size
        let minimumHeight = ceil(textSize.height) + 4
        if let measuredHeight {
            measuredHeight.constant = minimumHeight
        } else {
            let constraint = heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight)
            constraint.isActive = true
            measuredHeight = constraint
        }
    }
}

private final class InspectorScrollDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private struct NewTagParentOption {
    let id: String
    let title: String
}

@MainActor
private final class NewTagPopoverViewController: NSViewController {
    var onCancel: (() -> Void)?
    var onCreate: ((String, String?) -> String?)?

    private let suggestedName: String
    private let parentOptions: [NewTagParentOption]
    private let nameField = NSTextField()
    private let parentPopup = NSPopUpButton()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    init(suggestedName: String, parentOptions: [NewTagParentOption]) {
        self.suggestedName = suggestedName
        self.parentOptions = parentOptions
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 300, height: 190)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = NSView()
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10

        let titleLabel = NSTextField(labelWithString: String(localized: .tagCreateTitle))
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(titleLabel)

        nameField.stringValue = suggestedName
        nameField.placeholderString = String(localized: .tagCreateNamePlaceholder)
        nameField.target = self
        nameField.action = #selector(createTag)
        addFormRow(title: String(localized: .tagCreateName), control: nameField, to: stack)

        parentPopup.addItem(withTitle: String(localized: .tagCreateTopLevelNoParent))
        for option in parentOptions {
            let item = NSMenuItem(title: option.title, action: nil, keyEquivalent: "")
            item.representedObject = option.id
            parentPopup.menu?.addItem(item)
        }
        addFormRow(title: String(localized: .tagCreateParent), control: parentPopup, to: stack)

        let noteLabel = NSTextField(
            wrappingLabelWithString: String(localized: .tagCreateNote)
        )
        noteLabel.font = .systemFont(ofSize: 10)
        noteLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(noteLabel)
        noteLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        errorLabel.font = .systemFont(ofSize: 10)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        stack.addArrangedSubview(errorLabel)
        errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let cancelButton = NSButton(
            title: String(localized: .actionCancel),
            target: self,
            action: #selector(cancel)
        )
        let createButton = NSButton(
            title: String(localized: .tagActionCreate),
            target: self,
            action: #selector(createTag)
        )
        createButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, createButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -14),
        ])
        view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nameField)
        nameField.selectText(nil)
    }

    private func addFormRow(title: String, control: NSView, to stack: NSStackView) {
        let label = NSTextField(labelWithString: title)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: 190).isActive = true
    }

    @objc private func cancel() {
        onCancel?()
    }

    @objc private func createTag() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty == false else {
            showError(String(localized: .tagValidationEnterName))
            return
        }
        let parentID = parentPopup.selectedItem?.representedObject as? String
        if let error = onCreate?(name, parentID) {
            showError(error)
        }
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        nameField.selectText(nil)
    }
}

enum InspectorTagList {
    struct Entry: Equatable {
        let id: String
        let name: String
    }

    static let reorderDuration: CFTimeInterval = 0.25
    static let recentTagLimit = 5

    /// The most recently assigned tags not yet on every selected video, newest first, so Return in
    /// the search field adds the latest one; then tags any of the selected videos have, then the rest,
    /// each in library order.
    static func order(
        _ tags: [TagRecord],
        states: [String: TagAssignmentState],
        recentTagIDs: [String] = []
    ) -> [TagRecord] {
        let recent = recentTags(tags, states: states, recentTagIDs: recentTagIDs)
        let recentIDs = Set(recent.map(\.id))
        let rest = tags.filter { recentIDs.contains($0.id) == false }
        let assigned = rest.filter { (states[$0.id] ?? .off) != .off }
        let unassigned = rest.filter { (states[$0.id] ?? .off) == .off }
        return recent + assigned + unassigned
    }

    /// Up to five most recently assigned tags not yet on every selected video, newest first.
    static func recentTags(
        _ tags: [TagRecord],
        states: [String: TagAssignmentState],
        recentTagIDs: [String]
    ) -> [TagRecord] {
        let tagsByID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        return Array(recentTagIDs
            .compactMap { tagsByID[$0] }
            .filter { states[$0.id] != .on }
            .prefix(recentTagLimit))
    }

    struct Group {
        let parent: TagRecord?
        let tags: [TagRecord]
    }

    /// Splits ordered tags by parent for the compact layout: top-level tags first, then each parent's
    /// children under it, parents in library order. Order inside a group follows the given order.
    static func groups(_ orderedTags: [TagRecord], allTags: [TagRecord]) -> [Group] {
        let parentIDs = allTags.map(\.id)
        let byParent = Dictionary(grouping: orderedTags, by: \.parentID)
        let tagsByID = Dictionary(uniqueKeysWithValues: allTags.map { ($0.id, $0) })
        var groups: [Group] = []
        if let topLevel = byParent[nil] {
            groups.append(Group(parent: nil, tags: topLevel))
        }
        for parentID in parentIDs {
            guard let children = byParent[parentID] else { continue }
            groups.append(Group(parent: tagsByID[parentID], tags: children))
        }
        // Children whose parent is missing still show, at the top level.
        let orphans = orderedTags.filter { tag in tag.parentID.map { tagsByID[$0] == nil } ?? false }
        if orphans.isEmpty == false {
            if let first = groups.first, first.parent == nil {
                groups[0] = Group(parent: nil, tags: first.tags + orphans)
            } else {
                groups.insert(Group(parent: nil, tags: orphans), at: 0)
            }
        }
        return groups
    }

    static func entries(_ tags: [TagRecord]) -> [Entry] {
        tags.map { Entry(id: $0.id, name: $0.name) }
    }

    static func toggledState(_ state: TagAssignmentState) -> TagAssignmentState {
        state == .on ? .off : .on
    }

    static func controlState(_ state: TagAssignmentState) -> NSControl.StateValue {
        switch state {
        case .off: .off
        case .mixed: .mixed
        case .on: .on
        }
    }
}

/// The Location map. Its region is applied once the view has its size, since MapKit fits a region to
/// the view's shape and a region set while it is still zero-sized can come out at the wrong zoom.
private final class LocationMapView: MKMapView {
    /// VoiceOver's press, which doesn't reach the click gesture.
    var onPress: (() -> Void)?
    var shownRegion: MKCoordinateRegion? {
        didSet { applyRegion() }
    }
    private var appliedSize: NSSize = .zero

    override func layout() {
        super.layout()
        if bounds.size != appliedSize { applyRegion() }
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return onPress != nil
    }

    /// The map doesn't pan, so scrolling over it scrolls Details.
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    private func applyRegion() {
        guard let shownRegion, bounds.width > 0, bounds.height > 0 else { return }
        appliedSize = bounds.size
        setRegion(shownRegion, animated: false)
    }
}

extension InspectorViewController: NSSearchFieldDelegate {
    /// In the tag search field, Down moves into the tag list. Return adds the tag named exactly as typed,
    /// or creates it and adds it when no tag has that name; partial matches are picked with Down.
    /// With nothing typed, Return adds the first listed tag the selected videos don't all have.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === tagSearchField else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            guard let first = tagCapsuleFocusOrder.first else { return false }
            view.window?.makeFirstResponder(first)
            first.scrollToVisible(first.bounds.insetBy(dx: 0, dy: -8))
            return true
        case #selector(NSResponder.insertNewline(_:)):
            return addFirstListedTag()
        case #selector(NSResponder.cancelOperation(_:)):
            // Escape clears the typed name first, as in the toolbar search.
            if tagSearchField.stringValue.isEmpty == false {
                tagSearchText = ""
                tagSearchField.stringValue = ""
                renderSelection()
            } else {
                onReleaseFocus?()
            }
            return true
        default:
            return false
        }
    }

    private func addFirstListedTag() -> Bool {
        let exactMatches = tagCapsuleFocusOrder.filter { tagSearchMatchesName(of: $0.tagRecord) }
        // Tags under different parents can share a name; let the user pick which one.
        if exactMatches.count > 1, let first = exactMatches.first {
            view.window?.makeFirstResponder(first)
            first.scrollToVisible(first.bounds.insetBy(dx: 0, dy: -8))
            return true
        }
        let target = tagSearchText.isEmpty
            ? tagCapsuleFocusOrder.first { tagStates[$0.tagRecord.id] != .on }
            : exactMatches.first
        if let target {
            // Check marks still belong to the previous selection until its states load.
            guard tagStateVideoIDs == selectedVideos.map(\.id) else { return true }
            if tagStates[target.tagRecord.id] != .on {
                toggleTag(target)
            }
            if tagSearchText.isEmpty == false {
                tagSearchText = ""
                tagSearchField.stringValue = ""
                renderSelection()
            }
            return true
        }
        guard tagSearchText.isEmpty == false else { return false }
        guard tags.contains(where: tagSearchMatchesName(of:)) == false, canBeginCreatingTag else { return true }
        let name = tagSearchText
        let creation = TagCreationDraft(id: UUID().uuidString, name: name, parentID: nil)
        tagSearchText = ""
        tagSearchField.stringValue = ""
        renderSelection()
        onApplyTagDraft([creation], [creation.id: true], selectedVideos.map(\.id)) { [weak self] succeeded in
            // Give the typed name back so it can be tried again.
            guard let self, succeeded == false, self.tagSearchText.isEmpty else { return }
            self.tagSearchText = name
            self.tagSearchField.stringValue = name
            self.renderSelection()
        }
        return true
    }
}
