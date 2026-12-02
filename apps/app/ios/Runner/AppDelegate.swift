import Flutter
import Photos
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let externalRootsPlugin = ExternalRootsBridgePlugin()
  private let nativePdfPlugin = NativePdfBridgePlugin()
  private let nativeArchivePlugin = NativeArchiveBridgePlugin()
  private let smbPlugin = SmbBridgePlugin()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    externalRootsPlugin.register(with: engineBridge.applicationRegistrar.messenger())
    nativePdfPlugin.register(with: engineBridge.applicationRegistrar.messenger())
    nativeArchivePlugin.register(with: engineBridge.applicationRegistrar.messenger())
    smbPlugin.register(with: engineBridge.applicationRegistrar.messenger())
    let channel = FlutterMethodChannel(
      name: "komganative/device",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "wakelock":
        let args = call.arguments as? [String: Any]
        let enabled = (args?["enabled"] as? Bool) ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
          result(nil)
        }
      case "eink":
        result(["isEink": false, "vendor": "apple"])
      case "saveImage":
        self?.handleSaveImage(call: call, result: result)
      case "transcodeCover":
        self?.handleTranscodeCover(call: call, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let updaterChannel = FlutterMethodChannel(
      name: "yomu/app_updater",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    updaterChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "canInstallApk":
        result(false)
      case "getSupportedAbis":
        result([String]())
      case "installApk":
        result(FlutterError(code: "UNSUPPORTED", message: "APK install is Android-only", details: nil))
      case "openExternalUrl":
        let args = call.arguments as? [String: Any]
        guard
          let rawUrl = args?["url"] as? String,
          let url = URL(string: rawUrl),
          let scheme = url.scheme?.lowercased(),
          scheme == "https" || scheme == "http"
        else {
          result(false)
          return
        }
        DispatchQueue.main.async {
          UIApplication.shared.open(url, options: [:]) { opened in
            result(opened)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handleTranscodeCover(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let typedBytes = args["bytes"] as? FlutterStandardTypedData,
      !typedBytes.data.isEmpty
    else {
      result(nil)
      return
    }
    let targetWidth = max(1, (args["targetWidth"] as? Int) ?? 360)
    let quality = min(max((args["quality"] as? Int) ?? 78, 1), 100)
    let cropWide = (args["cropWideWraparound"] as? Bool) ?? true
    let cropRight = (args["cropRightHalf"] as? Bool) ?? false
    let rawData = typedBytes.data

    DispatchQueue.global(qos: .userInitiated).async {
      guard let image = UIImage(data: rawData), let cgImage = image.cgImage else {
        DispatchQueue.main.async { result(nil) }
        return
      }
      let rawW = cgImage.width
      let rawH = cgImage.height
      guard rawW > 0, rawH > 0 else {
        DispatchQueue.main.async { result(nil) }
        return
      }

      var workingCg = cgImage
      if cropWide && (Double(rawW) / Double(rawH)) > 1.35 && rawW > 2 {
        let cropW = max(1, min(rawW, Int((Double(rawW) * 0.48).rounded())))
        let originX = cropRight ? max(0, rawW - cropW) : 0
        let rect = CGRect(x: originX, y: 0, width: cropW, height: rawH)
        if let cropped = cgImage.cropping(to: rect) {
          workingCg = cropped
        }
      }

      let curW = workingCg.width
      let curH = workingCg.height
      let outW = min(curW, targetWidth)
      let outH = max(1, Int((Double(curH) * Double(outW) / Double(curW)).rounded()))
      let size = CGSize(width: outW, height: outH)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      format.opaque = true
      let renderer = UIGraphicsImageRenderer(size: size, format: format)
      let rendered = renderer.image { ctx in
        UIColor.white.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        UIImage(cgImage: workingCg).draw(in: CGRect(origin: .zero, size: size))
      }
      guard let jpeg = rendered.jpegData(compressionQuality: CGFloat(quality) / 100.0), !jpeg.isEmpty else {
        DispatchQueue.main.async { result(nil) }
        return
      }
      DispatchQueue.main.async {
        result([
          "bytes": FlutterStandardTypedData(bytes: jpeg),
          "format": "jpeg",
        ])
      }
    }
  }

  private func handleSaveImage(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let typedBytes = args["bytes"] as? FlutterStandardTypedData,
      !typedBytes.data.isEmpty
    else {
      result(FlutterError(code: "IO_ERROR", message: "Empty image bytes", details: nil))
      return
    }
    let rawName = (args["fileName"] as? String) ?? "yomu-page.png"
    let cleanName = (rawName as NSString).lastPathComponent
    let fileName = cleanName.isEmpty ? "yomu-page.png" : cleanName
    let imageData = typedBytes.data

    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "PERMISSION_DENIED",
              message: "Photo library add permission denied",
              details: nil
            )
          )
        }
        return
      }
      PHPhotoLibrary.shared().performChanges({
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = fileName
        let request = PHAssetCreationRequest.forAsset()
        request.addResource(with: .photo, data: imageData, options: options)
      }) { success, error in
        DispatchQueue.main.async {
          if success {
            result(["location": "Photos"])
          } else {
            result(
              FlutterError(
                code: "IO_ERROR",
                message: error?.localizedDescription ?? "Failed to save image",
                details: nil
              )
            )
          }
        }
      }
    }
  }
}
