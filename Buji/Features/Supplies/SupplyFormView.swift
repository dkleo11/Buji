import SwiftUI
import SwiftData
import PhotosUI
import UIKit

/// 辅料新增 / 编辑（sheet）
struct SupplyFormView: View {
    /// nil = 新增
    let supply: Supply?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var name: String
    @State private var unit: SupplyUnit
    @State private var category: SupplyCategory
    @State private var unitPrice: Double
    @State private var quantity: Double
    @State private var notes: String

    /// 照片：选中即压成 JPEG（长边 ≤ 1200）存这里；编辑旧辅料没重选就沿用 init 带进来的原图
    @State private var photoData: Data?
    /// 表单里的大图预览（解码时已缩小，不整张解原图）
    @State private var previewImage: UIImage?
    /// 照片可能来自 iCloud，加载 / 压缩要时间；这期间转圈并挡住保存，避免存成旧图
    @State private var isProcessingPhoto = false
    /// 选图轮次：先选的大图晚完成不能顶掉后选的那张
    @State private var photoToken = 0
    @State private var photoItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var photoError: String?

    @FocusState private var focusedField: Field?
    @State private var showNameError = false
    /// 防连点：保存到收起动画之间按钮仍可点，重复插入会多一条辅料
    @State private var isSaving = false
    /// 保存失败时告诉用户，而不是静默收起表单丢内容
    @State private var saveError: String?
    /// 点了「取消」后 0.05s 的延时会照常触发 performSave —— 用它挡住「取消却保存了」
    @State private var cancelled = false

    private enum Field { case name, notes }

    /// 名称行的滚动定位锚点（名称校验失败、提示关闭后滚回表单顶部）
    private static let nameAnchor = "supply-name-row"

    init(supply: Supply?) {
        self.supply = supply
        _name = State(initialValue: supply?.name ?? "")
        _unit = State(initialValue: supply?.unitValue ?? .meter)
        _category = State(initialValue: supply?.categoryValue ?? .other)
        _unitPrice = State(initialValue: supply?.unitPrice ?? 0)
        _quantity = State(initialValue: supply?.stockQuantity ?? 0)
        _notes = State(initialValue: supply?.notes ?? "")
        _photoData = State(initialValue: supply?.photoData)
    }

    private var stockCost: Double { unitPrice * quantity }

    var body: some View {
        NavigationStack {
            // ScrollViewReader 仅用于校验失败后的滚动定位；Form 的布局与键盘避让保持原样
            ScrollViewReader { proxy in
                Form {
                    Section("辅料") {
                        TextField("名称", text: $name)
                            .focused($focusedField, equals: .name)
                            .submitLabel(.done)
                            .id(Self.nameAnchor)
                        Picker("分类", selection: $category) {
                            ForEach(SupplyCategory.allCases) { c in
                                Label(c.rawValue, systemImage: c.symbol).tag(c)
                            }
                        }
                        .pickerStyle(.menu)
                        Picker("单位", selection: $unit) {
                            ForEach(SupplyUnit.allCases) { u in
                                Text(u.rawValue).tag(u)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Section {
                        photoPreview
                        photoButtons
                    } header: {
                        Text("照片")
                    } footer: {
                        if !CameraPicker.isCameraAvailable {
                            Text("相机不可用，请从相册选择")
                        }
                    }

                    Section("数量与价格") {
                        NumberInputRow(label: "单价", value: $unitPrice, unit: "¥/\(unit.rawValue)")
                        NumberInputRow(label: "现有数量", value: $quantity, unit: unit.rawValue)
                        LabeledContent("库存总成本") {
                            Text(Fmt.money(stockCost))
                                .font(.body.weight(.semibold))
                        }
                    }

                    Section("备注") {
                        TextField("比如：白色树脂纽扣，买了 50 个", text: $notes, axis: .vertical)
                            .lineLimit(1...4)
                            .focused($focusedField, equals: .notes)
                    }
                }
                .navigationTitle(supply == nil ? "新增辅料" : "编辑辅料")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            cancelled = true
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存", action: save)
                            .disabled(isProcessingPhoto)
                    }
                }
                .alert("请填写辅料名称", isPresented: $showNameError) {
                    Button("好", role: .cancel) {
                        // 提示关掉后回到表单顶部的名称行，用户不用自己翻回去找
                        withAnimation { proxy.scrollTo(Self.nameAnchor, anchor: .top) }
                    }
                }
                .alert("保存失败", isPresented: Binding(
                    get: { saveError != nil },
                    set: { if !$0 { saveError = nil } }
                )) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(saveError ?? "数据没有写入，请重试。")
                }
                .alert("照片处理失败", isPresented: Binding(
                    get: { photoError != nil },
                    set: { if !$0 { photoError = nil } }
                )) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(photoError ?? "照片处理失败，请重新选择。")
                }
                .sheet(isPresented: $showCamera) {
                    CameraPicker(
                        onImage: { image in
                            showCamera = false
                            // 拍照算一次新选择；旧相册图还在加载时先把选择清掉，
                            // 否则下次从相册再选同一张不会触发 onChange
                            photoItem = nil
                            applyPickedImage(image, token: beginPhotoSelection())
                        },
                        onCancel: { showCamera = false }
                    )
                }
                .onChange(of: photoItem) { _, item in
                    guard let item else { return }
                    // 轮次在用户做出选择的这一刻定下：iCloud 大图加载慢，
                    // 先选后完成的旧任务不能顶掉后选的那张
                    let token = beginPhotoSelection()
                    // 从点选到 JPEG 压缩完成之间，photoData 还是旧图（新增时是 nil）。
                    // 这期间必须转圈并挡住保存，否则用户选完立刻点保存会存成旧照片，
                    // 新选的照片在表单收起后才处理完，静默丢失
                    isProcessingPhoto = true
                    Task { @MainActor in
                        defer {
                            // 只有最新一轮才清选择；旧任务不能把用户刚选的新 item 清掉
                            if token == photoToken { photoItem = nil }
                        }
                        guard let data = try? await item.loadTransferable(type: Data.self),
                              let image = UIImage(data: data) else {
                            if token == photoToken { isProcessingPhoto = false }
                            return
                        }
                        applyPickedImage(image, token: token)
                    }
                }
                .task(id: photoData) {
                    // 编辑旧辅料时把已存的照片解码成预览（后台，避免主线程解大图）
                    guard previewImage == nil, let data = photoData else { return }
                    let thumb = await Task.detached(priority: .userInitiated) {
                        ImageStore.thumbnail(from: data, maxSide: 240)
                    }.value
                    guard previewImage == nil, let thumb else { return }
                    previewImage = thumb
                }
            }
        }
    }

    // MARK: - 照片区

    private var photoPreview: some View {
        ZStack {
            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        Button {
                            removePhoto()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .padding(8)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除照片")
                    }
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(uiColor: .secondarySystemFill))
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [6]))
                            .foregroundStyle(.secondary)
                    }
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "photo")
                                .font(.title2)
                            Text("还没有照片")
                                .font(.footnote)
                        }
                        .foregroundStyle(.secondary)
                    }
            }
            if isProcessingPhoto {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.black.opacity(0.35))
                    .overlay {
                        VStack(spacing: 8) {
                            ProgressView()
                                .tint(.white)
                            Text("正在处理照片…")
                                .font(.footnote)
                                .foregroundStyle(.white)
                        }
                    }
            }
        }
    }

    private var photoButtons: some View {
        HStack {
            Button {
                showCamera = true
            } label: {
                Label("拍照", systemImage: "camera")
            }
            .disabled(!CameraPicker.isCameraAvailable || isProcessingPhoto)

            Spacer()

            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
            .disabled(isProcessingPhoto)
        }
        .buttonStyle(.borderless)
    }

    /// 开始新一轮选图，返回本轮轮次。必须在「用户做出选择」的瞬间调用，
    /// 不能等后台加载完成再取，否则先选的大图晚完成会顶掉后选的小图
    private func beginPhotoSelection() -> Int {
        photoToken += 1
        return photoToken
    }

    /// 选图后：后台压 JPEG + 生成预览图，回主线程更新区（token 防止旧结果覆盖新选择）
    private func applyPickedImage(_ raw: UIImage, token: Int) {
        guard token == photoToken else { return }
        isProcessingPhoto = true
        Task { @MainActor in
            let prepared = await Task.detached(priority: .userInitiated) { () -> (Data, UIImage)? in
                guard let jpeg = ImageStore.jpegData(from: raw, maxSide: 1200) else { return nil }
                let preview = ImageStore.downscaled(raw, maxSide: 600)
                return (jpeg, preview)
            }.value
            guard token == photoToken else { return }
            isProcessingPhoto = false
            guard let (jpeg, preview) = prepared else {
                photoError = "照片处理失败，请换一张试试。"
                return
            }
            photoData = jpeg
            previewImage = preview
        }
    }

    private func removePhoto() {
        // 让还在后台处理的旧选择作废，别删完又被写回来
        photoToken += 1
        photoData = nil
        previewImage = nil
        photoItem = nil
        isProcessingPhoto = false
    }

    // MARK: - 保存

    private func save() {
        guard !isSaving, !isProcessingPhoto else { return }
        isSaving = true
        // 先收起键盘，让输入法把还没提交的字写进 @State，再读
        focusedField = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard !cancelled else { return }
            performSave()
        }
    }

    private func performSave() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSaving = false
            showNameError = true
            return
        }
        // 外接键盘 / 粘贴可以输入负数或 inf，单价和数量都不该是
        let price = unitPrice.isFinite ? max(0, unitPrice) : 0
        let qty = quantity.isFinite ? max(0, quantity) : 0
        if let supply {
            supply.name = trimmed
            supply.unitValue = unit
            supply.categoryValue = category
            supply.unitPrice = price
            supply.stockQuantity = qty
            supply.notes = notes
            // 编辑时没重选照片 → photoData 还是原来的；删了照片才写回 nil
            supply.photoData = photoData
        } else {
            context.insert(
                Supply(
                    name: trimmed,
                    unit: unit,
                    unitPrice: price,
                    stockQuantity: qty,
                    notes: notes,
                    category: category,
                    photoData: photoData
                )
            )
        }
        do {
            try context.save()
        } catch {
            // 保存失败时撤回这次改动，保留表单让用户重试
            context.rollback()
            isSaving = false
            saveError = "保存失败，请重试。"
            return
        }
        dismiss()
    }
}
