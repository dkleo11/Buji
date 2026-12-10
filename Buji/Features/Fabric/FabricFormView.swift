import SwiftUI
import SwiftData
import PhotosUI
import UIKit

/// 新增 / 编辑布料（sheet 内 NavigationStack）。
/// 选图 / 拍照后立刻后台识别颜色与花纹：花纹取 top-1 自动填入，top-3 以 chip 展示可一键改；颜色名 / 分类自动填入。用户仍可手改。
struct FabricFormView: View {
    /// nil = 新增
    let fabric: Fabric?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    private enum Field { case name, colorName, notes }

    /// 尺寸行的滚动定位锚点（长 / 宽校验失败、提示关闭后滚回这一行）
    private static let sizeAnchor = "fabric-size-row"

    @State private var name: String
    @State private var notes: String
    @State private var lengthCm: Double
    @State private var widthCm: Double
    @State private var price: Double
    @State private var colorCategory: FabricColorCategory
    @State private var pattern: FabricPattern
    @State private var colorName: String
    @State private var colorHex: String

    /// 新选的照片（拍照 / 相册），保存时压成 JPEG 存库
    @State private var pickedImage: UIImage?
    /// `pickedImage` 属于哪一轮选择（analysisToken 的值）。
    /// 用户换第二张图、后台还没处理完就点保存时，只看 `pickedImage` 会取到第一张；
    /// 轮次和当前选择不一致就必须用 `pendingPhoto`
    @State private var pickedImageToken = 0
    /// 刚选中的原图。摆正 / 缩图在后台跑完前 `pickedImage` 还是 nil，
    /// 这段窗口里用户就点保存的话要用它压 JPEG——否则会悄悄存成旧图（新增时干脆没图）
    @State private var pendingPhoto: UIImage?
    /// 编辑时已有的照片；没换图就一直沿用
    @State private var existingPhoto: Data?
    @State private var existingThumb: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var showCamera = false

    // 识别状态
    @State private var isAnalyzing = false
    @State private var detectedColor: ColorAnalysis?
    @State private var detectedPattern: PatternRecognition?
    /// 花纹模型不可用（退回系统分类器兜底）
    @State private var patternUnavailable = false
    /// 系统分类器这次给出的兜底花纹。单独存一份，不能拿表单当前选中的 `pattern` 显示——
    /// 用户改一下 Picker，「识别结果」就会跟着变，看起来像模型识别成了用户手选的那个
    @State private var detectedFallback: FabricPattern?
    /// 花纹 top-3 候选，chip 一键改
    @State private var patternChips: [PatternCandidate] = []
    /// 换图后让旧的分析结果作废
    @State private var analysisToken = 0
    /// 这一轮识别开始时表单里的颜色 / 花纹值。识别在后台跑（首次加载模型可能几秒），
    /// 这期间用户手改了字段的话，结果回来时不能把用户输入覆盖掉
    @State private var colorNameAtAnalysisStart = ""
    @State private var colorCategoryAtAnalysisStart: FabricColorCategory = .gray
    @State private var patternAtAnalysisStart: FabricPattern = .solid

    @State private var showSizeAlert = false
    /// 识别模型下载状态（未下载时在「颜色与花纹」区显示下载提示）
    @ObservedObject private var modelStore: ModelStore
    /// 手动下载 / 导入模型包的说明页
    @State private var showImportSheet = false
    /// 防连点：保存到收起动画之间按钮仍可点，重复插入会多一条布料
    @State private var isSaving = false
    /// 保存失败时告诉用户，而不是静默收起表单丢内容
    @State private var saveError: String?
    /// 点了「取消」后 0.05s 的延时会照常触发 performSave —— 用它挡住「取消却保存了」
    @State private var cancelled = false
    @FocusState private var focusedField: Field?

    init(fabric: Fabric?) {
        self.fabric = fabric
        _modelStore = ObservedObject(wrappedValue: ModelStore.shared)
        _name = State(initialValue: fabric?.name ?? "")
        _notes = State(initialValue: fabric?.notes ?? "")
        _lengthCm = State(initialValue: fabric?.lengthCm ?? 0)
        _widthCm = State(initialValue: fabric?.widthCm ?? 0)
        _price = State(initialValue: fabric?.price ?? 0)
        _colorCategory = State(initialValue: fabric?.colorCategoryValue ?? .gray)
        _pattern = State(initialValue: fabric?.patternValue ?? .solid)
        _colorName = State(initialValue: fabric?.colorName ?? "")
        _colorHex = State(initialValue: fabric?.colorHex ?? "#9A9A9A")
        _existingPhoto = State(initialValue: fabric?.photoData)
    }

    var body: some View {
        NavigationStack {
            // ScrollViewReader 仅用于校验失败后的滚动定位；Form 的布局与键盘避让保持原样
            ScrollViewReader { proxy in
                Form {
                    Section {
                        HStack {
                            Text("名称")
                            Spacer()
                            TextField("留空则按颜色和花纹自动命名", text: $name)
                                .multilineTextAlignment(.trailing)
                                .focused($focusedField, equals: .name)
                        }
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

                    Section("颜色与花纹") {
                        modelDownloadBanner
                        detectionRow
                        if !patternChips.isEmpty {
                            patternChipsRow
                        }
                        if patternUnavailable {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ModelStore.allModelsInstalled
                                     ? "识别模型无法正常使用，已用系统分类器粗略判断"
                                     : "花纹模型未加载，已用系统分类器粗略判断")
                                if ModelStore.allModelsInstalled {
                                    // 文件在但加载失败（损坏 / 被替换）：引导重新导入，而不是让用户以为模型没下载
                                    Button("重新导入模型包") { showImportSheet = true }
                                        .font(.footnote)
                                }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("颜色名")
                            Spacer()
                            Circle()
                                .fill(Color(hex: colorHex))
                                .frame(width: 16, height: 16)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            TextField("如：深蓝", text: $colorName)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: 160)
                                .focused($focusedField, equals: .colorName)
                        }
                        Picker("颜色分类", selection: $colorCategory) {
                            ForEach(FabricColorCategory.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.menu)
                        Picker("花纹", selection: $pattern) {
                            ForEach(FabricPattern.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }

                    Section("尺寸与价格") {
                        LabeledContent("长度") { DecimalField(title: "", value: $lengthCm, unit: "cm") }
                            .id(Self.sizeAnchor)
                        LabeledContent("宽度") { DecimalField(title: "", value: $widthCm, unit: "cm") }
                        LabeledContent("价格") { DecimalField(title: "", value: $price, unit: "¥") }
                        if lengthCm > 0 && widthCm > 0 && (lengthCm * widthCm).isFinite {
                            let area = lengthCm * widthCm
                            Text("面积 \(Fmt.number(area, maxDigits: 0)) cm² ≈ \(Fmt.pricePerM2(price / area))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("备注") {
                        TextField("买来的店铺、打算做什么……", text: $notes, axis: .vertical)
                            .lineLimit(3...5)
                            .focused($focusedField, equals: .notes)
                    }
                }
                .navigationTitle(fabric == nil ? "新增布料" : "编辑布料")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            cancelled = true
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }
                    }
                }
                .alert("请填写布料的长度和宽度", isPresented: $showSizeAlert) {
                    Button("好", role: .cancel) {
                        // 提示关掉后滚回尺寸行，用户不用自己翻回表单中段
                        withAnimation { proxy.scrollTo(Self.sizeAnchor, anchor: .center) }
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
                .sheet(isPresented: $showCamera) {
                    CameraPicker(
                        onImage: { image in
                            showCamera = false
                            // 拍照算一次新选择：旧相册图还在加载时先把选择清掉。
                            // 否则那个旧任务的 defer 看到轮次已过期就不会清，photoItem 会一直停在旧值，
                            // 下次从相册再选同一张就不会触发 onChange
                            photoItem = nil
                            let token = beginSelection()
                            handlePicked(image, token: token)
                        },
                        onCancel: { showCamera = false }
                    )
                }
                .sheet(isPresented: $showImportSheet) {
                    ModelImportSheet()
                }
                .onChange(of: photoItem) { _, item in
                    guard let item else { return }
                    // 轮次在这里就定下：iCloud 照片加载可能很慢，等加载完成再定轮次的话，
                    // 先选的大图晚完成会把后选的小图顶掉
                    let token = beginSelection()
                    Task { @MainActor in
                        defer {
                            // 只有最新一轮才清掉选择；旧任务的 defer 不能把用户刚选的新 item 清掉
                            if token == analysisToken { photoItem = nil }
                        }
                        guard let data = try? await item.loadTransferable(type: Data.self),
                              let image = UIImage(data: data) else {
                            // 这一轮没拿到图：别让上一轮的「正在识别…」一直转
                            if token == analysisToken { isAnalyzing = false }
                            return
                        }
                        handlePicked(image, token: token)
                    }
                }
                .onChange(of: modelStore.phase) { old, new in
                    // 模型刚装好（下载完成 / 手动导入成功）：表单里可能还停在「模型无法使用」的兜底结果上，
                    // 用当前照片重跑一次，别让用户以为刚装的模型没生效
                    guard case .installing = old, case .installed = new,
                          modelStore.lastImportFailure == nil else { return }
                    retryPatternAfterModelInstall()
                }
                .task(id: existingPhoto) {
                    // 编辑时已有的照片只在首次进入解码一次；放后台，别在主线程解大图
                    guard existingThumb == nil, let data = existingPhoto else { return }
                    existingThumb = await Task.detached(priority: .userInitiated) {
                        ImageStore.thumbnail(from: data, maxSide: 240)
                    }.value
                }
            }
        }
    }

    // MARK: - 照片区

    /// 识别模型未就绪时的下载提示（内嵌卡片，不弹窗；下载完成后自动消失，选图即自动识别）
    @ViewBuilder
    private var modelDownloadBanner: some View {
        switch modelStore.phase {
        case .installed:
            EmptyView()
        case .missing:
            VStack(alignment: .leading, spacing: 8) {
                Label("自动识别未就绪", systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.medium))
                Text("下载识别模型（约 \(ModelStore.estimatedSizeMB) MB）后，选照片即可自动识别颜色和花纹，无需手动填写。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("下载识别模型") { modelStore.downloadAndInstall() }
                        .buttonStyle(.borderedProminent)
                    Button("手动导入") { showImportSheet = true }
                        .buttonStyle(.bordered)
                }
                .controlSize(.small)
                Text("下载失败时，可从 GitHub 下载模型包后手动导入。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 8) {
                Text("正在下载识别模型…")
                    .font(.footnote)
                ProgressView(value: progress.isFinite ? min(max(progress, 0), 1) : 0)
                Text(downloadPercentText(progress))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                Text("正在安装…")
                    .font(.footnote)
            }
            .padding(.vertical, 4)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text("识别模型安装失败")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("重试") { modelStore.downloadAndInstall() }
                        .buttonStyle(.bordered)
                    Button("手动导入") { showImportSheet = true }
                        .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }
            .padding(.vertical, 4)
        }
    }

    private var photoPreview: some View {
        ZStack {
            if let pickedImage {
                Image(uiImage: pickedImage)
                    .resizable()
                    .scaledToFill()
            } else if let existingThumb {
                Image(uiImage: existingThumb)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(uiColor: .secondarySystemFill))
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [6]))
                    .foregroundStyle(.secondary)
                VStack(spacing: 6) {
                    Image(systemName: "camera")
                        .font(.title2)
                    Text("拍一张或从相册选一张")
                        .font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
            if isAnalyzing {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.black.opacity(0.35))
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("正在识别颜色与花纹…")
                        .font(.footnote)
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(height: 220)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var photoButtons: some View {
        HStack {
            Button {
                showCamera = true
            } label: {
                Label("拍照", systemImage: "camera")
            }
            .disabled(!CameraPicker.isCameraAvailable)

            Spacer()

            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
        }
        .buttonStyle(.borderless)
    }

    /// 统一成正向、长边 ≤ 1200 的图（相机照片常带旋转方向）
    /// `nonisolated`：这个函数只做 CoreGraphics 重绘，会被 `Task.detached` 在后台调用，
    /// 不加的话在 Swift 6 语言模式下是「MainActor 隔离方法被后台调用」的编译错误
    nonisolated private static func normalized(_ image: UIImage) -> UIImage {
        let img = ImageStore.downscaled(image, maxSide: 1200)
        // 尺寸为 0 的图交给 UIGraphicsImageRenderer 会直接断言崩溃，原样返回让上层走「没图」分支
        guard img.size.width > 0, img.size.height > 0 else { return img }
        guard img.imageOrientation != .up else { return img }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let size = img.size
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 开始新一轮选图：轮次（analysisToken）在「用户做出选择」的时刻自增，
    /// 而不是在后台加载 / 识别完成时。先选的大图加载慢、后选的小图先完成时，
    /// 后完成的旧图会被 token 守卫丢掉，不会顶掉用户最后选的那张
    private func beginSelection() -> Int {
        analysisToken += 1
        return analysisToken
    }

    /// 选图后：后台跑颜色 + 花纹识别，结果回主线程填表（token 防止换图后旧结果覆盖）。
    /// 摆正 / 缩图（normalized）也放后台：相册原图可能几千万像素，在主线程解码 + 重绘会卡住整屏。
    /// token 必须由 `beginSelection()` 在选择的瞬间取得，不能在这里自增
    private func handlePicked(_ raw: UIImage, token: Int) {
        guard token == analysisToken else { return }
        // 记下这一轮开始时的表单值：识别跑完只回填用户没动过的字段
        colorNameAtAnalysisStart = colorName
        colorCategoryAtAnalysisStart = colorCategory
        patternAtAnalysisStart = pattern
        // 先记下原图：后台摆正 / 识别要跑几百毫秒，这期间用户可能已经点了保存
        pendingPhoto = raw
        detectedColor = nil
        detectedPattern = nil
        detectedFallback = nil
        patternChips = []
        patternUnavailable = false
        isAnalyzing = true

        Task { @MainActor in
            let prepared = await Task.detached(priority: .userInitiated) { () -> (UIImage, CGImage)? in
                let image = Self.normalized(raw)
                guard let cg = image.cgImage else { return nil }
                return (image, cg)
            }.value
            guard token == analysisToken else { return }
            guard let (image, cg) = prepared else {
                isAnalyzing = false
                return
            }
            pickedImage = image
            pickedImageToken = token
            // 成品就位后不再需要保留原图：全分辨率 UIImage 可能有几十 MB，
            // 表单还会停留很久（填尺寸、备注），没必要一直攥着；本轮任务返回即释放
            pendingPhoto = nil

            let result = await Task.detached(priority: .userInitiated) {
                FabricAutoRecognizer.analyze(cg)
            }.value
            guard token == analysisToken else { return }

            isAnalyzing = false
            detectedColor = result.color
            detectedPattern = result.pattern
            detectedFallback = result.fallbackPattern
            patternChips = result.pattern?.top3 ?? []
            patternUnavailable = result.patternUnavailable
            if let color = result.color {
                // 识别期间用户手动改过颜色（输入框 / 分类 Picker）就尊重用户输入：
                // 否则用户边识别边改，结果回来会把刚打的字改回识别值
                let colorEdited = colorName != colorNameAtAnalysisStart
                    || colorCategory != colorCategoryAtAnalysisStart
                if !colorEdited {
                    colorCategory = color.category
                    colorName = color.colorName
                    colorHex = color.hex
                }
            }
            if let suggested = result.suggestedPattern, pattern == patternAtAnalysisStart {
                pattern = suggested
            }
        }
    }

    /// 识别模型刚装好时重跑一次花纹识别：之前的结果是「模型不可用」的兜底值，
    /// 不刷新的话表单会一直挂着「识别模型无法正常使用 + 重新导入」的提示，看起来像刚导入的包没生效。
    /// 新图用已经摆正好的 `pickedImage`；编辑老布料时用库存照片解码出的 1200px 图。
    private func retryPatternAfterModelInstall() {
        guard patternUnavailable else { return }
        let token = analysisToken
        // 当前花纹仍是上一次自动填的兜底值，才允许用新模型的结果覆盖；用户手改过就不动
        let fallbackBefore = detectedFallback
        let picked = pickedImage
        let stored = picked == nil ? existingPhoto : nil
        isAnalyzing = true
        Task { @MainActor in
            let prepared: CGImage? = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                if let cg = picked?.cgImage { return cg }
                // ImageStore.thumbnail 内部按 maxSide * 3 解码：400 → 1200px，和选图后缩到的尺寸一致
                guard let stored, let image = ImageStore.thumbnail(from: stored, maxSide: 400) else { return nil }
                return image.cgImage
            }.value
            guard token == analysisToken else { return }
            guard let cg = prepared else {
                isAnalyzing = false
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                FabricAutoRecognizer.analyze(cg)
            }.value
            guard token == analysisToken else { return }
            isAnalyzing = false
            detectedPattern = result.pattern
            patternChips = result.pattern?.top3 ?? []
            patternUnavailable = result.patternUnavailable
            if let fallback = result.fallbackPattern { detectedFallback = fallback }
            if let fallbackBefore, pattern == fallbackBefore, let suggested = result.suggestedPattern {
                pattern = suggested
            }
        }
    }

    // MARK: - 颜色与花纹区

    private var detectionRow: some View {
        HStack(spacing: 8) {
            Text("识别结果")
            Spacer()
            if isAnalyzing {
                ProgressView()
                Text("正在识别…")
                    .foregroundStyle(.secondary)
            } else if detectedColor != nil || detectedPattern != nil || detectedFallback != nil {
                if let color = detectedColor {
                    Circle()
                        .fill(Color(hex: color.hex))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                    Text(color.secondary.map { "\(color.colorName) · \($0.name)" } ?? color.colorName)
                        .foregroundStyle(.secondary)
                }
                if let pattern = detectedPattern, let top = pattern.top {
                    Text("· \(top.pattern.rawValue)")
                        .foregroundStyle(.secondary)
                } else if let fallback = detectedFallback {
                    Text("· \(fallback.rawValue)")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("选张照片自动识别")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 花纹 top-3：点一下就换。标签在左，chip 自动换行，不会被截断。
    /// 按用户口径不印百分比（softmax 未校准，数字会误导）
    private var patternChipsRow: some View {
        LabeledContent("可能是") {
            WrapLayout(spacing: 8) {
                ForEach(patternChips) { candidate in
                    patternChip(candidate)
                }
            }
        }
    }

    private func patternChip(_ candidate: PatternCandidate) -> some View {
        let selected = candidate.pattern == pattern
        return Button {
            pattern = candidate.pattern
        } label: {
            HStack(spacing: 4) {
                Image(systemName: candidate.pattern.symbol)
                    .font(.caption)
                Text(candidate.pattern.rawValue)
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(selected ? Theme.accent.opacity(0.18) : Color(uiColor: .secondarySystemFill))
            )
            .overlay(
                Capsule().strokeBorder(selected ? Theme.accent : .clear, lineWidth: 1)
            )
            .foregroundStyle(selected ? Theme.accent : .primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("花纹 \(candidate.pattern.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 下载进度百分比。URLSession 的进度理论上 0~1，但服务器 Content-Length 不准时
    /// 可能超过 1；脏值（NaN / inf）直接 `Int(progress * 100)` 会 trap 崩溃。
    /// 这里夹到 0~100%
    private func downloadPercentText(_ p: Double) -> String {
        let pct = p.isFinite ? min(max(p, 0), 1) * 100 : 0
        return "\(Int(pct.rounded()))%"
    }

    // MARK: - 保存

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        // 先收起键盘让输入法提交未确认的字，再在下一拍读 @State
        focusedField = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            // 这 0.05s 内点了「取消」：别再执行保存（否则取消却多出一条布料）
            guard !cancelled else { return }
            performSave()
        }
    }

    private func performSave() {
        // 长度 / 宽度必须是有限正数：旧版本可能把 inf 写进库，重新保存时不能原样写回去。
        // 乘积也要有限——粘贴「1e155」这种输入时两个有限数相乘会溢出成 inf，
        // 之后 remainingAreaCm2 = inf、usedAreaCm2 变 NaN、剩余价值算成 NaN。
        let area = lengthCm * widthCm
        guard lengthCm.isFinite, lengthCm > 0, widthCm.isFinite, widthCm > 0,
              area.isFinite, area > 0 else {
            isSaving = false
            showSizeAlert = true
            return
        }

        // 编辑的布料可能已经在别处被删掉（详情页守卫来不及重算 body 时仍能进到编辑表单）。
        // 对已删除对象写属性会被静默丢弃、save() 也不报错——这里如实报错，别假装保存成功
        if let fabric, fabric.isDeleted || fabric.modelContext == nil {
            isSaving = false
            saveError = "这块布料已经被删除，无法保存。"
            return
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedColor = colorName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalColorName = trimmedColor.isEmpty ? "灰" : trimmedColor
        // 「其他」花纹不拼进名字（「灰色其他」读着别扭），其余如「深蓝条纹」
        let finalName = trimmedName.isEmpty
            ? (pattern == .other ? finalColorName : finalColorName + pattern.rawValue)
            : trimmedName
        let finalHex = (colorHex.count == 7 && colorHex.hasPrefix("#")) ? colorHex : "#9A9A9A"
        let finalPrice = price.isFinite ? max(0, price) : 0

        // 取「最新一次选择」的图：pickedImage 只有在属于当前这轮选择时才可信，
        // 否则用户选完第二张、后台还在处理第一张时保存会取到第一张。
        // 本轮还没处理完（或处理失败）就用刚选的原图；一张都没选过才沿用旧照片。
        let latestImage: UIImage?
        if pickedImageToken == analysisToken {
            latestImage = pickedImage ?? pendingPhoto
        } else {
            latestImage = pendingPhoto ?? pickedImage
        }
        // 换了新图但编码失败时不能悄悄回退到旧照片，否则用户以为换上了
        let photo: Data?
        if let latestImage {
            guard let jpeg = ImageStore.jpegData(from: latestImage) else {
                isSaving = false
                saveError = "照片处理失败，请重新选择照片。"
                return
            }
            photo = jpeg
        } else {
            photo = existingPhoto
        }

        if let fabric {
            // 改尺寸时保持「已用面积」不变，剩余面积跟着新尺寸走
            let usedBefore = fabric.usedAreaCm2
            fabric.name = finalName
            fabric.photoData = photo
            fabric.colorHex = finalHex
            fabric.colorName = finalColorName
            fabric.colorCategoryValue = colorCategory
            fabric.patternValue = pattern
            fabric.price = finalPrice
            fabric.lengthCm = lengthCm
            fabric.widthCm = widthCm
            fabric.remainingAreaCm2 = max(0, fabric.originalAreaCm2 - usedBefore)
            fabric.notes = notes
        } else {
            context.insert(
                Fabric(
                    name: finalName,
                    photoData: photo,
                    colorHex: finalHex,
                    colorName: finalColorName,
                    colorCategory: colorCategory,
                    pattern: pattern,
                    price: finalPrice,
                    lengthCm: lengthCm,
                    widthCm: widthCm,
                    notes: notes
                )
            )
        }

        do {
            try context.save()
        } catch {
            // 保存失败时撤回这次改动（编辑 / 新插入都不会留在 context 里），保留表单让用户重试
            context.rollback()
            isSaving = false
            saveError = "保存失败，请重试。"
            return
        }
        dismiss()
    }
}

/// 简单换行布局：子视图从左到右排，放不下就换行（iOS 16+ Layout 协议）
private struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, origin) in arrange(width: bounds.width, subviews: subviews).origins {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading, proposal: .unspecified)
        }
    }

    /// 返回每个子视图左上角的位置与整体尺寸；width 为 nil 时不换行
    /// （元素类型用 LayoutSubviews.Element，iOS 17 可用；Layout.Subview 别名是 iOS 18 才有）
    private func arrange(width: CGFloat?, subviews: Subviews) -> (origins: [(LayoutSubviews.Element, CGPoint)], size: CGSize) {
        var origins: [(LayoutSubviews.Element, CGPoint)] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if let width, x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append((view, CGPoint(x: x, y: y)))
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: width ?? maxX, height: subviews.isEmpty ? 0 : y + rowHeight))
    }
}
