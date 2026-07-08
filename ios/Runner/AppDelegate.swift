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

    let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AssetCopyPlugin")!
    let channel = FlutterMethodChannel(
      name: "com.eastseer.teleprompter/asset_copy",
      binaryMessenger: registrar.messenger()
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

  private static func assetExists(assetPath: String) -> Bool {
    let key = lookupAssetKey(assetPath)
    return Bundle.main.path(forResource: key, ofType: nil) != nil
  }

  private static func copyAssetStreaming(assetPath: String, destPath: String) throws {
    let key = lookupAssetKey(assetPath)
    guard let sourcePath = Bundle.main.path(forResource: key, ofType: nil) else {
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
