import SwiftUI
import PhotosUI

struct HomeView: View {
    @Environment(PurchaseStore.self) private var purchases
    @Environment(TrialStore.self) private var trial
    @Environment(DiagnosticsCenter.self) private var diagnostics
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var showDiagnostics = false
    @State private var showPro = false
    @State private var selection: PhotosPickerItem?
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var pickedFiles: [URL] = []
    /// The open single editor. Made here once per item, so a redraw of this screen never builds another model.
    @State private var editor: EditorModel?
    @State private var batch: BatchModel?
    @State private var loading = false
    @State private var importProgress: (done: Int, total: Int)?
    /// Each import gets a number. Cancel moves it on, so a late result of the old import is thrown away
    /// and never opens the editor or touches the screen state of a newer import.
    @State private var importRun = 0
    @State private var error: String?
    @State private var errorTitle = String(localized: "Couldn’t import")
    var body: some View {
        NavigationStack {
            Group {
                if widthClass == .regular {
                    // A wide screen (an unfolded foldable, a large iPhone in landscape) puts the title beside
                    // the buttons, so the buttons do not stretch across the whole width.
                    GeometryReader { geometry in
                        if let fold = EditorView.foldSplit(in: geometry) {
                            // Partly folded: nothing sits on the fold. The title takes one pane, the buttons the other.
                            FoldPanes(fold: fold, height: geometry.size.height, first: heroColumn.padding(.trailing, 16)) { _ in
                                VStack(spacing: 24) { actions }.frame(maxWidth: 420).padding(.leading, 16)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else {
                            HStack(spacing: 48) {
                                heroColumn
                                VStack(spacing: 24) { actions }.frame(maxWidth: 420)
                            }.frame(maxHeight: .infinity)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 24) {
                        Spacer()
                        hero
                        Spacer()
                        actions
                    }
                }
            }.padding(28).navigationTitle("UnderBlue")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button { showDiagnostics = true } label: { Image(systemName: "questionmark.circle").accessibilityLabel("Help") } }
                    ToolbarItem(placement: .topBarTrailing) { Button(purchases.isPro ? "Pro" : "Get Pro") { showPro = true } }
                }
                .sheet(isPresented: $showDiagnostics) { DiagnosticsView() }
                .sheet(isPresented: $showPro) { ProView() }
                .disabled(loading)
                .overlay {
                    if loading {
                        // Outside the disabled screen, so Cancel works. An iCloud file with no network can load for a long time.
                        VStack(spacing: 16) {
                            if let importProgress, importProgress.total > 1 {
                                ProgressView(String(localized: "Importing \(importProgress.done + 1) of \(importProgress.total)…"))
                            } else { ProgressView("Importing…") }
                            Button("Cancel", role: .cancel) { cancelImport() }.buttonStyle(.bordered)
                        }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .navigationDestination(item: $editor) { model in EditorView(model: model) }
                .navigationDestination(item: $batch) { model in BatchView(model: model) }
                // Clean up only when a screen is really closed. onDisappear also fires when a screen covers it
                // (a full-screen cover), which deleted the batch's files while its detail view was open.
                .onChange(of: editor) { old, new in if new == nil { old?.close() } }
                .onChange(of: batch) { old, new in if new == nil { old?.close() } }
                .task(id: photoSelection) { await importPhotos() }
                .fileImporter(isPresented: $showFileImporter, allowedContentTypes: FileImport.contentTypes,
                              allowsMultipleSelection: photoLimit > 1) { result in
                    switch result {
                    case .success(let urls): pickedFiles = urls
                    case .failure(let error): Task { await report(error) }
                    }
                }
                .task(id: pickedFiles) { await importFiles() }
                .task { await openShared() }
                #if DEBUG
                .task { openUITestFile() }
                #endif
                .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await openShared() } } }
                // A share that arrived while an editor was open waits until the person comes back here.
                .onChange(of: editor == nil && batch == nil) { _, home in if home { Task { await openShared() } } }
                .task(id: selection) {
                    guard let selection else { return }
                    let run = beginImport()
                    defer { endImport(run) }
                    do {
                        let loaded = try await SafeReadRetry().run(operation: .importing) { try await MediaImporter().load(selection) }
                        if isCurrent(run) { openEditor(loaded) } else { TemporaryFiles.remove(loaded.url) }
                    }
                    catch is CancellationError { }
                    catch { if isCurrent(run) { await report(error) } }
                    if importRun == run { self.selection = nil }
                }
                .alert(errorTitle, isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        }
    }

    private func openEditor(_ item: ImportedMedia) { editor = EditorModel(media: item, diagnostics: diagnostics.recorder) }

    private var heroColumn: some View {
        VStack(alignment: .leading, spacing: 24) { hero }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder private var hero: some View {
        Image(systemName: "water.waves").font(.system(size: 54)).foregroundStyle(.mint).accessibilityHidden(true)
        // Keeps every line: with three import buttons the Spacers shrink instead of the text.
        Text("Bring back\nthe dive.").font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
        Text("Natural color for your underwater photos and videos.").font(.title3).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Pro picks up to BatchModel.maxPhotos. Without Pro, as many as the free trial allows in one run: the welcome
    /// photos left (3 on a first install), else 1 (Jake, 4 Nov 2026). One photo still opens the single editor.
    private var photoLimit: Int { purchases.isPro ? BatchModel.maxPhotos : max(1, trial.allowance(.photo)) }

    @ViewBuilder private var actions: some View {
        let pro = purchases.isPro
        PhotosPicker(selection: $photoSelection, maxSelectionCount: photoLimit,
                     selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current) {
            Label(photoLimit > 1 ? "Select Photos" : "Select Photo", systemImage: "photo").frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.borderedProminent)
        PhotosPicker(selection: $selection, matching: .videos, preferredItemEncoding: .current) {
            Label("Select Video", systemImage: "video").frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.bordered)
        Button { showFileImporter = true } label: {
            Label("Import from Files", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.bordered)
        if !pro {
            Button { showPro = true } label: {
                Label(String(localized: "Batch correct up to \(BatchModel.maxPhotos) photos with Pro"), systemImage: "square.grid.2x2")
                    .font(.footnote)
            }.frame(maxWidth: .infinity)
        }
        Text("Your media stays on your iPhone.").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
    }

    /// One photo opens the single editor. Two or more open the batch screen.
    /// A photo that fails to import is skipped, so the rest of the selection survives.
    private func importPhotos() async {
        let items = photoSelection
        guard !items.isEmpty else { return }
        let run = beginImport()
        defer { if importRun == run { photoSelection = [] }; endImport(run) }
        var imported: [ImportedMedia] = []
        var firstFailure: Failure?
        for (index, item) in items.enumerated() {
            importProgress = (index, items.count)
            do { imported.append(try await SafeReadRetry().run(operation: .importing) { try await MediaImporter().load(item) }) }
            catch is CancellationError { imported.forEach { TemporaryFiles.remove($0.url) }; return }
            catch {
                let failure = Failure.classify(error, operation: .importing)
                await diagnostics.recorder.record(failure, operation: .importing)
                if failure.kind != .cancelled, firstFailure == nil { firstFailure = failure }
            }
            guard isCurrent(run) else { imported.forEach { TemporaryFiles.remove($0.url) }; return }
        }
        finish(imported, selected: items.count, firstFailure: firstFailure)
    }

    #if DEBUG
    /// UI tests open a file from Documents with `--ui-test-open=<name>`, as if it was picked in Files.
    /// The App Store screenshot test uses it, so the photo picker and the photo library never appear.
    private func openUITestFile() {
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--ui-test-open=") }),
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        pickedFiles = [documents.appendingPathComponent(String(argument.dropFirst("--ui-test-open=".count)))]
    }
    #endif

    /// Files can hold photos and videos together; the same rules as the Photos picker apply (`open`).
    private func importFiles() async {
        let urls = pickedFiles
        guard !urls.isEmpty else { return }
        let run = beginImport()
        defer { if importRun == run { pickedFiles = [] }; endImport(run) }
        var imported: [ImportedMedia] = []
        var firstFailure: Failure?
        for (index, url) in urls.enumerated() {
            importProgress = (index, urls.count)
            do { imported.append(try await FileImport.load(url)) }
            catch is CancellationError { imported.forEach { TemporaryFiles.remove($0.url) }; return }
            catch {
                let failure = Failure.classify(error, operation: .importing)
                await diagnostics.recorder.record(failure, operation: .importing)
                if failure.kind != .cancelled, firstFailure == nil { firstFailure = failure }
            }
            // A coordinated read in Files cannot stop part way. After Cancel it ends here, and its copy is thrown away.
            guard isCurrent(run) else { imported.forEach { TemporaryFiles.remove($0.url) }; return }
        }
        finish(imported, selected: urls.count, firstFailure: firstFailure)
    }

    /// Opens the newest share from the share extension. It waits while an editor or the batch screen is open,
    /// so a share never replaces work in progress.
    private func openShared() async {
        guard editor == nil, batch == nil, !loading else { return }
        let run = beginImport()
        defer { endImport(run) }
        guard let shared = await FileImport.takeShared() else { return }
        guard isCurrent(run) else { shared.media.forEach { TemporaryFiles.remove($0.url) }; return }
        let failure = shared.failed > 0 ? Failure.classify(UnderBlueError.unreadable, operation: .importing) : nil
        if let failure { await diagnostics.recorder.record(failure, operation: .importing) }
        finish(shared.media, selected: shared.media.count + shared.failed, firstFailure: failure)
    }

    private func beginImport() -> Int {
        importRun += 1
        loading = true
        return importRun
    }
    /// False once Cancel was pressed or the task was cancelled. Such an import must not open anything.
    private func isCurrent(_ run: Int) -> Bool { importRun == run && !Task.isCancelled }
    private func endImport(_ run: Int) {
        guard importRun == run else { return }
        loading = false; importProgress = nil
    }
    /// Frees the screen at once. A load that cannot stop goes on in the background and its result is thrown away.
    private func cancelImport() {
        importRun += 1
        loading = false; importProgress = nil
        photoSelection = []; pickedFiles = []; selection = nil
    }

    private func finish(_ imported: [ImportedMedia], selected: Int, firstFailure: Failure?) {
        let notices = open(imported)
        var lines: [String] = []
        if let firstFailure {
            lines.append(imported.isEmpty ? firstFailure.message
                : String(localized: "Couldn’t import \(selected - imported.count) of \(selected) selected."))
        }
        lines += notices
        guard !lines.isEmpty else { return }
        errorTitle = firstFailure != nil ? String(localized: "Couldn’t import") : String(localized: "Some items weren’t opened")
        error = lines.joined(separator: "\n")
    }

    /// One item opens the editor. Several photos open the batch screen, up to BatchModel.maxPhotos with Pro
    /// and one photo without it. Videos open one at a time, so other videos in a multi-item import are skipped.
    /// Returns a line for each rule that dropped something.
    private func open(_ imported: [ImportedMedia]) -> [String] {
        var photos = imported.filter { $0.kind == .photo }
        var videos = imported.filter { $0.kind == .video }
        var notices: [String] = []
        if photos.isEmpty, !videos.isEmpty { openEditor(videos.removeFirst()) }
        if !videos.isEmpty {
            videos.forEach { TemporaryFiles.remove($0.url) }
            notices.append(String(localized: "Skipped videos: \(videos.count). Videos open one at a time."))
        }
        let limit = photoLimit
        if photos.count > limit {
            photos[limit...].forEach { TemporaryFiles.remove($0.url) }
            photos = Array(photos.prefix(limit))
            notices.append(purchases.isPro ? String(localized: "Only the first \(limit) photos were opened.")
                : limit == 1 ? String(localized: "Only the first photo was opened. Pro can batch correct up to \(BatchModel.maxPhotos) photos.")
                : String(localized: "Only the first \(limit) photos were opened. Pro can batch correct up to \(BatchModel.maxPhotos) photos."))
        }
        if photos.count == 1 { openEditor(photos[0]) }
        else if photos.count > 1 { batch = BatchModel(media: photos, diagnostics: diagnostics.recorder) }
        return notices
    }

    private func report(_ error: Error) async {
        let failure = Failure.classify(error, operation: .importing)
        await diagnostics.recorder.record(failure, operation: .importing)
        guard failure.kind != .cancelled else { return }
        errorTitle = String(localized: "Couldn’t import")
        self.error = failure.message
    }
}
extension BatchModel: Hashable {
    nonisolated static func == (lhs: BatchModel, rhs: BatchModel) -> Bool { lhs.id == rhs.id }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
extension EditorModel: Hashable {
    nonisolated static func == (lhs: EditorModel, rhs: EditorModel) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
extension ImportedMedia: Hashable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
