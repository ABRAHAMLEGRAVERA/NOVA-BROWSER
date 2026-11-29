import SwiftUI

/// Chrome-style tab overview: a grid of page cards (thumbnail, favicon, title, close button).
/// Light on purpose for the A8X: no blur/material effects, no continuous animations, bounded thumbnails.
struct TabSwitcherView: View {
    @Environment(\.presentationMode) private var presentationMode
    @ObservedObject var viewModel: BrowserViewModel
    @ObservedObject private var snapshots = TabSnapshotStore.shared
    let palette: NovaPalette

    @State private var showPrivate = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var draggingTabID: UUID?
    @State private var confirmCloseAll = false

    private let columns = [
        GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 14)
    ]

    private var visibleTabs: [BrowserTab] {
        viewModel.tabs.filter { $0.isIncognito == showPrivate }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                modePicker
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                ScrollView {
                    if visibleTabs.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(visibleTabs) { tab in
                                tabCard(tab)
                                    .onDrag {
                                        draggingTabID = tab.id
                                        return NSItemProvider(object: tab.id.uuidString as NSString)
                                    }
                                    .onDrop(of: ["public.text"], delegate: TabDropDelegate(
                                        targetID: tab.id,
                                        draggingID: $draggingTabID,
                                        move: { dragged, target in
                                            withAnimation(.easeInOut(duration: 0.15)) {
                                                viewModel.moveTab(dragged, before: target)
                                            }
                                        }
                                    ))
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    }
                }

                if isSelecting {
                    selectionBar
                }
            }
            .background(palette.canvasBackground)
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    Button {
                        viewModel.createNewTab(isIncognito: showPrivate)
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(showPrivate ? "Nueva pestaña privada" : "Nueva pestaña")

                    if !viewModel.recentlyClosedTabs.isEmpty && !showPrivate {
                        Button {
                            viewModel.reopenLastClosedTab()
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("Reabrir última pestaña cerrada")
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if visibleTabs.count > 1 || isSelecting {
                        Button(isSelecting ? "Cancelar" : "Seleccionar") {
                            isSelecting.toggle()
                            selectedIDs.removeAll()
                        }
                        .font(.system(size: 15, weight: .medium))
                    }
                    if !isSelecting && !visibleTabs.isEmpty {
                        Button("Cerrar todas") { confirmCloseAll = true }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.red)
                    }
                    Button("Listo") {
                        presentationMode.wrappedValue.dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
            .confirmationDialog(
                showPrivate ? "¿Cerrar todas las pestañas privadas?" : "¿Cerrar todas las pestañas?",
                isPresented: $confirmCloseAll,
                titleVisibility: .visible
            ) {
                Button("Cerrar todas", role: .destructive) {
                    if showPrivate {
                        viewModel.closeAllIncognitoTabs()
                    } else {
                        viewModel.closeAllTabs()
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                Button("Cancelar", role: .cancel) {}
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear {
            showPrivate = viewModel.activeTab.isIncognito
        }
    }

    // MARK: - Pieces

    private var titleText: String {
        let count = visibleTabs.count
        return count == 1 ? "1 pestaña" : "\(count) pestañas"
    }

    private var modePicker: some View {
        Picker("", selection: $showPrivate) {
            Text("Pestañas (\(viewModel.normalTabsCount))").tag(false)
            Text("Privadas (\(viewModel.incognitoTabsCount))").tag(true)
        }
        .pickerStyle(SegmentedPickerStyle())
        .onChange(of: showPrivate) { _ in
            isSelecting = false
            selectedIDs.removeAll()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: showPrivate ? "eye.slash" : "square.on.square")
                .font(.system(size: 34))
                .foregroundColor(palette.secondaryText)
            Text(showPrivate ? "No hay pestañas privadas" : "No hay pestañas abiertas")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(palette.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var selectionBar: some View {
        HStack {
            Text(selectedIDs.isEmpty ? "Toca las pestañas para elegirlas" : "\(selectedIDs.count) seleccionadas")
                .font(.system(size: 14))
                .foregroundColor(palette.secondaryText)
            Spacer()
            Button {
                let ids = selectedIDs
                selectedIDs.removeAll()
                isSelecting = false
                for id in ids { viewModel.closeTab(id) }
            } label: {
                Text("Cerrar seleccionadas")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .foregroundColor(.white)
                    .background(selectedIDs.isEmpty ? Color.gray : Color.red)
                    .clipShape(Capsule())
            }
            .disabled(selectedIDs.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(palette.chromeBackground)
        .overlay(Rectangle().fill(palette.border).frame(height: 0.5), alignment: .top)
    }

    private func tabCard(_ tab: BrowserTab) -> some View {
        let isActive = tab.id == viewModel.activeTabID
        let isChosen = selectedIDs.contains(tab.id)
        let accent = tab.isIncognito ? palette.incognitoAccent : palette.accent

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                favicon(for: tab)
                    .frame(width: 18, height: 18)

                Text(tab.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.primaryText)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isSelecting {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundColor(isChosen ? accent : palette.secondaryText)
                } else {
                    Button {
                        viewModel.closeTab(tab.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(palette.secondaryText)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cerrar \(tab.title)")
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(height: 38)

            thumbnail(for: tab)
                .frame(maxWidth: .infinity)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .clipped()
        }
        .background(palette.elevatedSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    (isActive || isChosen) ? accent : palette.border,
                    lineWidth: (isActive || isChosen) ? 2.5 : 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .opacity(draggingTabID == tab.id ? 0.55 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            if isSelecting {
                if isChosen { selectedIDs.remove(tab.id) } else { selectedIDs.insert(tab.id) }
            } else {
                viewModel.selectTab(tab.id)
                presentationMode.wrappedValue.dismiss()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tab.title + (isActive ? ", pestaña activa" : ""))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private func thumbnail(for tab: BrowserTab) -> some View {
        // Reading `revision` makes the card refresh when a new thumbnail is captured.
        let _ = snapshots.revision
        if let image = snapshots.image(for: tab.id, isIncognito: tab.isIncognito) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            ZStack {
                palette.canvasBackground
                VStack(spacing: 6) {
                    Image(systemName: tab.isIncognito ? "eye.slash.fill" : (tab.isStartPage ? "sparkles" : "globe"))
                        .font(.system(size: 26))
                        .foregroundColor(tab.isIncognito ? palette.incognitoAccent : palette.accent)
                    Text(tab.isStartPage ? "Página de inicio" : (tab.currentHost ?? ""))
                        .font(.system(size: 11))
                        .foregroundColor(palette.secondaryText)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func favicon(for tab: BrowserTab) -> some View {
        if tab.isIncognito {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 12))
                .foregroundColor(palette.incognitoAccent)
        } else if tab.isStartPage {
            Image(systemName: "sparkles")
                .font(.system(size: 12))
                .foregroundColor(palette.accent)
        } else if let host = tab.currentHost, let url = URL(string: "https://\(host)/favicon.ico") {
            // Fetched from the visited site itself (no third-party favicon service), cached by URLCache.
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 12))
                        .foregroundColor(palette.accent)
                }
            }
        } else {
            Image(systemName: "globe")
                .font(.system(size: 12))
                .foregroundColor(palette.accent)
        }
    }
}

/// Live reordering: hovering a dragged card over another one swaps their positions.
private struct TabDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    let move: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingID, dragged != targetID else { return }
        move(dragged, targetID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}
