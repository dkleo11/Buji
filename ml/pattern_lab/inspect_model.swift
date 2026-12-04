import Foundation
import CoreML

// 用法: swift inspect_model.swift <path/to/model.mlpackage> [...]
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    do {
        let compiled = try MLModel.compileModel(at: url)
        defer { try? FileManager.default.removeItem(at: compiled) }
        let model = try MLModel(contentsOf: compiled)
        let d = model.modelDescription
        print("== \(url.lastPathComponent)")
        for (name, inp) in d.inputDescriptionsByName {
            let t: String
            if let img = inp.imageConstraint {
                t = "image \(img.pixelsWide)x\(img.pixelsHigh) fmt=\(img.pixelFormatType)"
            } else if let ma = inp.multiArrayConstraint {
                t = "multiArray shape=\(ma.shape.map { "\($0)" }.joined(separator: "x")) type=\(ma.dataType.rawValue)"
            } else {
                t = "type=\(inp.type)"
            }
            print("  in : \(name) : \(t)")
        }
        for (name, out) in d.outputDescriptionsByName {
            let t: String
            if let ma = out.multiArrayConstraint {
                t = "multiArray shape=\(ma.shape.map { "\($0)" }.joined(separator: "x")) type=\(ma.dataType.rawValue)"
            } else if let img = out.imageConstraint {
                t = "image \(img.pixelsWide)x\(img.pixelsHigh)"
            } else {
                t = "type=\(out.type)"
            }
            print("  out: \(name) : \(t)")
        }
        print("  metadata keys: \(d.metadata.keys.map { $0.rawValue }.sorted())")
    } catch {
        print("!! \(path): \(error)")
    }
}
