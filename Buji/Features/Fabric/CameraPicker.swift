import AVFoundation
import SwiftUI
import UIKit

/// 系统相机（UIImagePickerController 封装）。
/// 设备没有相机时：调用前先用 `CameraPicker.isCameraAvailable` 判断，再决定是否展示拍照入口。
struct CameraPicker: UIViewControllerRepresentable {
    var sourceType: UIImagePickerController.SourceType = .camera
    let onImage: (UIImage) -> Void
    var onCancel: () -> Void = {}

    static var isCameraAvailable: Bool {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return false }
        // 有相机硬件 ≠ 能取景：用户拒绝过相机权限、或被「屏幕使用时间」限制时，
        // 直接 present .camera 只会得到一块黑屏（没有系统提示，也退不出去）。
        // .notDetermined 仍算可用：第一次点「拍照」时由系统弹权限询问。
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            return false
        default:
            return true
        }
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(sourceType) {
            picker.sourceType = sourceType
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            } else {
                parent.onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}
