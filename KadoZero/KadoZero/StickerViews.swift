//
//  StickerViews.swift
//  KadoZero
//
//  スタンプ機能の UI。
//  - StickerImageView: 認証付きでスタンプ画像を取得しキャッシュ表示
//  - StickerPickerSheet: 絵文字スタンプ + マイスタンプ + 新規作成
//  - 作成フロー: 写真選択 → 被写体を自動切り抜き (Vision) → 512pxに縮小 → アップロード
//

import CoreImage
import PhotosUI
import SwiftUI
import Vision

// MARK: - 画像キャッシュ

final class StickerImageCache {
    static let shared = NSCache<NSString, UIImage>()
}

// MARK: - 認証付きスタンプ画像ビュー

struct StickerImageView: View {
    let session: SessionStore
    let stickerID: String
    var size: CGFloat = 140

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: size * 0.3))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .frame(width: size, height: size)
        .task(id: stickerID) {
            await load()
        }
    }

    private func load() async {
        if let cached = StickerImageCache.shared.object(forKey: stickerID as NSString) {
            image = cached
            return
        }
        do {
            let data = try await session.withAuth { token in
                try await session.client.fetchStickerImage(accessToken: token, stickerID: stickerID)
            }
            if let loaded = UIImage(data: data) {
                StickerImageCache.shared.setObject(loaded, forKey: stickerID as NSString)
                image = loaded
            } else {
                failed = true
            }
        } catch {
            failed = true
        }
    }
}

// MARK: - スタンプバブル (トーク画面用)

struct StickerBubbleView: View {
    let session: SessionStore
    let body_: String

    init(session: SessionStore, body: String) {
        self.session = session
        self.body_ = body
    }

    var body: some View {
        switch StickerPayload(body: body_) {
        case .emoji(let emoji):
            Text(emoji)
                .font(.system(size: 88))
                .padding(4)
        case .image(let stickerID):
            StickerImageView(session: session, stickerID: stickerID, size: 140)
                .padding(2)
        case nil:
            Text("スタンプ")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - スタンプピッカー

struct StickerPickerSheet: View {
    let session: SessionStore
    let onSelect: (StickerPayload) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var myStickers: [StickerMeta] = []
    @State private var photoItem: PhotosPickerItem?
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var hasLoaded = false

    private static let emojiSet: [String] = [
        "😀", "😂", "🥹", "😍", "🤔", "😮",
        "😭", "😡", "🥳", "😴", "🫠", "🥶",
        "👍", "👏", "🙏", "💪", "🫶", "✌️",
        "❤️", "💔", "✨", "🔥", "🎉", "💤"
    ]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
    private let emojiColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    var body: some View {
        NavigationStack {
            ZStack {
                KZTheme.chatBackground.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // 絵文字スタンプ
                        sectionHeader("絵文字スタンプ")
                        LazyVGrid(columns: emojiColumns, spacing: 8) {
                            ForEach(Self.emojiSet, id: \.self) { emoji in
                                Button {
                                    select(.emoji(emoji))
                                } label: {
                                    Text(emoji)
                                        .font(.system(size: 38))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(Color(uiColor: .secondarySystemBackground).opacity(0.6))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // マイスタンプ
                        HStack {
                            sectionHeader("マイスタンプ")
                            Spacer()
                            Text("\(myStickers.count) / 50")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }

                        LazyVGrid(columns: columns, spacing: 10) {
                            // 追加ボタン
                            PhotosPicker(selection: $photoItem, matching: .images) {
                                VStack(spacing: 6) {
                                    if isProcessing {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "plus.circle.fill")
                                            .font(.system(size: 28))
                                            .foregroundStyle(KZTheme.brandDeep)
                                    }
                                    Text(isProcessing ? "作成中…" : "写真から作成")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 80)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(
                                            KZTheme.brand.opacity(0.4),
                                            style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                                        )
                                )
                            }
                            .disabled(isProcessing)

                            ForEach(myStickers) { sticker in
                                Button {
                                    select(.image(stickerID: sticker.id))
                                } label: {
                                    StickerImageView(session: session, stickerID: sticker.id, size: 80)
                                        .frame(maxWidth: .infinity, minHeight: 80)
                                        .background(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(Color(uiColor: .secondarySystemBackground).opacity(0.6))
                                        )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        Task { await deleteSticker(sticker) }
                                    } label: {
                                        Label("このスタンプを削除", systemImage: "trash")
                                    }
                                }
                            }
                        }

                        if myStickers.isEmpty && hasLoaded {
                            Text("「写真から作成」をタップすると、写真の被写体を自動で切り抜いてスタンプにできます")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(KZTheme.danger)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("スタンプ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task {
                await loadStickers()
            }
            .onChange(of: photoItem) { _, newItem in
                guard let newItem else { return }
                Task { await createSticker(from: newItem) }
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func select(_ payload: StickerPayload) {
        onSelect(payload)
        dismiss()
    }

    private func loadStickers() async {
        do {
            myStickers = try await session.withAuth { token in
                try await session.client.fetchStickers(accessToken: token)
            }
        } catch {
            // 読み込み失敗は静かに (絵文字スタンプは使える)
        }
        hasLoaded = true
    }

    private func deleteSticker(_ sticker: StickerMeta) async {
        do {
            try await session.withAuth { token in
                try await session.client.deleteSticker(accessToken: token, stickerID: sticker.id)
            }
            myStickers.removeAll { $0.id == sticker.id }
            StickerImageCache.shared.removeObject(forKey: sticker.id as NSString)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - スタンプ作成 (写真 → 切り抜き → 縮小 → アップロード)

    private func createSticker(from item: PhotosPickerItem) async {
        isProcessing = true
        errorMessage = nil
        defer {
            isProcessing = false
            photoItem = nil
        }

        do {
            guard
                let data = try await item.loadTransferable(type: Data.self),
                let original = UIImage(data: data)
            else {
                errorMessage = "画像を読み込めませんでした"
                return
            }

            // 1. 被写体の自動切り抜き (失敗したら元画像のまま)
            let subject = await StickerMaker.liftSubject(from: original) ?? original

            // 2. 縮小して PNG 化 (500KB 以下になるまで段階的に縮小)
            guard let pngData = StickerMaker.makeStickerPNG(from: subject) else {
                errorMessage = "スタンプ用に変換できませんでした"
                return
            }

            // 3. アップロード
            let meta = try await session.withAuth { token in
                try await session.client.uploadSticker(accessToken: token, pngData: pngData)
            }
            myStickers.insert(meta, at: 0)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 画像処理

enum StickerMaker {

    /// Vision の被写体検出で背景を切り抜く。人物・ペット・物体などを自動認識。
    static func liftSubject(from image: UIImage) async -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }

        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: Self.cgOrientation(from: image.imageOrientation))
            do {
                try handler.perform([request])
                guard let result = request.results?.first, !result.allInstances.isEmpty else {
                    return nil
                }
                let buffer = try result.generateMaskedImage(
                    ofInstances: result.allInstances,
                    from: handler,
                    croppedToInstancesExtent: true
                )
                let ciImage = CIImage(cvPixelBuffer: buffer)
                let context = CIContext()
                guard let output = context.createCGImage(ciImage, from: ciImage.extent) else {
                    return nil
                }
                return UIImage(cgImage: output)
            } catch {
                return nil
            }
        }.value
    }

    /// 最大512pxに縮小した透過PNGを作る。500KBを超える場合はさらに縮小。
    static func makeStickerPNG(from image: UIImage) -> Data? {
        for maxDimension in [512.0, 384.0, 256.0, 192.0] {
            let resized = resize(image, maxDimension: maxDimension)
            if let data = resized.pngData(), data.count <= 480_000 {
                return data
            }
        }
        return nil
    }

    private static func resize(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let largest = max(image.size.width, image.size.height)
        let scale = min(1, maxDimension / max(largest, 1))
        let newSize = CGSize(
            width: max(1, image.size.width * scale),
            height: max(1, image.size.height * scale)
        )
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    private static func cgOrientation(from orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
