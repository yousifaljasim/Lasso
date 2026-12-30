import QuickLook
import SwiftUI

struct FilesView: View {
    @Environment(FileCleaner.self) private var cleaner
    @State private var choosing = false
    var body: some View {
        NavigationStack {
            ScrollView {
                TitleHeader(title: "Files", detail: "Big, old and duplicate files in the folders you pick")
                VStack(alignment: .leading, spacing: 14) {
                    if cleaner.isLoading {
                        HStack(spacing: 10) { ProgressView(); Text("Checking your folders") }.font(.subheadline).foregroundStyle(Theme.quiet)
                    }
                    if cleaner.folders.isEmpty, !cleaner.isLoading { intro } else { content }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .headerPage()
            .groundStyle()
            .toolbar(.hidden, for: .navigationBar)
            .ropeTabs()
            .navigationTitle("Files")
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): cleaner.add(url)
                case .failure(let error): cleaner.problem = error.localizedDescription
                }
            }
        }
    }

    private var intro: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.fill.badge.plus").font(.system(size: 44, weight: .bold)).foregroundStyle(Theme.accent).padding(.top, 10)
            Text("Which folder is a mess?").font(Theme.display(.title2))
            Text("iPhone only lets apps see folders you pick. Downloads is a good place to start.").font(.subheadline).foregroundStyle(Theme.quiet)
            Button("Choose a folder") { choosing = true }.buttonStyle(BigButton()).padding(.top, 4)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity).cardStyle()
    }

    @ViewBuilder private var content: some View {
        let copies = cleaner.duplicates.flatMap { $0.dropFirst() }
        HStack(spacing: 0) {
            tile("Duplicates", "doc.on.doc.fill", copies) { FileCopiesView() }
            tile("Biggest", "arrow.up.left.and.arrow.down.right", cleaner.biggest) { FileList(title: "Biggest files", isOld: false) }
            tile("Old", "clock.fill", cleaner.old) { FileList(title: "Old files", isOld: true) }
        }
        .background(alignment: .top) { ThreeLoops().rope(11).frame(height: ThreeLoops.height) }
        if !cleaner.lastMoves.isEmpty {
            HStack {
                Label("Moved \(cleaner.lastMoves.count.of("file")) into folders", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Move back") { Task { await cleaner.undoSort() } }.font(.subheadline.bold()).tint(Theme.accent).frame(minHeight: 44)
            }
            .cardStyle(padding: 14)
        }
        Text("Your folders").font(Theme.display(.title2)).padding(.top, 6)
        ForEach(cleaner.folders) { folder in
            let inside = cleaner.files.filter { $0.folder == folder.id }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.name).font(Theme.display(.title3))
                        Text("\(inside.count.of("file")), \(inside.reduce(0) { $0 + $1.bytes }.asSize)").font(.subheadline).foregroundStyle(Theme.quiet)
                    }
                    Spacer()
                    Menu {
                        Button("Stop looking at this folder", systemImage: "minus.circle") { cleaner.remove(folder) }
                    } label: {
                        RoundIcon(name: "ellipsis")
                    }
                    .accessibilityLabel("Options for \(folder.name)")
                }
                NavigationLink { SortFilesView(folder: folder) } label: { Label("Sort into folders", systemImage: "tray.2.fill") }.buttonStyle(BigButton(kind: .soft))
            }
            .cardStyle(padding: 14)
        }
        Button { choosing = true } label: { Label("Add a folder", systemImage: "plus") }.buttonStyle(BigButton())
        if cleaner.notHere > 0 {
            Text(cleaner.notHere == 1 ? "1 file is only in iCloud, so it wasn't checked for duplicates." : "\(cleaner.notHere.formatted()) files are only in iCloud, so they weren't checked for duplicates.").font(.footnote).foregroundStyle(Theme.quiet)
        }
    }

    private func tile(_ title: String, _ icon: String, _ items: [FileItem], @ViewBuilder to view: @escaping () -> some View) -> some View {
        NavigationLink(destination: view) {
            VStack(spacing: 2) {
                Text(items.count.formatted()).font(.system(size: 38, weight: .black)).tracking(-1).minimumScaleFactor(0.5).lineLimit(1)
                    .foregroundStyle(items.isEmpty ? Theme.ink : Theme.onSun).padding(.horizontal, 16)
                    .frame(maxWidth: .infinity).frame(height: ThreeLoops.height)
                    .background { Pebble(seed: title.count).fill(items.isEmpty ? Theme.card : Theme.sun).padding(18) }
                Label(title, systemImage: icon).labelStyle(.titleOnly).font(Theme.display(.headline)).lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 4).padding(.top, 6)
                Text(items.isEmpty ? "None" : items.reduce(0) { $0 + $1.bytes }.asSize).font(.footnote.weight(.semibold)).foregroundStyle(Theme.quiet)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(items.isEmpty && title != "Old")
    }
}

struct FileRow: View {
    let file: FileItem
    var badge: String?
    @Binding var ticked: Set<String>
    @Binding var preview: URL?

    var body: some View {
        let isOn = ticked.contains(file.id)
        HStack(spacing: 12) {
            Button { preview = file.url } label: {
                HStack(spacing: 12) {
                    Image(systemName: file.kind.icon).font(.headline).foregroundStyle(Theme.accent).frame(width: 42, height: 42)
                        .background(Theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).font(.system(.subheadline, weight: .heavy)).lineLimit(2)
                        Text([badge, file.bytes.asSize, file.changed.formatted(date: .abbreviated, time: .omitted), file.url.deletingLastPathComponent().lastPathComponent].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Theme.quiet).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint("Opens it")
            Button { if ticked.remove(file.id) == nil { ticked.insert(file.id) } } label: {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(isOn ? Theme.brand : Theme.quiet).frame(width: 44, height: 44)
            }
            .accessibilityLabel(isOn ? "Untick \(file.name)" : "Tick \(file.name)")
        }
    }
}

struct FileList: View {
    let title: String
    let isOld: Bool
    @Environment(FileCleaner.self) private var cleaner
    @State private var ticked: Set<String> = []
    @State private var preview: URL?

    var body: some View {
        @Bindable var cleaner = cleaner
        let files = isOld ? cleaner.old : cleaner.biggest
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if isOld { Pills(options: [(6, "6 months"), (12, "1 year"), (24, "2 years")], selection: $cleaner.oldAfter) }
                if files.isEmpty { ContentUnavailableView("Nothing here", systemImage: "checkmark.circle") } else {
                    TickHeader(hint: isOld ? "Not changed since then. Tap one to open it." : "Tap one to open it.", ids: files.map(\.id), ticks: Ticks($ticked))
                }
                ForEach(files) { FileRow(file: $0, ticked: $ticked, preview: $preview).cardStyle(padding: 10) }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($preview)
        .safeAreaInset(edge: .bottom) { FileDeleteBar(files: files.filter { ticked.contains($0.id) }) }
    }
}

struct FileCopiesView: View {
    @Environment(FileCleaner.self) private var cleaner
    @State private var ticked: Set<String> = []
    @State private var preview: URL?

    var body: some View {
        let sets = cleaner.duplicates
        let whole = sets.count { $0.allSatisfy { ticked.contains($0.id) } }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if sets.isEmpty { ContentUnavailableView("No duplicates", systemImage: "checkmark.circle") } else {
                    TickHeader(hint: "Exactly the same inside. Tick all leaves one of each.", ids: sets.flatMap { $0.dropFirst().map(\.id) }, ticks: Ticks($ticked))
                }
                ForEach(sets, id: \.first!.id) { set in
                    VStack(spacing: 8) {
                        ForEach(set) { FileRow(file: $0, badge: $0 == set[0] ? "Keep" : nil, ticked: $ticked, preview: $preview) }
                    }
                    .cardStyle(padding: 10)
                }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle("Duplicates").navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($preview)
        .safeAreaInset(edge: .bottom) {
            FileDeleteBar(files: sets.flatMap { $0 }.filter { ticked.contains($0.id) }, warning: whole == 0 ? nil : "You've ticked every copy of \(whole == 1 ? "one file" : "\(whole) files"), so none would be left. ")
        }
    }
}

struct FileDeleteBar: View {
    let files: [FileItem]
    var warning: String?
    @Environment(FileCleaner.self) private var cleaner
    @State private var confirm = false
    @State private var isBusy = false

    var body: some View {
        if !files.isEmpty {
            Button { confirm = true } label: { Label("Delete \(files.count.formatted()) · \(files.reduce(0) { $0 + $1.bytes }.asSize)", systemImage: "trash.fill") }
                .buttonStyle(BigButton()).disabled(isBusy).barStyle()
                .confirmationDialog(files.count == 1 ? "Delete this file?" : "Delete \(files.count.formatted()) files?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        isBusy = true
                        Task { await cleaner.delete(files); isBusy = false }
                    }
                } message: { Text((warning ?? "") + "They'll go to Recently Deleted in the Files app. Anything in iCloud Drive goes from your other devices too.") }
        }
    }
}

/// Shows where every loose file would go, before anything moves.
struct SortFilesView: View {
    let folder: FileCleaner.Folder
    @Environment(FileCleaner.self) private var cleaner
    @Environment(\.dismiss) private var dismiss
    @State private var way = FileWork.Way.type
    @State private var isBusy = false

    var body: some View {
        let plans = FileWork.plan(cleaner.files, in: folder.url, by: way)
        let count = plans.reduce(0) { $0 + $1.files.count }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Pills(options: FileWork.Way.allCases.map { ($0, $0.rawValue) }, selection: $way)
                if plans.isEmpty { ContentUnavailableView("No loose files to sort", systemImage: "checkmark.circle") } else {
                    Text("Nothing has moved yet. Only loose files are sorted, so folders you already have stay as they are.").font(.subheadline).foregroundStyle(Theme.quiet)
                }
                ForEach(plans) { plan in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(plan.name, systemImage: "folder.fill").font(Theme.display(.title3))
                            Spacer()
                            Text(plan.files.count.formatted()).font(Theme.display(.title3)).foregroundStyle(Theme.accent)
                        }
                        ForEach(plan.files.prefix(4)) { Text($0.name).font(.subheadline).foregroundStyle(Theme.quiet).lineLimit(1) }
                        if plan.files.count > 4 { Text("and \((plan.files.count - 4).formatted()) more").font(.subheadline).foregroundStyle(Theme.quiet) }
                    }
                    .cardStyle(padding: 16)
                }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle(folder.name).navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if count > 0 {
                Button {
                    isBusy = true
                    Task { await cleaner.sort(plans, in: folder); isBusy = false; dismiss() }
                } label: { Label("Move \(count.formatted()) into \(plans.count == 1 ? "1 folder" : "\(plans.count) folders")", systemImage: "tray.2.fill") }
                    .buttonStyle(BigButton()).disabled(isBusy).barStyle()
            }
        }
    }
}
