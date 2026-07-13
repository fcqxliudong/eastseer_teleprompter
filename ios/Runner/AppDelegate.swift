import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var volumeScrollHandler: VolumeScrollHandler?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()

    // 蓝牙翻页器在 iOS 上发送的是音量加/减指令。iOS 不会把音量键当作键盘事件派发给
    // Flutter，只会调系统音量，因此需要原生拦截音量变化并转成翻页事件（与 Android 对齐）。
    let invokeChannel = FlutterMethodChannel(
      name: "com.eastseer.teleprompter/hardware_scroll_invoke",
      binaryMessenger: messenger
    )
    let handler = VolumeScrollHandler(invokeChannel: invokeChannel)
    volumeScrollHandler = handler

    let scrollControlChannel = FlutterMethodChannel(
      name: "com.eastseer.teleprompter/hardware_scroll_control",
      binaryMessenger: messenger
    )
    scrollControlChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "setEnabled":
        let enabled = (call.arguments as? [String: Any])?["enabled"] as? Bool ?? false
        handler.setEnabled(enabled)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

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

import AVFoundation
import MediaPlayer

/// 通过监听系统音量变化把蓝牙翻页器的音量键转成翻页事件。
///
/// 原理：
/// 1. 激活 `AVAudioSession` 并 KVO 观察 `outputVolume`。
/// 2. 在窗口里放一个隐藏的 `MPVolumeView`，抑制系统的音量 HUD。
/// 3. 每次检测到音量变化即判断方向（升=up / 降=down）并转发给 Flutter，
///    然后把音量复位到中间值 0.5，保证上下都有调节空间。
final class VolumeScrollHandler: NSObject {
  private let invokeChannel: FlutterMethodChannel
  private let audioSession = AVAudioSession.sharedInstance()
  private let baselineVolume: Float = 0.5

  private var enabled = false
  private var isObserving = false
  private var suppressingReset = false
  private var volumeView: MPVolumeView?

  init(invokeChannel: FlutterMethodChannel) {
    self.invokeChannel = invokeChannel
    super.init()
  }

  func setEnabled(_ shouldEnable: Bool) {
    if shouldEnable {
      start()
    } else {
      stop()
    }
  }

  private func start() {
    guard !enabled else { return }
    enabled = true

    do {
      // mixWithOthers 避免打断用户正在播放的音频。
      try audioSession.setCategory(.playback, options: [.mixWithOthers])
      try audioSession.setActive(true)
    } catch {
      NSLog("[HardwareScroll] AVAudioSession 激活失败: \(error.localizedDescription)")
    }

    installVolumeView()
    resetVolumeToBaseline()

    if !isObserving {
      audioSession.addObserver(
        self,
        forKeyPath: "outputVolume",
        options: [.old, .new],
        context: nil
      )
      isObserving = true
    }
    NSLog("[HardwareScroll] iOS 音量键拦截已开启")
  }

  private func stop() {
    guard enabled else { return }
    enabled = false

    if isObserving {
      audioSession.removeObserver(self, forKeyPath: "outputVolume")
      isObserving = false
    }

    volumeView?.removeFromSuperview()
    volumeView = nil

    do {
      try audioSession.setActive(false, options: [.notifyOthersOnDeactivation])
    } catch {
      NSLog("[HardwareScroll] AVAudioSession 关闭失败: \(error.localizedDescription)")
    }
    NSLog("[HardwareScroll] iOS 音量键拦截已关闭")
  }

  private func installVolumeView() {
    guard volumeView == nil, let window = keyWindow() else { return }
    // 放到屏幕外，仅用于抑制系统音量 HUD。
    let view = MPVolumeView(frame: CGRect(x: -4000, y: -4000, width: 1, height: 1))
    view.alpha = 0.001
    view.isUserInteractionEnabled = false
    window.addSubview(view)
    volumeView = view
  }

  private func keyWindow() -> UIWindow? {
    return UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow } ?? UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first
  }

  private func resetVolumeToBaseline() {
    setSystemVolume(baselineVolume)
  }

  private func setSystemVolume(_ value: Float) {
    guard let slider = volumeView?.subviews.compactMap({ $0 as? UISlider }).first else {
      return
    }
    suppressingReset = true
    DispatchQueue.main.async {
      slider.value = value
      // 给 KVO 回调一点时间后再解除抑制，避免复位本身被当成翻页。
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
        self.suppressingReset = false
      }
    }
  }

  override func observeValue(
    forKeyPath keyPath: String?,
    of object: Any?,
    change: [NSKeyValueChangeKey: Any]?,
    context: UnsafeMutableRawPointer?
  ) {
    guard enabled, keyPath == "outputVolume" else { return }
    guard !suppressingReset else { return }

    let newValue = (change?[.newKey] as? Float) ?? audioSession.outputVolume
    let oldValue = (change?[.oldKey] as? Float) ?? baselineVolume
    if abs(newValue - oldValue) < 0.0001 { return }

    let direction = newValue > oldValue ? "up" : "down"
    DispatchQueue.main.async {
      self.invokeChannel.invokeMethod("pageScroll", arguments: direction)
    }
    resetVolumeToBaseline()
  }

  deinit {
    if isObserving {
      audioSession.removeObserver(self, forKeyPath: "outputVolume")
    }
  }
}
