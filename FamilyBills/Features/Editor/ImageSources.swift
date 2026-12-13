import SwiftUI
import PhotosUI
import UIKit

// 任务 B2 · 识别行的三个图片来源：相册选图（PhotosPicker）、拍照（UIImagePickerController）、剪贴板读取（UIPasteboard）。
// 对应 Web 端 EntryEditor.vue 的识别截图 / 拍照 / 粘贴识别入口。

/// 相册选图按钮「识别截图」：选中图片读出 Data 后回调（识别由调用方接手）
@MainActor struct PhotoPickerButton: View {
    var label: String = "识别截图"
    var systemImage: String = "doc.viewfinder"
    var disabled = false
    let onImage: (Data) -> Void
    @State private var selection: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $selection, matching: .images) {
            Label(label, systemImage: systemImage)
                .font(.footnote)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(Capsule().fill(Theme.primarySoft))
                .foregroundStyle(Theme.primary)
        }
        .disabled(disabled)
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    onImage(data)
                }
            }
        }
    }
}

/// 相机包装（UIImagePickerController，sourceType = .camera）。
/// Representable 包装结构体按 04 规则 11 例外不加 @MainActor；Coordinator 同理
/// （Coordinator 放在结构体外，避免嵌套 init 干扰成员构造器推断）。
struct CameraPicker: UIViewControllerRepresentable {
    /// 拍到的照片（JPEG 原始质量）；取消回调由调用方负责收起相机
    let onImage: (Data) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> CameraPickerCoordinator {
        CameraPickerCoordinator(picker: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
}

/// CameraPicker 的委托：拍完回传图片 / 上报取消（UIImagePickerControllerDelegate 为主线程协议）
final class CameraPickerCoordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let picker: CameraPicker

    init(picker: CameraPicker) {
        self.picker = picker
    }

    @MainActor
    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        guard let image = info[.originalImage] as? UIImage else {
            // 没取到原图（系统偶发只回元数据）：按取消收场，相机页不再挂死
            self.picker.onCancel()
            return
        }
        // 全尺寸照片转 JPEG 要上百毫秒，挪到后台；回到主线程再交给调用方
        Task { @MainActor in
            if let data = await ImageCompression.jpegDataInBackground(image) {
                self.picker.onImage(data)
            } else {
                // JPEG 压缩失败同样按取消收场
                self.picker.onCancel()
            }
        }
    }

    @MainActor
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        self.picker.onCancel()
    }
}

/// 「拍照」按钮：设备有相机才显示（由调用方用 isCameraAvailable 判断是否渲染）
@MainActor struct CameraButton: View {
    var disabled = false
    let onImage: (Data) -> Void
    @State private var showCamera = false

    var body: some View {
        Button {
            showCamera = true
        } label: {
            Label("拍照", systemImage: "camera")
                .font(.footnote)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(Capsule().fill(Theme.primarySoft))
                .foregroundStyle(Theme.primary)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker(
                onImage: { data in
                    showCamera = false
                    onImage(data)
                },
                onCancel: { showCamera = false }
            )
        }
    }

    /// 设备是否有可用相机
    static var isCameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }
}

/// 「粘贴识别」按钮：程序化读取剪贴板里的图片（iOS 无键盘 paste 事件的可靠路径）
@MainActor struct PasteboardReader: View {
    let app: AppModel
    var disabled = false
    let onImage: (Data) -> Void

    var body: some View {
        Button {
            Task { await readPasteboard() }
        } label: {
            Label("粘贴识别", systemImage: "doc.on.clipboard")
                .font(.footnote)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(Capsule().fill(Theme.primarySoft))
                .foregroundStyle(Theme.primary)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func readPasteboard() async {
        guard UIPasteboard.general.hasImages, let image = UIPasteboard.general.image else {
            app.toast.show("剪贴板里没有图片，请先截图再试")
            return
        }
        // 截图转 JPEG 要几十毫秒，挪到后台
        guard let data = await ImageCompression.jpegDataInBackground(image) else {
            app.toast.show("剪贴板里的图片无法读取，请重新截图再试")
            return
        }
        onImage(data)
    }
}
