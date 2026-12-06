import Foundation
import CoreTransferable
import SwiftData
import UniformTypeIdentifiers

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
            name: name,
            photoData: photoData,
            colorHex: colorHex,
            colorName: colorName,
            colorCategory: FabricColorCategory(rawValue: colorCategory) ?? .gray,
            pattern: FabricPattern(rawValue: pattern) ?? .other,
            price: safeNonNegative(price),
            lengthCm: safeLength,
            widthCm: safeWidth,
            remainingAreaCm2: safeRemaining,
            isDiscarded: isDiscarded,
            notes: notes,
            createdAt: createdAt,
            sortOrder: sortOrder
        )
        // Fabric.init 不接收 discardedAt（固定置 nil），这里补回
        fabric.discardedAt = discardedAt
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

    init(model: Supply) {
        id = model.id
        name = model.name
        unit = model.unit
        unitPrice = model.unitPrice
        stockQuantity = model.stockQuantity
        notes = model.notes
        createdAt = model.createdAt
    }

    func makeModel() -> Supply {
        Supply(
            id: id,
            name: name,
            unit: SupplyUnit(rawValue: unit) ?? .piece,
            unitPrice: safeNonNegative(unitPrice),
            stockQuantity: safeNonNegative(stockQuantity),
            notes: notes,
            createdAt: createdAt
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
            title: title,
            madeAt: madeAt,
            // 负时长 / 超大时长（Int.max）会让列表合计与「用时」显示异常，导入时夹到合理范围
            durationMinutes: safeDurationMinutes(durationMinutes),
            photoData: photoData,
            notes: notes,
            fabricUsages: fabricUsages.map { sanitizedUsage($0) },
            supplyUsages: supplyUsages.map { sanitizedUsage($0) },
            createdAt: createdAt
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
    usage.quantity = safeNonNegative(usage.quantity)
    usage.unitPrice = safeNonNegative(usage.unitPrice)
    // 实际扣减量不能超过用量（手改备份可能写成负数或超大值，删除作品时会按它回滚库存）
    if let deducted = usage.deductedQuantity {
        usage.deductedQuantity = min(safeNonNegative(deducted), usage.quantity)
    }
    return usage
}

// MARK: - ShareLink 条目

/// 给 ShareLink 用的 Transferable：用户真正点分享时才把备份编码并写到临时目录，保证拿到的是最新数据
struct BackupFile: Transferable {
    let backup: BujiBackup

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            SentTransferredFile(try DataTransfer.writeBackupFile(item.backup))
        }
    }
}

// MARK: - 导出 / 导入

enum DataTransferError: Error {
    /// 顶层 format 不是 "buji-backup"
    case notBujiBackup
    /// 不是合法 JSON，或结构 / 日期格式不完整
    case unreadable
    /// 备份文件来自更高版本的 App，本版本不认识里面的新字段
    case unsupportedVersion(Int)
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

    /// 只读顶层 format，用来判别是不是本 App 的备份
    private struct FormatProbe: Decodable { var format: String? }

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

    /// 编码并写到 temporaryDirectory，返回文件 URL
    static func writeBackupFile(_ backup: BujiBackup, now: Date = Date()) throws -> URL {
        var backup = backup
        backup.exportedAt = now
        let data = try encoder.encode(backup)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("布迹备份-\(fileNameFormatter.string(from: now)).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: 导入

    /// 解析并校验：format 不对抛 notBujiBackup，版本高于本 App 抛 unsupportedVersion，其它解析失败抛 unreadable
    static func parseBackup(_ data: Data) throws -> BujiBackup {
        guard let probe = try? decoder.decode(FormatProbe.self, from: data) else {
            throw DataTransferError.unreadable
        }
        guard probe.format == BujiBackup.formatIdentifier else {
            throw DataTransferError.notBujiBackup
        }
        let backup: BujiBackup
        do {
            backup = try decoder.decode(BujiBackup.self, from: data)
        } catch {
            throw DataTransferError.unreadable
        }
        // 新版本可能加了字段或改了语义：宁可拒绝，也不要按旧规则导入出一半数据
        guard backup.version <= BujiBackup.currentVersion else {
            throw DataTransferError.unsupportedVersion(backup.version)
        }
        return backup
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
