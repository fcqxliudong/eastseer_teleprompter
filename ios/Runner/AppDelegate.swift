import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    let channel = FlutterMethodChannel(
      name: "com.eastseer.teleprompter/asset_copy",
      binaryMessenger: messenger
    )

    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "copyAsset":
        guard let args = call.arguments as? [String: Any],
              let assetPath = args["assetPath"] as? String,
              let destPath = args["destPath"] as? String,
              !assetPath.isEmpty, !destPath.isEmpty else {
          result(FlutterError(code: "INVALID_ARGS", message: "assetPath/destPath required", details: nil))
          return
        }
        do {
          try Self.copyAssetStreaming(assetPath: assetPath, destPath: destPath)
          result(true)
        } catch {
          result(FlutterError(code: "COPY_FAILED", message: error.localizedDescription, details: nil))
        }

      case "assetExists":
        guard let args = call.arguments as? [String: Any],
              let assetPath = args["assetPath"] as? String,
              !assetPath.isEmpty else {
          result(FlutterError(code: "INVALID_ARGS", message: "assetPath required", details: nil))
          return
        }
        result(Self.assetExists(assetPath: assetPath))

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func lookupAssetKey(_ assetPath: String) -> String {
    return FlutterDartProject.lookupKey(forAsset: assetPath)
  }

  /// 解析 Flutter 打包进 App 的 asset 物理路径（Debug/Release 目录结构不同）。
  private static func resolveAssetPath(_ assetPath: String) -> String? {
    let key = lookupAssetKey(assetPath)

    if let path = Bundle.main.path(forResource: key, ofType: nil) {
      return path
    }

    let parts = key.split(separator: "/").map(String.init)
    if let filename = parts.last, parts.count > 1 {
      let directory = parts.dropLast().joined(separator: "/")
      if let path = Bundle.main.path(forResource: filename, ofType: nil, inDirectory: directory) {
        return path
      }
    }

    let bundlePath = Bundle.main.bundlePath
    let candidates = [
      "\(bundlePath)/\(key)",
      "\(bundlePath)/Frameworks/App.framework/\(key)",
      "\(bundlePath)/Frameworks/App.framework/flutter_assets/\(assetPath)",
    ]
    for candidate in candidates {
      if FileManager.default.fileExists(atPath: candidate) {
        return candidate
      }
    }
    return nil
  }

  private static func assetExists(assetPath: String) -> Bool {
    return resolveAssetPath(assetPath) != nil
  }

  private static func copyAssetStreaming(assetPath: String, destPath: String) throws {
    guard let sourcePath = resolveAssetPath(assetPath) else {
      throw NSError(
        domain: "AssetCopy",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Asset not found: \(assetPath)"]
      )
    }

    let destURL = URL(fileURLWithPath: destPath)
    let parentDir = destURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

    if FileManager.default.fileExists(atPath: destPath) {
      try FileManager.default.removeItem(atPath: destPath)
    }

    guard let input = InputStream(fileAtPath: sourcePath) else {
      throw NSError(
        domain: "AssetCopy",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Cannot open source: \(sourcePath)"]
      )
    }
    guard let output = OutputStream(url: destURL, append: false) else {
      throw NSError(
        domain: "AssetCopy",
        code: 3,
        userInfo: [NSLocalizedDescriptionKey: "Cannot open destination: \(destPath)"]
      )
    }

    input.open()
    output.open()
    defer {
      input.close()
      output.close()
    }

    let bufferSize = 512 * 1024
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }

    while input.hasBytesAvailable {
      let read = input.read(buffer, maxLength: bufferSize)
      if read < 0 {
        throw NSError(
          domain: "AssetCopy",
          code: 4,
          userInfo: [NSLocalizedDescriptionKey: "Read failed"]
        )
      }
      if read == 0 { break }
      var written = 0
      while written < read {
        let w = output.write(buffer.advanced(by: written), maxLength: read - written)
        if w < 0 {
          throw NSError(
            domain: "AssetCopy",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Write failed"]
          )
        }
        written += w
      }
    }
  }
}
