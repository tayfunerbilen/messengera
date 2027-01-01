import AVFoundation
import SwiftUI

extension View {
    /// The camera of iOS over the whole screen. Asks for the permission first, and says so when it was denied.
    func camera(isPresented: Binding<Bool>, onPhoto: @escaping (UIImage) -> Void) -> some View { modifier(CameraCover(isAsked: isPresented, onPhoto: onPhoto)) }
}

enum Camera {
    @MainActor static var isThere: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
}

private struct CameraCover: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Binding var isAsked: Bool
    let onPhoto: (UIImage) -> Void
    @State private var isOpen = false
    @State private var isDenied = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isAsked) {
                guard isAsked else { return }
                isAsked = false
                Task { if await AVCaptureDevice.requestAccess(for: .video) { isOpen = true } else { isDenied = true } }
            }
            .fullScreenCover(isPresented: $isOpen) { CameraPicker(onPhoto: onPhoto).ignoresSafeArea() }
            .onChange(of: model.chatRequests) { isOpen = false }
            .alert("Camera is off", isPresented: $isDenied) {
                Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Allow camera access so you can take photos.")
            }
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onPhoto: (UIImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) { context.coordinator.picker = self }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var picker: CameraPicker
        init(_ picker: CameraPicker) { self.picker = picker }

        func imagePickerController(_ c: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { picker.onPhoto(image) }
            picker.dismiss()
        }
        func imagePickerControllerDidCancel(_ c: UIImagePickerController) { picker.dismiss() }
    }
}
