import AppKit
import SwiftUI

// MARK: - Model

final class SwitcherModel: ObservableObject {
    @Published var items: [SwitcherItem] = []
    @Published var selection = 0
    @Published var style: SwitcherStyle = .grid
    @Published var thumbnails = true
    @Published var listPreview = true
    @Published var selectionLook: SwitcherSelectionLook = .ring
    @Published var images: [String: NSImage] = [:]
    @Published var columns = 4
    @Published var cell = CGSize(width: 220, height: 138)
    @Published var maxHeight: CGFloat = 600
    /// List rows: with search, the panel size doesn't change while typing.
    @Published var listRows = 1
    /// Strip and Fan: visible width; Stage: size of the large window.
    @Published var stripWidth: CGFloat = 900
    @Published var stage = CGSize(width: 640, height: 400)
    /// "The dock" style: dock side and arrow position (along the panel), nil without an icon.
    @Published var dockEdge: DockEdge = .bottom
    @Published var pointer: CGFloat?
    /// Text typed in the list.
    @Published var query = ""
    /// Opening animation: starts false and becomes true with animation.
    @Published var shown = true
    @Published var opening: SwitcherOpening = .appear
    /// Changes on each panel opening, to scroll to the selection.
    @Published var reveal = 0
    /// Hovering only selects after the mouse moves with the window switcher open.
    var hoverEnabled = false
    /// Where the selected window's image is, in panel coordinates (origin at the top).
    var selectedFrame: CGRect?

    var onChoose: (Int) -> Void = { _ in }

    var searchable: Bool { style == .list }

    /// Safe item for the views: with search, the list shrinks before the old rows disappear.
    func item(_ index: Int) -> SwitcherItem {
        items.indices.contains(index) ? items[index] : .placeholder
    }

    func hover(_ index: Int) {
        guard hoverEnabled, index != selection else { return }
        selection = index
    }
}

private struct SelectedFrameKey: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

private extension View {
    /// Keeps the frame of the selected window's image (to fly to the window on choosing).
    func reportFrame(_ active: Bool) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: SelectedFrameKey.self, value: active ? geo.frame(in: .global) : nil)
        })
    }
}

// MARK: - Root

struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        content
            .dockThemed()
            .scaleEffect(model.shown ? 1 : (model.opening == .appear ? 0.92 : (model.opening == .focus ? 1.04 : 1)))
            .blur(radius: model.shown || model.opening != .focus ? 0 : 14)
            .opacity(model.shown ? 1 : 0)
            .onPreferenceChange(SelectedFrameKey.self) { model.selectedFrame = $0 }
            .fixedSize()
    }

    @ViewBuilder private var content: some View {
        if model.items.isEmpty && !model.searchable {
            Text("No open windows")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 40)
                .padding(.vertical, 28)
                .background(DockGlass(cornerRadius: 22))
        } else {
            switch model.style {
            case .grid: SwitcherGridView(model: model).background(DockGlass(cornerRadius: 22))
            case .list: SwitcherListView(model: model).background(DockGlass(cornerRadius: 22))
            case .strip: SwitcherStripView(model: model).background(DockGlass(cornerRadius: 26))
            case .stage: SwitcherStageView(model: model).background(DockGlass(cornerRadius: 26))
            case .fan: SwitcherFanView(model: model)
            case .dock: SwitcherDockView(model: model)
            }
        }
    }
}

// MARK: - Common pieces

/// Window image, or the app icon when there is no image.
struct SwitcherThumb: View {
    let item: SwitcherItem
    let image: NSImage?
    let size: CGSize
    var radius: CGFloat = 6

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            } else {
                Image(nsImage: item.icon)
                    .resizable()
                    .frame(width: min(size.height * 0.6, 128), height: min(size.height * 0.6, 128))
            }
        }
        .frame(width: size.width, height: size.height)
        .opacity(item.isHidden || item.isMinimized ? 0.6 : 1)
    }
}

/// App icon, title and tags of the selected window (Strip, Stage, Fan).
struct SwitcherCaption: View {
    let item: SwitcherItem?
    var width: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            if let item {
                Image(nsImage: item.icon).resizable().frame(width: 22, height: 22)
                Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(detail(item)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .layoutPriority(-1)
            }
        }
        .frame(maxWidth: width)
        .frame(height: 24)
    }

    private func detail(_ item: SwitcherItem) -> String {
        var parts: [String] = []
        if item.title != item.appName { parts.append(item.appName) }
        if item.window == nil { parts.append(String(localized: "no windows")) }
        if item.isMinimized { parts.append(String(localized: "minimized")) }
        if item.isHidden { parts.append(String(localized: "hidden app")) }
        if let label = item.window?.spaceLabel { parts.append(label) }
        return parts.joined(separator: " · ")
    }
}

/// Selection in Grid and The dock, according to the "Selection" setting.
private struct SelectionLook: ViewModifier {
    let look: SwitcherSelectionLook
    let selected: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        switch look {
        case .ring:
            content
                .background(shape.fill(selected ? Color.dockAccent.opacity(0.28) : Color.clear))
                .overlay(shape.strokeBorder(selected ? Color.dockAccent.opacity(0.9) : Color.clear, lineWidth: 2))
        case .magnify:
            content
                .background(shape.fill(selected ? Color.primary.opacity(0.12) : Color.clear))
                .scaleEffect(selected ? 1.08 : 1)
                .zIndex(selected ? 1 : 0)
                .animation(.spring(response: 0.25, dampingFraction: 0.75), value: selected)
        case .glow:
            content
                .background(shape.fill(selected ? Color.dockAccent.opacity(0.18) : Color.clear))
                .overlay(shape.strokeBorder(selected ? Color.dockAccent.opacity(0.55) : Color.clear, lineWidth: 1))
                .shadow(color: selected ? Color.dockAccent.opacity(0.85) : .clear, radius: selected ? 14 : 0)
                .animation(.easeOut(duration: 0.18), value: selected)
        }
    }
}

struct SwitcherGridCell: View {
    @ObservedObject var model: SwitcherModel
    let index: Int

    var body: some View {
        let item = model.item(index)
        let selected = index == model.selection
        VStack(spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                SwitcherThumb(item: item, image: model.thumbnails ? model.images[item.id] : nil, size: model.cell)
                    .reportFrame(selected)
                if model.thumbnails, model.images[item.id] != nil {
                    Image(nsImage: item.icon)
                        .resizable()
                        .frame(width: 34, height: 34)
                        .offset(x: -4, y: 6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let label = item.window?.spaceLabel { SpaceBadge(label: label).padding(4) }
            }
            HStack(spacing: 4) {
                if item.isMinimized { Image(systemName: "minus.circle").font(.system(size: 10)) }
                if item.isHidden { Image(systemName: "eye.slash").font(.system(size: 10)) }
                Text(item.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: model.cell.width - 8)
            .foregroundStyle(.primary)
        }
        .padding(8)
        .modifier(SelectionLook(look: model.selectionLook, selected: selected))
        .contentShape(Rectangle())
        .onHover { if $0 { model.hover(index) } }
        .onTapGesture { model.onChoose(index) }
    }
}

// MARK: - Grid

struct SwitcherGridView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        let rows = stride(from: 0, to: model.items.count, by: model.columns).map { start in
            Array(start..<min(start + model.columns, model.items.count))
        }
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows, id: \.first) { row in
                        HStack(spacing: 10) {
                            ForEach(row, id: \.self) { index in
                                SwitcherGridCell(model: model, index: index).id(index)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .frame(height: min(height(rows: rows.count), model.maxHeight))
            .onChange(of: model.selection) { _, new in proxy.scrollTo(new) }
            .onChange(of: model.reveal) { _, _ in proxy.scrollTo(model.selection, anchor: .center) }
        }
    }

    private func height(rows: Int) -> CGFloat {
        CGFloat(rows) * (model.cell.height + 36) + CGFloat(max(rows - 1, 0)) * 10 + 32
    }
}

// MARK: - List (with search)

struct SwitcherListView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        let listHeight = min(CGFloat(model.listRows) * 46 + 20, model.maxHeight)
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    if model.query.isEmpty {
                        Text("Type to filter").foregroundStyle(.tertiary)
                    } else {
                        Text(model.query).foregroundStyle(.primary)
                        Rectangle().fill(Color.dockAccent).frame(width: 2, height: 16)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 14))
                .padding(.horizontal, 20)
                .frame(height: 40)
                Divider().padding(.horizontal, 12)
                if model.items.isEmpty {
                    // Without search, the list only comes out empty when there is no window (front app shortcut).
                    Text(model.query.isEmpty ? "No open windows" : "No window with that name.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 420, height: listHeight)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 2) {
                                ForEach(model.items.indices, id: \.self) { index in
                                    SwitcherListRow(model: model, index: index).id(index)
                                }
                            }
                            .padding(10)
                        }
                        .frame(width: 420, height: listHeight, alignment: .top)
                        .onChange(of: model.selection) { _, new in proxy.scrollTo(new) }
                        .onChange(of: model.reveal) { _, _ in proxy.scrollTo(model.selection, anchor: .center) }
                    }
                }
            }
            if model.thumbnails, model.listPreview {
                Group {
                    if model.items.indices.contains(model.selection) {
                        let item = model.items[model.selection]
                        SwitcherThumb(item: item, image: model.images[item.id], size: CGSize(width: 340, height: 230))
                            .reportFrame(true)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 340, height: 230)
                .padding(16)
            }
        }
    }
}

struct SwitcherListRow: View {
    @ObservedObject var model: SwitcherModel
    let index: Int

    var body: some View {
        let item = model.item(index)
        let selected = index == model.selection
        HStack(spacing: 10) {
            Image(nsImage: item.icon).resizable().frame(width: 30, height: 30)
                .reportFrame(selected && !(model.thumbnails && model.listPreview))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(detail(item)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if index < 9 {
                Text("\(index + 1)").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.dockAccent.opacity(0.35) : Color.clear)
        )
        .opacity(item.isHidden || item.isMinimized ? 0.75 : 1)
        .contentShape(Rectangle())
        .onHover { if $0 { model.hover(index) } }
        .onTapGesture { model.onChoose(index) }
    }

    private func detail(_ item: SwitcherItem) -> String {
        var parts = [item.appName]
        if item.window == nil { parts.append(String(localized: "no windows")) }
        if item.isMinimized { parts.append(String(localized: "minimized")) }
        if item.isHidden { parts.append(String(localized: "hidden app")) }
        if let label = item.window?.spaceLabel { parts.append(label) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Strip

/// A row that slides to keep the chosen window in the middle, larger than the others.
struct SwitcherStripView: View {
    @ObservedObject var model: SwitcherModel
    private let spacing: CGFloat = 22
    private let grow: CGFloat = 1.3

    var body: some View {
        let cell = model.cell
        let width = model.stripWidth
        let selection = model.selection
        let center = CGFloat(selection) * (cell.width + spacing) + cell.width / 2
        VStack(spacing: 14) {
            HStack(spacing: spacing) {
                ForEach(model.items.indices, id: \.self) { index in
                    let distance = abs(index - selection)
                    let item = model.item(index)
                    SwitcherThumb(item: item, image: model.thumbnails ? model.images[item.id] : nil, size: cell, radius: 8)
                        .reportFrame(index == selection)
                        .overlay(alignment: .bottomLeading) {
                            if model.thumbnails, model.images[item.id] != nil {
                                Image(nsImage: item.icon).resizable().frame(width: 30, height: 30).offset(x: -6, y: 8)
                            }
                        }
                        .scaleEffect(index == selection ? grow : 0.9)
                        .opacity(distance > 6 ? 0 : 1 - Double(distance) * 0.1)
                        .zIndex(index == selection ? 1 : 0)
                        .contentShape(Rectangle())
                        .onHover { if $0 { model.hover(index) } }
                        .onTapGesture { model.onChoose(index) }
                }
            }
            .fixedSize()
            .frame(width: width, height: cell.height * grow + 12, alignment: .leading)
            .offset(x: width / 2 - center)
            .animation(.spring(response: 0.32, dampingFraction: 0.84), value: selection)
            .clipped()
            SwitcherCaption(item: model.items.indices.contains(selection) ? model.items[selection] : nil, width: width - 40)
        }
        .padding(.vertical, 20)
        .frame(width: width)
    }
}

// MARK: - Stage

/// The chosen window at large size; the apps in a row below.
struct SwitcherStageView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        let selection = model.selection
        let item = model.items.indices.contains(selection) ? model.items[selection] : nil
        VStack(spacing: 14) {
            ZStack {
                if let item {
                    SwitcherThumb(item: item, image: model.thumbnails ? model.images[item.id] : nil, size: model.stage, radius: 10)
                        .reportFrame(true)
                        .id(item.id)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .frame(width: model.stage.width, height: model.stage.height)
            .animation(.easeOut(duration: 0.16), value: selection)
            SwitcherCaption(item: item, width: model.stage.width)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.items.indices, id: \.self) { index in
                            tile(index).id(index)
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(minWidth: model.stage.width)
                }
                .frame(width: model.stage.width, height: 64)
                .onChange(of: model.selection) { _, new in withAnimation { proxy.scrollTo(new, anchor: .center) } }
                .onChange(of: model.reveal) { _, _ in proxy.scrollTo(model.selection, anchor: .center) }
            }
        }
        .padding(22)
    }

    private func tile(_ index: Int) -> some View {
        let item = model.item(index)
        let selected = index == model.selection
        return Image(nsImage: item.icon)
            .resizable()
            .frame(width: 44, height: 44)
            .opacity(item.isHidden || item.isMinimized ? 0.6 : 1)
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Color.dockAccent.opacity(0.35) : Color.clear)
            )
            .overlay(alignment: .bottom) {
                if item.isMinimized || item.window?.isOnOtherSpace == true {
                    Circle().fill(Color.secondary).frame(width: 4, height: 4).offset(y: 3)
                }
            }
            .contentShape(Rectangle())
            .onHover { if $0 { model.hover(index) } }
            .onTapGesture { model.onChoose(index) }
            .help(item.title)
    }
}

// MARK: - Fan

/// Cards spread in a fan around the chosen one, which sits in front and a little higher.
struct SwitcherFanView: View {
    @ObservedObject var model: SwitcherModel
    static let reach = 5

    var body: some View {
        let cell = model.cell
        let selection = model.selection
        let step: Double = model.items.count <= 4 ? 12 : 9
        let visible = model.items.indices.filter { abs($0 - selection) <= Self.reach }
        VStack(spacing: 4) {
            ZStack {
                ForEach(visible, id: \.self) { index in
                    let offset = index - selection
                    let item = model.item(index)
                    card(item, selected: offset == 0)
                        .reportFrame(offset == 0)
                        .scaleEffect(offset == 0 ? 1.08 : 1)
                        .offset(y: offset == 0 ? -22 : 0)
                        .rotationEffect(.degrees(Double(offset) * step), anchor: UnitPoint(x: 0.5, y: 3.2))
                        .zIndex(Double(100 - abs(offset) * 2 + (offset < 0 ? 1 : 0)))
                        .contentShape(Rectangle())
                        .onTapGesture { model.onChoose(index) }
                        .onHover { if $0 { model.hover(index) } }
                        .transition(.opacity)
                }
            }
            .padding(.top, 34)
            .frame(width: model.stripWidth, height: cell.height * 2.75, alignment: .top)
            .animation(.spring(response: 0.34, dampingFraction: 0.8), value: selection)
            SwitcherCaption(item: model.items.indices.contains(selection) ? model.items[selection] : nil, width: min(model.stripWidth, 560))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(DockGlass(cornerRadius: 14))
        }
        .padding(.bottom, 8)
    }

    private func card(_ item: SwitcherItem, selected: Bool) -> some View {
        let cell = model.cell
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            shape.fill(.regularMaterial)
            if model.thumbnails, let image = model.images[item.id] {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: cell.width, height: cell.height).clipped()
                    .opacity(item.isHidden || item.isMinimized ? 0.6 : 1)
                Image(nsImage: item.icon).resizable().frame(width: 30, height: 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(6)
            } else {
                Image(nsImage: item.icon).resizable().frame(width: cell.height * 0.5, height: cell.height * 0.5)
            }
        }
        .frame(width: cell.width, height: cell.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(selected ? Color.dockAccent : Color.white.opacity(0.25), lineWidth: selected ? 2.5 : 0.5))
        .shadow(color: .black.opacity(selected ? 0.45 : 0.3), radius: selected ? 14 : 6, y: 4)
    }
}

// MARK: - The dock

/// Comes out above the dock: the windows in a row (or column, with a side dock) and an arrow that
/// points to the app icon of the chosen window.
struct SwitcherDockView: View {
    @ObservedObject var model: SwitcherModel
    static let arrow: CGFloat = 12

    var body: some View {
        let vertical = model.dockEdge.isVertical
        let stack = ScrollViewReader { proxy in
            ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) {
                Group {
                    if vertical {
                        VStack(spacing: 6) { cells }
                    } else {
                        HStack(spacing: 6) { cells }
                    }
                }
                .padding(12)
            }
            .frame(width: vertical ? model.cell.width + 16 + 24 : model.stripWidth,
                   height: vertical ? model.stripWidth : model.cell.height + 62)
            .onChange(of: model.selection) { _, new in withAnimation { proxy.scrollTo(new) } }
            .onChange(of: model.reveal) { _, _ in proxy.scrollTo(model.selection, anchor: .center) }
        }
        .background(DockGlass(cornerRadius: 20))

        switch model.dockEdge {
        case .bottom:
            VStack(spacing: 0) { stack; pointerBar }
        case .left:
            HStack(spacing: 0) { pointerBar; stack }
        case .right:
            HStack(spacing: 0) { stack; pointerBar }
        }
    }

    @ViewBuilder private var cells: some View {
        ForEach(model.items.indices, id: \.self) { index in
            SwitcherGridCell(model: model, index: index).id(index)
        }
    }

    /// Arrow strip: always takes the same space; the arrow moves along it.
    private var pointerBar: some View {
        let vertical = model.dockEdge.isVertical
        return GeometryReader { geo in
            if let pointer = model.pointer {
                let along = vertical ? geo.size.height : geo.size.width
                let position = min(max(pointer, 26), along - 26)
                Arrow(edge: model.dockEdge)
                    .fill(Color.dockAccent.opacity(0.9))
                    .frame(width: vertical ? Self.arrow : Self.arrow * 2, height: vertical ? Self.arrow * 2 : Self.arrow)
                    .position(x: vertical ? Self.arrow / 2 : position, y: vertical ? position : Self.arrow / 2)
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: pointer)
            }
        }
        .frame(width: vertical ? Self.arrow : nil, height: vertical ? nil : Self.arrow)
    }

    /// Triangle that points to the dock.
    struct Arrow: Shape {
        let edge: DockEdge
        func path(in r: CGRect) -> Path {
            var p = Path()
            switch edge {
            case .bottom:
                p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            case .left:
                p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            case .right:
                p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            }
            p.closeSubpath()
            return p
        }
    }
}

// MARK: - Panel

final class SwitcherHostingView: NSHostingView<SwitcherView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
