import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private let tapeFiles = TapeDeckFiles()

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TapeDeckFiles") {
      let channel = FlutterMethodChannel(name: "tapedeck/ios_files", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [weak self] call, result in
        self?.tapeFiles.handle(call, result: result)
      }
    }
  }
}

/// Keep Files access scoped to the current import. A path alone does not grant
/// Dart access to files provided by iCloud Drive or another Files provider.
private final class TapeDeckFiles: NSObject, UIDocumentPickerDelegate {
  private var pickerResult: FlutterResult?
  private var sources: [URL] = []
  private var scopes: [URL] = []
  private let worker = DispatchQueue(label: "tapedeck.files", qos: .userInitiated)

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "buildVersion":
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
      result(version.map { "\($0) (build \(build ?? "?"))" })
    case "pickAudio":
      guard pickerResult == nil, sources.isEmpty, let presenter = presenter() else {
        result(FlutterError(code: "picker_unavailable", message: "Could not open Files.", details: nil))
        return
      }
      let extensions = ["mp3", "m4a", "m4b", "mp4", "aac", "wav", "wave", "aif", "aiff", "ogg", "oga", "flac", "opus", "weba"]
      let picker: UIDocumentPickerViewController
      if #available(iOS 14.0, *) {
        let types: [UTType] = [.audio, .mpeg4Movie] + extensions.compactMap { UTType(filenameExtension: $0) }
        picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
      } else {
        picker = UIDocumentPickerViewController(documentTypes: ["public.audio", "public.mpeg-4"], in: .open)
      }
      picker.allowsMultipleSelection = true
      picker.delegate = self
      pickerResult = result
      presenter.present(picker, animated: true)
    case "copyAudio":
      guard let args = call.arguments as? [String: Any],
        let id = args["id"] as? Int, sources.indices.contains(id),
        let path = args["destination"] as? String,
        let maxBytes = args["maxBytes"] as? Int
      else {
        result(FlutterError(code: "invalid_file", message: "The selected file is no longer available.", details: nil))
        return
      }
      let source = sources[id]
      let destination = URL(fileURLWithPath: path)
      worker.async {
        do {
          try self.coordinate(source) { readable in
            let info = try readable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ImportError.invalidFile }
            guard let size = info.fileSize, size > 0 else { throw ImportError.emptyFile }
            guard size <= maxBytes else { throw ImportError.tooLarge }
            try FileManager.default.copyItem(at: readable, to: destination)
          }
          DispatchQueue.main.async { result(nil) }
        } catch {
          DispatchQueue.main.async { result(self.error(error)) }
        }
      }
    case "releaseAudio":
      release()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pickerResult?(nil)
    pickerResult = nil
    release()
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pickerResult else { return }
    guard !urls.isEmpty else {
      documentPickerWasCancelled(controller)
      return
    }
    scopes = urls.filter { $0.startAccessingSecurityScopedResource() }
    sources = urls
    pickerResult = nil
    result(urls.map { $0.lastPathComponent })
  }

  private func coordinate(_ url: URL, action: @escaping (URL) throws -> Void) throws {
    var coordinatorError: NSError?
    var operationError: Error?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readable in
      do { try action(readable) } catch { operationError = error }
    }
    if let coordinatorError { throw coordinatorError }
    if let operationError { throw operationError }
  }

  private func release() {
    sources = []
    scopes.forEach { $0.stopAccessingSecurityScopedResource() }
    scopes = []
  }

  private func presenter() -> UIViewController? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .flatMap { $0.windows }
    var controller = windows.first { $0.isKeyWindow }?.rootViewController
    while let presented = controller?.presentedViewController { controller = presented }
    return controller
  }

  private func error(_ error: Error) -> FlutterError {
    FlutterError(code: "file_error", message: error.localizedDescription, details: nil)
  }

  private enum ImportError: LocalizedError {
    case invalidFile, emptyFile, tooLarge

    var errorDescription: String? {
      switch self {
      case .invalidFile: return "The selected file could not be read."
      case .emptyFile: return "The audio file is empty."
      case .tooLarge: return "The audio file exceeds 512 MiB."
      }
    }
  }
}
