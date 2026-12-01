import SwiftUI
import UniformTypeIdentifiers

private enum TabSwitcherSegment: Int, CaseIterable, Identifiable {
    case normal = 0
    case incognito = 1

    var id: Int { rawValue }
}

private struct TabDropDelegate: DropDelegate {
    let targetTab: BrowserTab
    @Binding var draggedTabID: UUID?
    let onReorder: (UUID, UUID) -> Void

    func performDrop(info: DropInfo) -> Bool {
        guard let sourceID = draggedTabID else { return false }
        if sourceID != targetTab.id {
            onReorder(sourceID, targetTab.id)
        }
        draggedTabID = nil
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let sourceID = draggedTabID, sourceID != targetTab.id else { return }
        onReorder(sourceID, targetTab.id)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

struct TabSwitcherView: View {
    @Environment(\.presentationMode) private var presentationMode
    @ObservedObject var viewModel: BrowserViewModel
    @ObservedObject private var snapshotStore = TabSnapshotStore.shared
    let palette: NovaPalette

    @State private var selectedSegment: TabSwitcherSegment
    @State private var isSelectingMultiple: Bool = false
    @State private var selectedTabIDs: Set<UUID> = []
    @State private var showCloseAllConfirmation: Bool = false
    @State private var draggedTabID: UUID? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 290), spacing: 16)
    ]

    init(viewModel: BrowserViewModel, palette: NovaPalette) {
        self.viewModel = viewModel
        self.palette = palette
        _selectedSegment = State(initialValue: viewModel.activeTab.isIncognito ? .incognito : .normal)
    }

    private var displayedTabs: [BrowserTab] {
        let wantIncognito = (selectedSegment == .incognito)
        return viewModel.tabs.filter { $0.isIncognito == wantIncognito }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Chrome-style segmented mode switcher
                HStack(spacing: 12) {
                    Picker("Modo de pestañas", selection: $selectedSegment) {
                        Text("Pestañas (\(viewModel.normalTabsCount))")
                            .tag(TabSwitcherSegment.normal)
                        Text("Privadas (\(viewModel.incognitoTabsCount))")
                            .tag(TabSwitcherSegment.incognito)
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(maxWidth: 340)

                    Spacer()

                    if !viewModel.recentlyClosedTabs.isEmpty && selectedSegment == .normal && !isSelectingMultiple {
                        Button {
                            viewModel.reopenLastClosedTab()
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Label("Reabrir cerrada", systemImage: "arrow.uturn.backward.circle")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .frame(minHeight: NovaMetrics.minTouchTarget)
                    }

                    if !displayedTabs.isEmpty {
                        Button(isSelectingMultiple ? "Cancelar" : "Seleccionar") {
                            isSelectingMultiple.toggle()
                            selectedTabIDs.removeAll()
                        }
                        .font(.system(size: 14, weight: .medium))
                        .frame(minHeight: NovaMetrics.minTouchTarget)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(palette.chromeBackground)

                Divider()

                if displayedTabs.isEmpty {
                    emptyStateView
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(displayedTabs) { tab in
                                tabCard(tab)
                                    .onDrop(
                                        of: [UTType.text],
                                        delegate: TabDropDelegate(
                                            targetTab: tab,
                                            draggedTabID: $draggedTabID,
                                            onReorder: { sourceID, targetID in
                                                viewModel.moveTab(sourceID, before: targetID)
                                            }
                                        )
                                    )
                            }
                        }
                        .padding(20)
                    }
                }

                if isSelectingMultiple {
                    multiSelectFooter
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = viewModel.toastMessage {
                    HStack(spacing: 12) {
                        Text(toast)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)

                        if let actionTitle = viewModel.toastActionTitle {
                            Button(actionTitle) {
                                viewModel.triggerToastAction()
                            }
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(palette.accent)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.86))
                    .clipShape(Capsule())
                    .padding(.bottom, isSelectingMultiple ? 64 : 20)
                    .transition(.opacity)
                }
            }
            .background(palette.canvasBackground)
            .navigationTitle(selectedSegment == .incognito ? "Pestañas privadas" : "Pestañas abiertas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    HStack(spacing: 12) {
                        Button {
                            viewModel.createNewTab(isIncognito: selectedSegment == .incognito)
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Label(selectedSegment == .incognito ? "Nueva privada" : "Nueva", systemImage: "plus")
                        }

                        if !displayedTabs.isEmpty && !isSelectingMultiple {
                            Button {
                                showCloseAllConfirmation = true
                            } label: {
                                Text("Cerrar todas")
                                    .foregroundColor(palette.danger)
                            }
                        }
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .confirmationDialog(
                selectedSegment == .incognito
                    ? "¿Cerrar todas las pestañas privadas?"
                    : "¿Cerrar todas las pestañas abiertas?",
                isPresented: $showCloseAllConfirmation,
                titleVisibility: .visible
            ) {
                if selectedSegment == .incognito {
                    Button("Cerrar \(viewModel.incognitoTabsCount) privadas", role: .destructive) {
                        viewModel.closeAllIncognitoTabs()
                        selectedSegment = .normal
                    }
                } else {
                    Button("Cerrar todas las pestañas", role: .destructive) {
                        viewModel.closeAllTabs()
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                Button("Cancelar", role: .cancel) {}
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: selectedSegment == .incognito ? "eye.slash.fill" : "square.on.square")
                .font(.system(size: 36))
                .foregroundColor(selectedSegment == .incognito ? palette.incognitoAccent : palette.secondaryText)

            Text(selectedSegment == .incognito ? "No hay pestañas privadas abiertas" : "No hay pestañas normales abiertas")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(palette.primaryText)

            Button {
                viewModel.createNewTab(isIncognito: selectedSegment == .incognito)
                presentationMode.wrappedValue.dismiss()
            } label: {
                Label(selectedSegment == .incognito ? "Abrir pestaña privada" : "Abrir nueva pestaña", systemImage: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(selectedSegment == .incognito ? palette.incognitoAccent : palette.accent)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: NovaMetrics.smallCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var multiSelectFooter: some View {
        HStack {
            Button(selectedTabIDs.count == displayedTabs.count ? "Deseleccionar todo" : "Seleccionar todo") {
                if selectedTabIDs.count == displayedTabs.count {
                    selectedTabIDs.removeAll()
                } else {
                    selectedTabIDs = Set(displayedTabs.map(\.id))
                }
            }
            .font(.system(size: 14, weight: .medium))
            .frame(minHeight: NovaMetrics.minTouchTarget)

            Spacer()

            Button {
                viewModel.closeTabs(selectedTabIDs)
                selectedTabIDs.removeAll()
                isSelectingMultiple = false
            } label: {
                Text("Cerrar (\(selectedTabIDs.count))")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(selectedTabIDs.isEmpty ? palette.secondaryText : palette.danger)
            }
            .disabled(selectedTabIDs.isEmpty)
            .frame(minHeight: NovaMetrics.minTouchTarget)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(palette.chromeBackground)
        .overlay(Rectangle().frame(height: 0.5).foregroundColor(palette.border), alignment: .top)
    }

    private func handleCardTap(_ tab: BrowserTab) {
        if isSelectingMultiple {
            if selectedTabIDs.contains(tab.id) {
                selectedTabIDs.remove(tab.id)
            } else {
                selectedTabIDs.insert(tab.id)
            }
        } else {
            viewModel.selectTab(tab.id)
            presentationMode.wrappedValue.dismiss()
        }
    }

    private func tabCard(_ tab: BrowserTab) -> some View {
        let isActive = tab.id == viewModel.activeTabID
        let isSelected = selectedTabIDs.contains(tab.id)
        let accentColor = tab.isIncognito ? palette.incognitoAccent : palette.accent
        let snapshot = snapshotStore.image(for: tab.id, isIncognito: tab.isIncognito)

        let closeHitSize = max(44, NovaMetrics.minTouchTarget)

        return ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 0) {
                // Card Header: reserves trailing space for the overlaid Menu + X buttons
                Button {
                    handleCardTap(tab)
                } label: {
                    HStack(spacing: 8) {
                        if isSelectingMultiple {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18))
                                .foregroundColor(isSelected ? accentColor : palette.secondaryText)
                        } else {
                            tabFavicon(for: tab, accentColor: accentColor)
                        }

                        Text(tab.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(palette.primaryText)
                            .lineLimit(1)

                        Spacer(minLength: 4)
                    }
                    .frame(minHeight: closeHitSize)
                    .padding(.leading, 10)
                    .padding(.trailing, isSelectingMultiple ? 10 : closeHitSize * 2 + 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelectingMultiple ? "Seleccionar \(tab.title)" : "Cambiar a \(tab.title)")
                .background(palette.chromeBackground)

                Divider()

                // Visual Preview (4:3 Card) with drag reordering isolated to preview area
                Button {
                    handleCardTap(tab)
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        if let snapshot = snapshot, !tab.isStartPage {
                            Image(uiImage: snapshot)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(height: 146)
                                .frame(maxWidth: .infinity)
                                .clipped()
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: tab.isIncognito ? "eye.slash.fill" : (tab.isStartPage ? "sparkles" : "globe"))
                                    .font(.system(size: 26))
                                    .foregroundColor(accentColor.opacity(0.85))
                                Text(tab.currentHost ?? "Página de inicio \(AppIdentity.displayName)")
                                    .font(.system(size: 12))
                                    .foregroundColor(palette.secondaryText)
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                            }
                            .frame(height: 146)
                            .frame(maxWidth: .infinity)
                            .background(palette.subtleFill)
                        }

                        HStack(spacing: 6) {
                            if tab.isDesktopMode {
                                Text("Escritorio")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.68))
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            Spacer()
                            if isActive {
                                Text("Activa")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(accentColor)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                        .padding(8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onDrag {
                    draggedTabID = tab.id
                    return NSItemProvider(object: tab.id.uuidString as NSString)
                }
            }
            .background(palette.elevatedSurface)
            .overlay(
                RoundedRectangle(cornerRadius: NovaMetrics.cardCornerRadius, style: .continuous)
                    .stroke((isSelected || isActive) ? accentColor : palette.border, lineWidth: (isSelected || isActive) ? 2 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: NovaMetrics.cardCornerRadius, style: .continuous))

            // Overlaid controls completely outside the card VStack and drag/tap gestures
            if !isSelectingMultiple {
                HStack(spacing: 0) {
                    Menu {
                        if let firstSameMode = displayedTabs.first, firstSameMode.id != tab.id {
                            Button {
                                viewModel.moveTab(tab.id, before: firstSameMode.id)
                            } label: {
                                Label("Mover al principio", systemImage: "arrow.up.to.line")
                            }
                        }
                        if viewModel.tabs.count > 1 {
                            Button {
                                viewModel.closeOtherTabs(keeping: tab.id)
                            } label: {
                                Label("Cerrar otras pestañas", systemImage: "xmark.square")
                            }
                        }
                        Button(role: .destructive) {
                            viewModel.closeTab(tab.id)
                        } label: {
                            Label("Cerrar pestaña", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16))
                            .foregroundColor(palette.secondaryText)
                            .frame(width: closeHitSize, height: closeHitSize)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Opciones de \(tab.title)")

                    Button {
                        viewModel.closeTab(tab.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(palette.secondaryText)
                            .frame(width: closeHitSize, height: closeHitSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cerrar \(tab.title)")
                }
                .padding(.top, 1)
                .padding(.trailing, 2)
            }
        }
    }

    @ViewBuilder
    private func tabFavicon(for tab: BrowserTab, accentColor: Color) -> some View {
        if let faviconURL = tab.faviconURL {
            AsyncImage(url: faviconURL) { phase in
                switch phase {
                case .success(let img):
                    img
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                default:
                    Image(systemName: "globe")
                        .font(.system(size: 13))
                        .foregroundColor(accentColor)
                        .frame(width: 16, height: 16)
                }
            }
        } else {
            Image(systemName: tab.isIncognito ? "eye.slash.fill" : (tab.isStartPage ? "sparkles" : "globe"))
                .font(.system(size: 13))
                .foregroundColor(accentColor)
                .frame(width: 16, height: 16)
        }
    }
}
