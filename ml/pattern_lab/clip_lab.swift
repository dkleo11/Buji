import Foundation
import CoreML
import Vision

// 用法:
//   swift clip_lab.swift images --model <mlpkg> --dataset <dir> --out <jsonl> [--crop centerCrop|scaleFit]
//   swift clip_lab.swift text   --model <mlpkg> --tokens <json> --out <jsonl>
//   swift clip_lab.swift one    --model <mlpkg> --image <file>   (打印向量前 8 维 + 范数, 调试用)

struct CLI {
    var args: [String: String] = [:]
    var positional: [String] = []
    init(_ raw: [String]) {
        var i = 0
        while i < raw.count {
            let a = raw[i]
            if a.hasPrefix("--") {
                let key = String(a.dropFirst(2))
                if i + 1 < raw.count && !raw[i + 1].hasPrefix("--") { args[key] = raw[i + 1]; i += 2; continue }
                args[key] = "1"; i += 1
            } else { positional.append(a); i += 1 }
        }
    }
    func get(_ k: String) -> String { args[k] ?? "" }
}

func loadCompiled(_ path: String) throws -> (MLModel, URL) {
    let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: path))
    let cfg = MLModelConfiguration()
    cfg.computeUnits = .cpuAndNeuralEngine
    return (try MLModel(contentsOf: compiled, configuration: cfg), compiled)
}

func floats(_ arr: MLMultiArray) -> [Float] {
    if arr.dataType == .float32 {
        return Array(UnsafeBufferPointer(start: arr.dataPointer.assumingMemoryBound(to: Float.self), count: arr.count))
    }
    var out = [Float](); out.reserveCapacity(arr.count)
    for i in 0..<arr.count { out.append(Float(truncating: arr[i])) }
    return out
}

func embedImage(_ model: VNCoreMLModel, url: URL, crop: VNImageCropAndScaleOption) throws -> [Float] {
    let req = VNCoreMLRequest(model: model)
    req.imageCropAndScaleOption = crop
    let handler = VNImageRequestHandler(url: url, options: [:])
    try handler.perform([req])
    guard let obs = req.results?.first as? VNCoreMLFeatureValueObservation,
          let arr = obs.featureValue.multiArrayValue else { throw NSError(domain: "lab", code: 1) }
    return floats(arr)
}

func jsonLine(_ obj: [String: Any]) -> String {
    let d = try! JSONSerialization.data(withJSONObject: obj)
    return String(data: d, encoding: .utf8)!
}

let cli = CLI(Array(CommandLine.arguments.dropFirst()))
let mode = cli.positional.first ?? ""
do {
    switch mode {
    case "images":
        let (model, compiled) = try loadCompiled(cli.get("model")); defer { try? FileManager.default.removeItem(at: compiled) }
        let vnModel = try VNCoreMLModel(for: model)
        let crop: VNImageCropAndScaleOption = cli.get("crop") == "scaleFit" ? .scaleFit : .centerCrop
        let fm = FileManager.default
        let dsURL = URL(fileURLWithPath: cli.get("dataset"))
        var out = ""
        for cls in try fm.contentsOfDirectory(atPath: cli.get("dataset")).sorted() {
            let dir = dsURL.appendingPathComponent(cls)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            for f in try fm.contentsOfDirectory(atPath: dir.path).sorted() where f.lowercased().hasSuffix(".jpg") || f.lowercased().hasSuffix(".jpeg") || f.lowercased().hasSuffix(".png") {
                let url = dir.appendingPathComponent(f)
                let emb = try embedImage(vnModel, url: url, crop: crop)
                out += jsonLine(["cls": cls, "file": f, "emb": emb]) + "\n"
            }
        }
        try out.write(toFile: cli.get("out"), atomically: true, encoding: .utf8)
        print("wrote \(out.split(separator: "\n").count) image embeddings -> \(cli.get("out")) [crop=\(crop == .scaleFit ? "scaleFit" : "centerCrop")]")

    case "text":
        let (model, compiled) = try loadCompiled(cli.get("model")); defer { try? FileManager.default.removeItem(at: compiled) }
        let data = try Data(contentsOf: URL(fileURLWithPath: cli.get("tokens")))
        let items = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        var out = ""
        for it in items {
            let toks = (it["tokens"] as! [NSNumber]).map { Int32(truncating: $0) }
            let arr = try MLMultiArray(shape: [1, 77], dataType: .int32)
            for (i, t) in toks.enumerated() { arr[[0, i] as [NSNumber]] = NSNumber(value: t) }
            let inp = try MLDictionaryFeatureProvider(dictionary: ["text": arr])
            let res = try model.prediction(from: inp)
            let emb = floats(res.featureValue(for: "final_emb_1")!.multiArrayValue!)
            out += jsonLine(["id": it["id"] as! String, "emb": emb]) + "\n"
        }
        try out.write(toFile: cli.get("out"), atomically: true, encoding: .utf8)
        print("wrote \(items.count) text embeddings -> \(cli.get("out"))")

    case "one":
        let (model, compiled) = try loadCompiled(cli.get("model")); defer { try? FileManager.default.removeItem(at: compiled) }
        let vnModel = try VNCoreMLModel(for: model)
        let t0 = Date()
        let emb = try embedImage(vnModel, url: URL(fileURLWithPath: cli.get("image")), crop: .centerCrop)
        let norm = sqrt(emb.reduce(0) { $0 + $1 * $1 })
        print("dim=\(emb.count) norm=\(norm) first8=\(emb.prefix(8)) ms=\(Date().timeIntervalSince(t0) * 1000)")

    default:
        print("modes: images | text | one")
    }
} catch {
    print("ERROR: \(error)")
    exit(1)
}
