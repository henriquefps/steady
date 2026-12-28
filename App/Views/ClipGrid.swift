import SteadyCore
import SwiftUI

/// The clips as a native collection view, which brings the Mac's own selection: click, Shift and Cmd click, dragging
/// over several, arrow keys. Each cell also has a checkbox, for adding clips one by one without a modifier key.
struct ClipGrid: NSViewRepresentable {
    struct Cell: Equatable {
        var clip: Clip
        var mark: Library.Mark?
    }

    let cells: [Cell]
    @Binding var selection: Set<Clip.ID>
    /// False while something covers it.
    let isActive: Bool
    /// Room for the selection bar under the last row.
    let bottom: Double
    let thumbnails: Thumbnails
    let open: (Clip) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let grid = GridView()
        grid.collectionViewLayout = Self.layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.clear]
        grid.register(ClipItem.self, forItemWithIdentifier: ClipItem.id)
        grid.dataSource = context.coordinator
        grid.delegate = context.coordinator
        grid.setAccessibilityLabel(String(localized: "Clips"))
        grid.onOpen = { [weak coordinator = context.coordinator] in coordinator?.open($0) }
        grid.onToggle = { [weak coordinator = context.coordinator] in coordinator?.toggle($0) }
        let scroll = GridScroll()
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let grid = scroll.documentView as? GridView else { return }
        grid.isCovered = !isActive
        context.coordinator.update(self, grid)
        scroll.contentInsets.bottom = bottom
    }

    private static var layout: NSCollectionViewLayout {
        NSCollectionViewCompositionalLayout { _, environment in
            let margin = 20.0, gap = 16.0, width = environment.container.effectiveContentSize.width - 2 * margin
            let columns = max(2, Int((width + gap) / (210 + gap)))
            let cell = (width - gap * Double(columns - 1)) / Double(columns)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(cell), heightDimension: .fractionalHeight(1)))
            let row = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(cell * 9 / 16 + ClipCell.footer)),
                subitem: item, count: columns)
            row.interItemSpacing = .fixed(gap)
            let section = NSCollectionLayoutSection(group: row)
            section.interGroupSpacing = gap
            section.contentInsets = .init(top: 16, leading: margin, bottom: margin, trailing: margin)
            return section
        }
    }

    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        private var parent: ClipGrid
        private weak var grid: GridView?
        private var wasActive = false

        init(_ parent: ClipGrid) { self.parent = parent }

        func update(_ new: ClipGrid, _ grid: GridView) {
            let old = parent.cells
            parent = new
            self.grid = grid
            if grid.numberOfItems(inSection: 0) != new.cells.count || old.map(\.clip.id) != new.cells.map(\.clip.id) {
                let places = Dictionary(uniqueKeysWithValues: new.cells.enumerated().map { ($1.clip.id, $0) })
                grid.listChanges { old.indices.contains($0) ? places[old[$0].clip.id] : nil }
                grid.reloadData()
            } else if old != new.cells {
                for item in grid.visibleItems() { if let place = grid.indexPath(for: item)?.item { show(place, in: item) } }
            }
            let chosen = Set(new.cells.indices.filter { new.selection.contains(new.cells[$0].clip.id) }.map { IndexPath(item: $0, section: 0) })
            if grid.selectionIndexPaths != chosen { grid.selectionIndexPaths = chosen }
            if new.isActive, !wasActive {
                // Back from a clip's own screen, which may have gone on to a clip further away.
                if let only = chosen.first, chosen.count == 1 { grid.show(only) }
                grid.takeKeyboard()
            }
            wasActive = new.isActive
        }

        func open(_ place: Int) { parent.open(parent.cells[place].clip) }

        func toggle(_ place: Int) { parent.selection.formSymmetricDifference([parent.cells[place].clip.id]) }

        func collectionView(_ grid: NSCollectionView, numberOfItemsInSection section: Int) -> Int { parent.cells.count }

        func collectionView(_ grid: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            let item = grid.makeItem(withIdentifier: ClipItem.id, for: path)
            show(path.item, in: item)
            return item
        }

        func collectionView(_ grid: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { read(grid) }
        func collectionView(_ grid: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { read(grid) }

        private func read(_ grid: NSCollectionView) {
            parent.selection = Set(grid.selectionIndexPaths.map { parent.cells[$0.item].clip.id })
        }

        private func show(_ place: Int, in item: NSCollectionViewItem) {
            guard let item = item as? ClipItem, parent.cells.indices.contains(place) else { return }
            item.show(parent.cells[place], parent.thumbnails)
            item.cell.onToggle = { [weak self] in self?.toggle(place) }
            item.cell.onOpen = { [weak self] in self?.open(place) }
        }
    }
}

/// While the clip's own screen lies over the grid, a scroll on it is not the grid's: that one keeps its place.
private final class GridScroll: NSScrollView {
    private var isCovered: Bool { (documentView as? GridView)?.isCovered == true }
    override func hitTest(_ point: NSPoint) -> NSView? { isCovered ? nil : super.hitTest(point) }
    override func scrollWheel(with event: NSEvent) { if !isCovered { super.scrollWheel(with: event) } }
}

final class GridView: NSCollectionView {
    var onOpen: (Int) -> Void = { _ in }
    var onToggle: (Int) -> Void = { _ in }
    /// The clip's own screen lies over it. It is not hidden or faded out for that: once it has been, VoiceOver no longer finds the
    /// clips under the pointer.
    var isCovered = false
    private var wantsKeyboard = false
    /// Where a range starts: the last clip clicked without Shift.
    private var anchor: Int?
    /// Where the arrow keys go from: the last clip clicked or reached.
    private var lead: Int?

    /// Keeps the range's start and the arrows' place on the same clips, or on none when they are gone.
    func listChanges(_ newPlace: (Int) -> Int?) {
        anchor = anchor.flatMap(newPlace)
        lead = lead.flatMap(newPlace)
    }

    /// The clip the arrow keys go on from, brought into sight if it is not.
    func show(_ path: IndexPath) {
        (anchor, lead) = (path.item, path.item)
        guard let frame = layoutAttributesForItem(at: path)?.frame, !visibleRect.contains(frame) else { return }
        scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
    }

    override var acceptsFirstResponder: Bool { !isCovered }
    override func accessibilityChildren() -> [Any]? { isCovered ? [] : super.accessibilityChildren() }

    func takeKeyboard() {
        wantsKeyboard = window == nil
        // After what covered it has gone, and taken the keyboard with it.
        DispatchQueue.main.async { [self] in window?.makeFirstResponder(self) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsKeyboard { takeKeyboard() }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        lead = indexPathForItem(at: point)?.item
        if let path = indexPathForItem(at: point), let cell = item(at: path)?.view as? ClipCellView {
            if cell.isOnCheckbox(cell.convert(event.locationInWindow, from: nil)) {
                window?.makeFirstResponder(self)
                anchor = path.item
                return onToggle(path.item)
            }
            if event.clickCount == 2 { return onOpen(path.item) }
            // The collection view's own Shift click adds only the clip clicked, not the ones between.
            if event.modifierFlags.contains(.shift), let anchor {
                return select(Set((min(anchor, path.item)...max(anchor, path.item)).map { IndexPath(item: $0, section: 0) }))
            }
            anchor = path.item
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let items = numberOfItems(inSection: 0)
        if let step = step(for: event), items > 0 {
            // Without a selection the arrows start from the first clip in sight.
            guard let from = selectionIndexPaths.isEmpty ? nil : lead ?? selectionIndexPaths.min()?.item else {
                return move(to: indexPathsForVisibleItems().min()?.item ?? 0, extending: false)
            }
            if (0..<items).contains(from + step) { move(to: from + step, extending: event.modifierFlags.contains(.shift)) }
        } else if event.specialKey == .carriageReturn || event.specialKey == .enter, selectionIndexPaths.count == 1, let path = selectionIndexPaths.first {
            onOpen(path.item)
        } else {
            super.keyDown(with: event)
        }
    }

    /// How far an arrow key goes, in clips.
    private func step(for event: NSEvent) -> Int? {
        let row = (0..<numberOfItems(inSection: 0)).prefix { layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame.minY == layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.minY }.count
        return switch event.specialKey {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -row
        case .downArrow: row
        default: nil
        }
    }

    private func move(to item: Int, extending: Bool) {
        if !extending || anchor == nil { anchor = extending ? lead : item }
        let start = anchor ?? item
        lead = item
        select(Set((min(start, item)...max(start, item)).map { IndexPath(item: $0, section: 0) }))
        scrollToItems(at: [IndexPath(item: item, section: 0)], scrollPosition: .nearestHorizontalEdge.union(.nearestVerticalEdge))
    }

    private func select(_ paths: Set<IndexPath>) {
        selectionIndexPaths = paths
        delegate?.collectionView?(self, didSelectItemsAt: paths)
    }
}

final class ClipItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("clip")
    let cell = ClipCellView()

    override func loadView() { view = cell }
    override var isSelected: Bool { didSet { cell.state.isSelected = isSelected } }

    func show(_ content: ClipGrid.Cell, _ thumbnails: Thumbnails) { cell.show(content, thumbnails) }

    override func prepareForReuse() {
        super.prepareForReuse()
        cell.clear()
    }
}

/// One clip for the mouse, the keyboard and VoiceOver; its looks are `ClipCell`.
final class ClipCellView: NSView {
    let state = ClipCell.State()
    var onToggle: () -> Void = {}
    var onOpen: () -> Void = {}
    private var loading: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        let looks = NSHostingView(rootView: ClipCell(state: state))
        looks.sizingOptions = []
        // The ring lies outside the picture, in the space between cells.
        looks.frame = bounds.insetBy(dx: -ClipCell.ring, dy: -ClipCell.ring)
        looks.autoresizingMask = [.width, .height]
        addSubview(looks)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ content: ClipGrid.Cell, _ thumbnails: Thumbnails) {
        let isAnother = state.clip?.fingerprint != content.clip.fingerprint
        guard isAnother || state.clip != content.clip || state.mark != content.mark || state.picture == nil else { return }
        (state.clip, state.mark) = (content.clip, content.mark)
        toolTip = content.clip.name
        if isAnother { state.picture = thumbnails.ready(content.clip) }
        guard state.picture == nil else { return }
        loading?.cancel()
        loading = Task {
            let picture = await thumbnails.image(of: content.clip)
            if !Task.isCancelled { state.picture = picture }
        }
    }

    func clear() {
        loading?.cancel()
        (state.clip, state.mark, state.picture) = (nil, nil, nil)
    }

    func isOnCheckbox(_ point: NSPoint) -> Bool { NSRect(x: 0, y: ClipCell.footer - ClipCell.row, width: 30, height: ClipCell.row).contains(point) }

    /// The collection view handles the mouse.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityIdentifier() -> String { state.clip?.name ?? "" }
    override func accessibilityValue() -> Any? { state.isSelected ? 1 : 0 }
    override func accessibilityLabel() -> String? {
        guard let clip = state.clip else { return nil }
        let time = clip.duration.map { Duration.seconds($0.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)) }
        return [clip.name, time, state.markWords].compactMap(\.self).joined(separator: ", ")
    }
    override func accessibilityPerformPress() -> Bool { onToggle(); return true }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: String(localized: "Open")) { [weak self] in self?.onOpen(); return true }]
    }
}

struct ClipCell: View {
    @Observable final class State {
        var clip: Clip?
        var mark: Library.Mark?
        var picture: CGImage?
        var isSelected = false

        var markWords: String? {
            if clip?.isReadable == false { return String(localized: "Unreadable") }
            return switch mark {
            case .edited: String(localized: "Edited")
            case .exported: String(localized: "Exported")
            case nil: nil
            }
        }
    }

    /// Under the picture: a row with the checkbox, the time and the mark, and then the name.
    static let footer = row + 18
    static let row = 32.0
    /// The selection's line and the gap between it and the picture.
    static let ring = 5.0
    let state: State

    var body: some View {
        VStack(spacing: 0) {
            Thumbnail(picture: state.picture, isReadable: state.clip?.isReadable ?? true)
                .overlay {
                    if state.isSelected {
                        RoundedRectangle(cornerRadius: Theme.Radius.small + Self.ring, style: .continuous)
                            .strokeBorder(Theme.primary, lineWidth: 3)
                            .padding(-Self.ring)
                    }
                }
            HStack(spacing: 8) {
                Toggle(isOn: .constant(state.isSelected)) {}.toggleStyle(.checkbox).labelsHidden()
                    .overlay {
                        // The system's empty box is 1.25:1 on this background; its outline has to be seen.
                        if !state.isSelected { RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(Theme.mutedForeground) }
                    }
                if let duration = state.clip?.duration { Text(verbatim: duration.asClock).monospacedDigit() }
                Spacer(minLength: 0)
                if let words = state.markWords {
                    Label { Text(verbatim: words) } icon: { icon.image(14) }
                        .labelStyle(.titleAndIcon)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(state.clip?.isReadable == false ? Theme.destructive : Theme.mutedForeground)
                }
            }
            .lineLimit(1)
            .frame(height: Self.row)
            // Cameras tell clips apart by the last digits.
            Text(verbatim: state.clip?.name ?? "")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.mutedForeground)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .frame(height: Self.footer - Self.row)
        }
        .padding(Self.ring)
        .hfpsTheme()
    }

    private var icon: PhosphorIcon {
        state.clip?.isReadable == false ? .warningCircle : state.mark == .edited ? .scissors : .check
    }
}

/// A clip's picture in a 16:9 well; a portrait clip keeps its shape inside it.
struct Thumbnail: View {
    let picture: CGImage?
    var isReadable = true

    var body: some View {
        Theme.muted
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let picture {
                    Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fit)
                } else {
                    (isReadable ? PhosphorIcon.filmStrip : .videoCameraSlash).image(24).foregroundStyle(Theme.mutedForeground)
                }
            }
            .clipShape(.rect(cornerRadius: Theme.Radius.small, style: .continuous))
    }
}
