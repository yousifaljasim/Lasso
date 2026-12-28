import SwiftUI
import Photos

/// The faces are fixed when the check opens, so a scan in progress can't change them.
struct QuickCheck: Identifiable {
    let id = UUID()
    let faces: [CheckFace]
}

/// Says what came of your answers or ticks, with a way to take them back.
struct LearnedCard: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let learned = model.learned {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(learned.title).font(.system(.headline, weight: .heavy))
                        if !learned.detail.isEmpty { Text(learned.detail).font(.subheadline).foregroundStyle(Theme.quiet) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { withAnimation { model.learned = nil } } label: { RoundIcon(name: "xmark") }.padding(-6).accessibilityLabel("Dismiss")
                }
                if model.canUndo {
                    Button { withAnimation { model.undoLesson() } } label: { Label(learned.undo, systemImage: "arrow.uturn.backward") }
                        .buttonStyle(BigButton(kind: .soft))
                }
            }
            .cardStyle(padding: 16)
        }
    }
}

struct QuickCheckView: View {
    let check: QuickCheck
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var answers: [CheckFace.ID: Bool] = [:]
    @State private var crops: [CheckFace.ID: UIImage] = [:]
    @State private var unavailable: Set<CheckFace.ID> = []

    var body: some View {
        let face = check.faces[index]
        NavigationStack {
            VStack(spacing: 24) {
                ProgressView(value: Double(index), total: Double(check.faces.count)).tint(Theme.ringOnDeep)
                Spacer(minLength: 0)
                picture(of: face)
                    .frame(width: 250, height: 250)
                    .background(.white.opacity(0.15))
                    .clipShape(Circle())
                    .padding(16)
                    .overlay { Rope(width: 15, color: Theme.ringOnDeep, stitch: Theme.deep).padding(6) }
                VStack(spacing: 4) {
                    Text("Is this them?").font(Theme.display(.title))
                    Text("From a video").font(.subheadline).foregroundStyle(Theme.onDeep.opacity(0.85))
                        .opacity(face.face.time == nil ? 0 : 1)
                }
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    answerButton("No", "xmark", false)
                    answerButton("Yes", "checkmark", true)
                }
                Button("Skip") { answer(nil) }.font(.system(.body, weight: .heavy)).foregroundStyle(Theme.onDeep).frame(minHeight: 44)
            }
            .padding()
            .frame(maxWidth: .infinity)
            .foregroundStyle(Theme.onDeep)
            .background(Theme.deep.ignoresSafeArea())
            .tint(Theme.onDeep)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle("\(index + 1) of \(check.faces.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if index > 0 {
                        Button("Back", systemImage: "chevron.left") { index -= 1 }
                    } else {
                        Button("Not now") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !answers.isEmpty { Button("Finish early") { finish() } }
                }
            }
        }
        .interactiveDismissDisabled(!answers.isEmpty)
        .task { await loadCrops() }
    }

    @ViewBuilder private func picture(of face: CheckFace) -> some View {
        if let crop = crops[face.id] {
            Image(uiImage: crop).resizable().scaledToFill()
        } else if unavailable.contains(face.id) {
            Label("Couldn't load this one", systemImage: "icloud.slash").foregroundStyle(.secondary)
        } else {
            ProgressView()
        }
    }

    private func answerButton(_ title: String, _ icon: String, _ isThem: Bool) -> some View {
        Button { answer(isThem) } label: {
            Label(title, systemImage: icon)
        }
        .buttonStyle(BigButton(kind: .onDeep))
        .disabled(crops[check.faces[index].id] == nil) // never answer about a face you can't see
    }

    private func answer(_ isThem: Bool?) {
        answers[check.faces[index].id] = isThem
        if index + 1 < check.faces.count { index += 1 } else { finish() }
    }

    private func finish() {
        model.finishCheck(answers, for: check.faces)
        dismiss()
    }

    private func loadCrops() async {
        for face in check.faces {
            guard !Task.isCancelled else { return }
            if let picture = await fullPicture(for: face),
               let crop = FaceMatcher.crop(picture, box: face.face.box) {
                crops[face.id] = UIImage(cgImage: crop)
            } else {
                unavailable.insert(face.id)
            }
        }
    }

    private func fullPicture(for face: CheckFace) async -> CGImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [face.assetID], options: nil).firstObject else { return nil }
        guard let time = face.face.time else {
            return await PhotoLoader.load(asset, side: 1600, fill: false, useICloud: model.useICloud)?.uprightCGImage()
        }
        if let frame = await VideoFrames.frame(of: asset, at: time, useICloud: model.useICloud) { return frame }
        return face.face.still.flatMap(UIImage.init(data:))?.cgImage // small, but better than nothing
    }
}
