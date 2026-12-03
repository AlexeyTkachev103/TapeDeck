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
  private var pickingFolder = false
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
      pickingFolder = (call.arguments as? Bool) == true
      let extensions = ["mp3", "m4a", "m4b", "mp4", "aac", "wav", "wave", "aif", "aiff", "ogg", "oga", "flac", "opus", "weba"]
      let picker: UIDocumentPickerViewController
      if #available(iOS 14.0, *) {
        let types: [UTType] = pickingFolder ? [.folder] : [.audio, .mpeg4Movie] + extensions.compactMap { UTType(filenameExtension: $0) }
        picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
      } else {
        let types = pickingFolder ? ["public.folder"] : ["public.audio", "public.mpeg-4"]
        picker = UIDocumentPickerViewController(documentTypes: types, in: .open)
      }
      picker.allowsMultipleSelection = !pickingFolder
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
    let folder = pickingFolder
    worker.async {
      do {
        let entries: [(String, URL)]
        if folder, let root = urls.first {
          entries = try self.folderEntries(root)
        } else {
          entries = urls.map { ($0.lastPathComponent, $0) }
        }
        DispatchQueue.main.async {
          self.sources = entries.map { $0.1 }
          self.pickerResult = nil
          result(entries.map { $0.0 })
        }
      } catch {
        DispatchQueue.main.async {
          self.pickerResult = nil
          self.release()
          result(self.error(error))
        }
      }
    }
  }

  private func folderEntries(_ root: URL) throws -> [(String, URL)] {
    var entries: [(String, URL)] = []
    try coordinate(root) { folder in
      let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
      var scanError: Error?
      guard let items = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, error in scanError = error; return false }
      ) else { throw ImportError.invalidFile }
      let prefix = folder.standardizedFileURL.pathComponents.count
      for case let file as URL in items {
        let info = try file.resourceValues(forKeys: Set(keys))
        if info.isSymbolicLink == true {
          items.skipDescendants()
          continue
        }
        guard info.isRegularFile == true else { continue }
        let relative = file.standardizedFileURL.pathComponents.dropFirst(prefix)
        let originalURL = relative.reduce(root) { $0.appendingPathComponent($1) }
        let displayPath = ([root.lastPathComponent] + Array(relative)).joined(separator: "/")
        entries.append((displayPath, originalURL))
      }
      if let scanError { throw scanError }
    }
    return entries.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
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
      case .invalidFile: return "The selected file or folder could not be read."
      case .emptyFile: return "The audio file is empty."
      case .tooLarge: return "The audio file exceeds 512 MiB."
      }
    }
  }
}
