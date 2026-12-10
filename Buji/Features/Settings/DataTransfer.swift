import Foundation
import SwiftData

// MARK: - 备份文件结构

/// 导出 JSON 的顶层结构：{ format, version, exportedAt, fabrics, supplies, works }
struct BujiBackup: Codable {
    static let formatIdentifier = "buji-backup"
    static let currentVersion = 1

    var format: String
    var version: Int
    var exportedAt: Date
    var fabrics: [FabricDTO]
    var supplies: [SupplyDTO]
    var works: [WorkDTO]
}

extension BujiBackup {
    /// M4：顶层 format/version 校验与完整解码合并成一次 `JSONDecoder` 解码。
    /// 旧实现先 `decode(FormatProbe.self)` 把整份 JSON 扫一遍，再 `decode(BujiBackup.self)` 扫第二遍；
    /// 这里先取顶层两个 key，不合法就直接抛出，后面的 DTO 完全不会被解码构造。
    /// （实测 120 MB 输入：旧实现 0.38 s / 225 MB 峰值；JSONSerialization 读顶层虽只取两个 key，
    /// 但会把整棵 JSON 树物化成 NSString/NSNumber，0.61 s / 256 MB，反而更差，故采用单次解码。）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // format 缺失 → notBujiBackup（与旧探针一致）；不是字符串 → DecodingError → unreadable
        let decodedFormat = try c.decodeIfPresent(String.self, forKey: .format) ?? ""
        guard decodedFormat == Self.formatIdentifier else {
            throw DataTransferError.notBujiBackup
        }
        // version 缺失在旧实现里由完整解码的 keyNotFound 拦截（→ unreadable），这里直接同样报
        guard let decodedVersion = try c.decodeIfPresent(Int.self, forKey: .version) else {
            throw DataTransferError.unreadable
        }
        format = decodedFormat
        version = decodedVersion
        // 新版本可能改了字段语义：在读 DTO 之前拒绝，避免「解不出 → 误报文件损坏」
        if version > Self.currentVersion {
            throw DataTransferError.unsupportedVersion(version)
        }
        exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        fabrics = try c.decode([FabricDTO].self, forKey: .fabrics)
        supplies = try c.decode([SupplyDTO].self, forKey: .supplies)
        works = try c.decode([WorkDTO].self, forKey: .works)
    }
}

// MARK: - DTO
// 字段与 @Model 的存储属性一一对应（计算属性不导出）；Data? 由 Codable 默认编成 base64 字符串。

struct FabricDTO: Codable {
    var id: UUID
    var name: String
    var photoData: Data?
    /// 主色 "#RRGGBB"
    var colorHex: String
    var colorName: String
    /// FabricColorCategory.rawValue
    var colorCategory: String
    /// FabricPattern.rawValue
    var pattern: String
    var price: Double
    var lengthCm: Double
    var widthCm: Double
    var remainingAreaCm2: Double
    var isDiscarded: Bool
    var discardedAt: Date?
    var notes: String
    var createdAt: Date
    var sortOrder: Int

    init(model: Fabric) {
        id = model.id
        name = model.name
        photoData = model.photoData
        colorHex = model.colorHex
        colorName = model.colorName
        colorCategory = model.colorCategory
        pattern = model.pattern
        price = model.price
        lengthCm = model.lengthCm
        widthCm = model.widthCm
        remainingAreaCm2 = model.remainingAreaCm2
        isDiscarded = model.isDiscarded
        discardedAt = model.discardedAt
        notes = model.notes
        createdAt = model.createdAt
        sortOrder = model.sortOrder
    }

    /// 合成的 Decodable 遇到缺 key 会抛 keyNotFound，声明处的默认值不生效；
    /// 早期版本（还没有 sortOrder 字段）导出的备份因此能照常导入，缺的字段按 0
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        photoData = try c.decodeIfPresent(Data.self, forKey: .photoData)
        colorHex = try c.decode(String.self, forKey: .colorHex)
        colorName = try c.decode(String.self, forKey: .colorName)
        colorCategory = try c.decode(String.self, forKey: .colorCategory)
        pattern = try c.decode(String.self, forKey: .pattern)
        price = try c.decode(Double.self, forKey: .price)
        lengthCm = try c.decode(Double.self, forKey: .lengthCm)
        widthCm = try c.decode(Double.self, forKey: .widthCm)
        remainingAreaCm2 = try c.decode(Double.self, forKey: .remainingAreaCm2)
        isDiscarded = try c.decode(Bool.self, forKey: .isDiscarded)
        discardedAt = try c.decodeIfPresent(Date.self, forKey: .discardedAt)
        notes = try c.decode(String.self, forKey: .notes)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
    }

    /// 新建一个尚未插入 context 的 Fabric
    func makeModel() -> Fabric {
        // 导入是外部输入边界：手改 / 损坏的备份可能带负数或超大数（JSON 不允许 NaN/inf，但负数可以）。
        // 落库前统一夹到合理范围，避免负剩余面积、负价格污染列表、成本与筛选。
        let safeLength = safeNonNegative(lengthCm)
        let safeWidth = safeNonNegative(widthCm)
        let rawArea = safeLength * safeWidth
        let safeArea = rawArea.isFinite ? rawArea : 0
        let safeRemaining = min(safeNonNegative(remainingAreaCm2), safeArea)
        let fabric = Fabric(
            id: id,
            name: clamped(name, to: BackupLimits.maxNameLength),
            photoData: safePhoto(photoData),
            colorHex: clamped(colorHex, to: BackupLimits.maxColorHexLength),
            colorName: clamped(colorName, to: BackupLimits.maxColorNameLength),
            colorCategory: FabricColorCategory(rawValue: colorCategory) ?? .gray,
            pattern: FabricPattern(rawValue: pattern) ?? .other,
            price: safeNonNegative(price),
            lengthCm: safeLength,
            widthCm: safeWidth,
            remainingAreaCm2: safeRemaining,
            isDiscarded: isDiscarded,
            notes: clamped(notes, to: BackupLimits.maxNotesLength),
            createdAt: safeTimestamp(createdAt),
            sortOrder: sortOrder
        )
        // Fabric.init 不接收 discardedAt（固定置 nil），这里补回
        fabric.discardedAt = discardedAt.map(safeTimestamp)
        return fabric
    }
}

struct SupplyDTO: Codable {
    var id: UUID
    var name: String
    /// SupplyUnit.rawValue：「米」或「个」
    var unit: String
    var unitPrice: Double
    var stockQuantity: Double
    var notes: String
    var createdAt: Date
    /// SupplyCategory.rawValue：扣子/花边/拉链/松紧带/布衬/填充物/其他
    var category: String
    var photoData: Data?

    init(model: Supply) {
        id = model.id
        name = model.name
        unit = model.unit
        unitPrice = model.unitPrice
        stockQuantity = model.stockQuantity
        notes = model.notes
        createdAt = model.createdAt
        category = model.category
        photoData = model.photoData
    }

    /// 同 FabricDTO：旧版本备份没有 category / photoData key，缺 key 时按「其他」与 nil，
    /// 而不是合成 Decodable 的 keyNotFound 让整份备份导入失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        unit = try c.decode(String.self, forKey: .unit)
        unitPrice = try c.decode(Double.self, forKey: .unitPrice)
        stockQuantity = try c.decode(Double.self, forKey: .stockQuantity)
        notes = try c.decode(String.self, forKey: .notes)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? SupplyCategory.other.rawValue
        photoData = try c.decodeIfPresent(Data.self, forKey: .photoData)
    }

    func makeModel() -> Supply {
        Supply(
            id: id,
            name: clamped(name, to: BackupLimits.maxNameLength),
            unit: SupplyUnit(rawValue: clamped(unit, to: BackupLimits.maxUnitLength)) ?? .piece,
            unitPrice: safeNonNegative(unitPrice),
            stockQuantity: safeNonNegative(stockQuantity),
            notes: clamped(notes, to: BackupLimits.maxNotesLength),
            createdAt: safeTimestamp(createdAt),
            // 未知 rawValue（手改 / 未来新增分类）回退「其他」，与 Supply.categoryValue 一致
            category: SupplyCategory(rawValue: category) ?? .other,
            photoData: safePhoto(photoData)
        )
    }
}

struct WorkDTO: Codable {
    var id: UUID
    var title: String
    var madeAt: Date
    var durationMinutes: Int
    var photoData: Data?
    var notes: String
    /// 用量快照整体按 Codable 编解码，不逐字段展开
    var fabricUsages: [FabricUsage]
    var supplyUsages: [SupplyUsage]
    var createdAt: Date

    init(model: Work) {
        id = model.id
        title = model.title
        madeAt = model.madeAt
        durationMinutes = model.durationMinutes
        photoData = model.photoData
        notes = model.notes
        fabricUsages = model.fabricUsages
        supplyUsages = model.supplyUsages
        createdAt = model.createdAt
    }

    /// 同 FabricDTO：早期版本没有 durationMinutes 字段，缺 key 时按 0，而不是整份备份解码失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        madeAt = try c.decode(Date.self, forKey: .madeAt)
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0
        photoData = try c.decodeIfPresent(Data.self, forKey: .photoData)
        notes = try c.decode(String.self, forKey: .notes)
        fabricUsages = try c.decode([FabricUsage].self, forKey: .fabricUsages)
        supplyUsages = try c.decode([SupplyUsage].self, forKey: .supplyUsages)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }

    func makeModel() -> Work {
        Work(
            id: id,
            title: clamped(title, to: BackupLimits.maxNameLength),
            madeAt: safeMadeAt(madeAt),
            // 负时长 / 超大时长（Int.max）会让列表合计与「用时」显示异常，导入时夹到合理范围
            durationMinutes: safeDurationMinutes(durationMinutes),
            photoData: safePhoto(photoData),
            notes: clamped(notes, to: BackupLimits.maxNotesLength),
            fabricUsages: fabricUsages.map { sanitizedUsage($0) },
            supplyUsages: supplyUsages.map { sanitizedUsage($0) },
            createdAt: safeTimestamp(createdAt)
        )
    }
}

// MARK: - 导入数值清洗

/// 非有限 / 负数一律按 0：备份可能被手改，或由旧版本写出过脏数据
private func safeNonNegative(_ value: Double) -> Double {
    value.isFinite ? max(0, value) : 0
}

/// 制作时长上限按 100 年算（分钟），只为挡住 Int.max 这类会撑破合计与布局的存值
private func safeDurationMinutes(_ minutes: Int) -> Int {
    min(max(0, minutes), 60 * 24 * 365 * 100)
}

private func sanitizedUsage(_ usage: FabricUsage) -> FabricUsage {
    var usage = usage
    usage.fabricName = clamped(usage.fabricName, to: BackupLimits.maxNameLength)
    usage.areaCm2 = safeNonNegative(usage.areaCm2)
    usage.lengthCm = usage.lengthCm.map(safeNonNegative)
    usage.widthCm = usage.widthCm.map(safeNonNegative)
    usage.pricePerCm2 = safeNonNegative(usage.pricePerCm2)
    // 不废弃的行不该带废弃面积；废弃面积也不该是负数 / 非有限值
    usage.discardedAreaCm2 = usage.discardRemaining ? safeNonNegative(usage.discardedAreaCm2) : 0
    return usage
}

private func sanitizedUsage(_ usage: SupplyUsage) -> SupplyUsage {
    var usage = usage
    usage.supplyName = clamped(usage.supplyName, to: BackupLimits.maxNameLength)
    usage.unit = clamped(usage.unit, to: BackupLimits.maxUnitLength)
    usage.quantity = safeNonNegative(usage.quantity)
    usage.unitPrice = safeNonNegative(usage.unitPrice)
    // 实际扣减量不能超过用量（手改备份可能写成负数或超大值，删除作品时会按它回滚库存）
    if let deducted = usage.deductedQuantity {
        usage.deductedQuantity = min(safeNonNegative(deducted), usage.quantity)
    }
    return usage
}

// MARK: - 导入边界（备份是外部输入）

/// 手改 / 损坏 / 恶意备份可能带百万条记录、几十 MB 单张照片或极长文本：这些上限只挡异常输入，
/// 远高于正常个人使用规模（照片入库时已压到长边 1200，约几百 KB）
private enum BackupLimits {
    /// 原始 JSON 字节数（base64 照片占大头），约合 300 多张压缩照片
    static let maxBytes = 128 * 1024 * 1024
    /// 单类记录数
    static let maxRecordsPerSection = 20_000
    /// 三类合计
    static let maxTotalRecords = 40_000
    /// 单个作品的用量行数（布料 + 辅料）：128 MB 内仍可塞几十万行，作品详情逐行渲染会卡；
    /// 正常作品用量 < 100 行，5000 只挡异常输入
    static let maxUsagesPerWork = 5_000
    /// 单张照片字节数：超过就丢弃照片、保留其它字段（截断字节只会得到坏图）
    static let maxPhotoBytes = 8 * 1024 * 1024
    static let maxNameLength = 200
    static let maxNotesLength = 10_000
    static let maxColorNameLength = 50
    static let maxUnitLength = 20
    static let maxColorHexLength = 32
    /// 系统生成的创建 / 废弃 / 导出时间不可能早于 Unix 纪元
    static let earliestTimestamp = Date(timeIntervalSince1970: 0)
    /// 制作日期是用户手填的，允许录旧衣年份，下界比 1970 再放宽，只挡更早的极端值
    static let earliestMadeAt = Date(timeIntervalSince1970: -2_208_988_800)  // 1900-01-01
    /// 上界 = 导入时刻 + 10 年：挡住 9999 年这类会排坏月份分组的值，又不影响计划中的作品
    static let maxFutureOffset: TimeInterval = 10 * 365 * 24 * 60 * 60
}

/// 超长字符串按字符截断（保留前 N 个字符）：布局按行高估算，超长 name / notes 会撑破列表与详情
private func clamped(_ value: String, to limit: Int) -> String {
    value.count > limit ? String(value.prefix(limit)) : value
}

/// 极远未来 / 纪元前的日期会让排序与月份分组排出异常年份，夹到合理范围；合法日期原样返回
private func clampedDate(_ date: Date, earliest: Date) -> Date {
    min(max(date, earliest), Date().addingTimeInterval(BackupLimits.maxFutureOffset))
}

private func safeTimestamp(_ date: Date) -> Date {
    clampedDate(date, earliest: BackupLimits.earliestTimestamp)
}

private func safeMadeAt(_ date: Date) -> Date {
    clampedDate(date, earliest: BackupLimits.earliestMadeAt)
}

/// 单张照片超过阈值就整个丢弃（不截断字节：截断的 JPEG/PNG 无法解码，会变成坏图）
private func safePhoto(_ data: Data?) -> Data? {
    guard let data, data.count <= BackupLimits.maxPhotoBytes else { return nil }
    return data
}

/// 记录数上限：百万条记录在插入 + SwiftData 注册时会耗尽内存（解码前还有字节数上限兜底）
private func validateRecordCounts(_ backup: BujiBackup) throws {
    let total = backup.fabrics.count + backup.supplies.count + backup.works.count
    // 单类超限时报「该类条数」而不是合计：合计可能仍在 40k 内，报合计会让提示里的「N 条 > 上限」自相矛盾
    if let sectionCount = [backup.fabrics.count, backup.supplies.count, backup.works.count].max(),
       sectionCount > BackupLimits.maxRecordsPerSection {
        throw DataTransferError.tooManyRecords(count: sectionCount, limit: BackupLimits.maxRecordsPerSection)
    }
    guard total <= BackupLimits.maxTotalRecords else {
        throw DataTransferError.tooManyRecords(count: total, limit: BackupLimits.maxTotalRecords)
    }
}

/// 单个作品的用量行数上限：字节 / 记录数上限挡不住「一个作品几十万行 usage」，
/// WorkDetailView 逐行 ForEach 会卡死。正常作品用量 < 100 行，超限只可能是手改 / 损坏的备份
private func validateUsageCounts(_ backup: BujiBackup) throws {
    for work in backup.works {
        let count = work.fabricUsages.count + work.supplyUsages.count
        guard count <= BackupLimits.maxUsagesPerWork else {
            throw DataTransferError.tooManyUsages(
                workTitle: clamped(work.title, to: BackupLimits.maxNameLength),
                count: count,
                limit: BackupLimits.maxUsagesPerWork
            )
        }
    }
}

// MARK: - 导出 / 导入

/// 用户可见文案只在这里写一份：`DataTransferViews.showParseError` 与 `localizedDescription` 都取
/// `errorDescription`，避免「128 MB / 40000 条 / 5000 行」这类数字在两个文件各维护一遍后漂移。
enum DataTransferError: Error, LocalizedError {
    /// 顶层 format 不是 "buji-backup"
    case notBujiBackup
    /// 真正的解析失败：不是合法 JSON，或结构 / 日期格式不完整（文件损坏）。大小 / 条数超限不再复用这个 case
    case unreadable
    /// 备份文件来自更高版本的 App，本版本不认识里面的新字段
    case unsupportedVersion(Int)
    /// 原始 JSON 字节数超过上限（解码前就拦下，避免 JSONDecoder 把内存顶爆）
    case backupTooLarge(bytes: Int, limit: Int)
    /// 记录数超过上限：`count` 是触发上限的计数（三类合计，或单类条数），`limit` 是对应上限
    case tooManyRecords(count: Int, limit: Int)
    /// 单个作品的用量行数超过上限（布料 + 辅料），详情逐行渲染会卡
    case tooManyUsages(workTitle: String, count: Int, limit: Int)

    /// 六个 case 全部覆盖，没有 default：以后新增 case 时编译器会强制在这里补文案。
    /// 数字全部来自 case 负载或 `BackupLimits`，不在调用方另写一份上限值
    var errorDescription: String? {
        switch self {
        case .notBujiBackup:
            return "不是布迹的备份文件"
        case .unreadable:
            return "文件无法读取（内容不是合法的布迹备份，可能已损坏）"
        case .unsupportedVersion:
            return "备份来自更新版本的布迹，请先更新 App 再导入"
        case .backupTooLarge(let bytes, let limit):
            return "备份文件过大（\(Self.megabyteText(bytes))，上限 \(Self.megabyteText(limit))），无法导入"
        case .tooManyRecords(let count, let limit):
            return "备份记录过多（\(count) 条，上限 \(limit) 条），无法导入"
        case .tooManyUsages(let workTitle, let count, let limit):
            return "作品『\(workTitle)』的用量行数过多（\(count) 条，上限 \(limit) 条），无法导入"
        }
    }

    /// 字节数按 MiB 显示，整数省略小数：128 MB / 132.4 MB（与预检用的 128 MB 常量同一单位）。
    /// Views 的提示复用同一格式，避免出现「128MB / 128 MB」两种写法
    static func megabyteText(_ bytes: Int) -> String {
        let megabyte = Double(bytes) / 1024 / 1024
        if megabyte == megabyte.rounded() {
            return "\(Int(megabyte)) MB"
        }
        return String(format: "%.1f MB", megabyte)
    }
}

/// 库里已有记录的 id 集合，导入时据此跳过
struct ExistingRecordIDs {
    var fabrics: Set<UUID>
    var supplies: Set<UUID>
    var works: Set<UUID>

    init(fabrics: [Fabric], supplies: [Supply], works: [Work]) {
        self.fabrics = Set(fabrics.map(\.id))
        self.supplies = Set(supplies.map(\.id))
        self.works = Set(works.map(\.id))
    }
}

struct ImportResult {
    /// 实际写入的条数（三类合计）
    var imported: Int
    /// 因 id 已存在而跳过的条数（三类合计）
    var skipped: Int
}

enum DataTransfer {
    /// 调用方（DataTransferViews 的 fileSize 预检）复用的字节上限：与 `parseBackup` 的闸门同一来源，
    /// 避免两处各写一份 128 MB 后一边改了另一边没改
    static let maxBackupBytes = BackupLimits.maxBytes

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// 文件名用：yyyyMMdd-Hmm → 布迹备份-20261204-1430.json
    private static let fileNameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyyMMdd-HHmm"
        return f
    }()

    // MARK: 导出

    static func makeBackup(fabrics: [Fabric], supplies: [Supply], works: [Work]) -> BujiBackup {
        BujiBackup(
            format: BujiBackup.formatIdentifier,
            version: BujiBackup.currentVersion,
            exportedAt: Date(),
            fabrics: fabrics.map { FabricDTO(model: $0) },
            supplies: supplies.map { SupplyDTO(model: $0) },
            works: works.map { WorkDTO(model: $0) }
        )
    }

    /// 编码并写到 temporaryDirectory，返回文件 URL。
    /// 先写新文件、成功后再清理旧文件：写盘失败（磁盘满 / tmp 不可写）时保留上一次的备份，
    /// 不会出现「旧文件先被删掉、新文件又没写成」的双重损失
    static func writeBackupFile(_ backup: BujiBackup, now: Date = Date()) throws -> URL {
        var backup = backup
        backup.exportedAt = now
        let data = try encoder.encode(backup)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("布迹备份-\(fileNameFormatter.string(from: now)).json")
        try data.write(to: url, options: .atomic)
        // 每次分享都在 tmp 留一份（含照片可达几十 MB），长期堆积会占满临时目录；
        // 本次文件落盘成功后再清掉同前缀旧文件，只保留本次这一份
        removeStaleBackupFiles(keeping: url.lastPathComponent)
        return url
    }

    /// 清理 tmp 里由本 App 写出的旧备份（同名前缀 + .json），跳过本次要写的文件名
    private static func removeStaleBackupFiles(keeping fileName: String) {
        let dir = FileManager.default.temporaryDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name != fileName,
                  name.hasPrefix(backupFileNamePrefix),
                  name.hasSuffix(backupFileSuffix)
            else { continue }
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// 导出文件名前缀 / 后缀：清理旧文件时据此识别，别的临时文件一律不动
    private static let backupFileNamePrefix = "布迹备份-"
    private static let backupFileSuffix = ".json"

    // MARK: 导入

    /// 解析并校验：字节超限抛 backupTooLarge（解码前）；format / 版本在 `BujiBackup.init(from:)`
    /// 里读完顶层 key 后立即判断（不合法时不会再解码 DTO），分别抛 notBujiBackup / unsupportedVersion；
    /// 条数超限抛 tooManyRecords / tooManyUsages，其余真解析失败才抛 unreadable
    static func parseBackup(_ data: Data) throws -> BujiBackup {
        // 外部输入第一道闸：超大文件连解码都不做，避免 JSONDecoder 把内存顶爆
        guard data.count <= BackupLimits.maxBytes else {
            throw DataTransferError.backupTooLarge(bytes: data.count, limit: BackupLimits.maxBytes)
        }
        let backup: BujiBackup
        do {
            // M4：只解码一次。init(from:) 先读顶层 format/version，不合法时在构造任何 DTO 之前抛出；
            // 这里只把真正的结构 / 类型错误归为「文件损坏」，保留我们自己抛出的可读错误
            backup = try decoder.decode(BujiBackup.self, from: data)
        } catch let error as DataTransferError {
            throw error
        } catch {
            throw DataTransferError.unreadable
        }
        // 百万条记录会在导入时耗尽内存：解码后先按条数拦一道
        try validateRecordCounts(backup)
        // 单作品用量行数：字节 / 总条数都合规时仍可能有一个作品几十万行，详情渲染会卡
        try validateUsageCounts(backup)
        var sanitized = backup
        // 导出时间只用于展示，不合理值夹回合理区间（导入其它字段不受影响）
        sanitized.exportedAt = safeTimestamp(sanitized.exportedAt)
        return sanitized
    }

    /// 备份里真正会被写入的条数（去掉库里已有和文件内重复的）
    static func newCounts(of backup: BujiBackup, existing: ExistingRecordIDs) -> (fabrics: Int, supplies: Int, works: Int) {
        (
            fabrics: split(backup.fabrics, id: \.id, existing: existing.fabrics).new.count,
            supplies: split(backup.supplies, id: \.id, existing: existing.supplies).new.count,
            works: split(backup.works, id: \.id, existing: existing.works).new.count
        )
    }

    /// 三个实体在同一事务里处理：库里已有同 id 的保持不变、跳过，只插入新的，最后 save。
    /// 不会调用 applyToInventory / revertFromInventory——用量已包含在作品数据里。
    static func importBackup(
        _ backup: BujiBackup,
        into context: ModelContext,
        existing: ExistingRecordIDs
    ) throws -> ImportResult {
        let fabrics = split(backup.fabrics, id: \.id, existing: existing.fabrics)
        let supplies = split(backup.supplies, id: \.id, existing: existing.supplies)
        let works = split(backup.works, id: \.id, existing: existing.works)

        fabrics.new.forEach { context.insert($0.makeModel()) }
        supplies.new.forEach { context.insert($0.makeModel()) }
        works.new.forEach { context.insert($0.makeModel()) }
        try context.save()

        return ImportResult(
            imported: fabrics.new.count + supplies.new.count + works.new.count,
            skipped: fabrics.skipped + supplies.skipped + works.skipped
        )
    }

    /// 按 id 分成「可插入」和「跳过」两组；文件内部重复的 id 也按跳过计，避免触发 unique 属性的 upsert
    private static func split<T>(_ items: [T], id: KeyPath<T, UUID>, existing: Set<UUID>) -> (new: [T], skipped: Int) {
        var seen = Set<UUID>()
        var new: [T] = []
        var skipped = 0
        for item in items {
            let uid = item[keyPath: id]
            if existing.contains(uid) || !seen.insert(uid).inserted {
                skipped += 1
            } else {
                new.append(item)
            }
        }
        return (new, skipped)
    }
}
