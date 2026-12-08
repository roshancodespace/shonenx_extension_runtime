import Flutter
import UIKit

@objc(ShonenxExtensionRuntimePlugin)
public final class ShonenxExtensionRuntimePlugin: NSObject, FlutterPlugin {
  private var vmRequested = false

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "extension_framework/ios_jvm",
      binaryMessenger: registrar.messenger()
    )
    let instance = ShonenxExtensionRuntimePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    EmbeddedJvmSetLogHandler { lines in
      channel.invokeMethod("log", arguments: lines)
    }
    instance.observeApplicationLifecycle()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      vmRequested = true
      EmbeddedJvmStart(Self.stringArg(call, "logDirectory")) { error in
        Self.finish(result, error: error, ok: nil)
      }

    case "load":
      guard let jarPath = Self.stringArg(call, "jarPath") else {
        result(Self.invalidArgs("jarPath"))
        return
      }
      vmRequested = true
      EmbeddedJvmLoad(jarPath) { error in
        Self.finish(result, error: error, ok: nil)
      }

    case "call":
      guard
        let jarPath = Self.stringArg(call, "jarPath"),
        let request = Self.stringArg(call, "request")
      else {
        result(Self.invalidArgs("jarPath/request"))
        return
      }
      EmbeddedJvmCall(jarPath, request) { response, error in
        if let error {
          result(Self.flutterError("CALL_ERROR", error))
        } else {
          result(response)
        }
      }

    case "unload":
      guard let jarPath = Self.stringArg(call, "jarPath") else {
        result(Self.invalidArgs("jarPath"))
        return
      }
      EmbeddedJvmUnload(jarPath) { error in
        Self.finish(result, error: error, ok: nil)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func observeApplicationLifecycle() {
    NotificationCenter.default.addObserver(
      self, selector: #selector(applicationDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification, object: nil
    )
    NotificationCenter.default.addObserver(
      self, selector: #selector(applicationDidBecomeActive),
      name: UIApplication.didBecomeActiveNotification, object: nil
    )
  }

  @objc private func applicationDidEnterBackground() {
    guard vmRequested else { return }
    EmbeddedJvmPause { _ in }
  }

  @objc private func applicationDidBecomeActive() {
    guard vmRequested else { return }
    EmbeddedJvmResume { _ in }
  }

  private static func stringArg(_ call: FlutterMethodCall, _ key: String) -> String? {
    (call.arguments as? [String: Any])?[key] as? String
  }

  private static func invalidArgs(_ field: String) -> FlutterError {
    FlutterError(code: "INVALID_ARGS", message: "Missing \(field)", details: nil)
  }

  private static func flutterError(_ code: String, _ error: NSError) -> FlutterError {
    FlutterError(code: code, message: error.localizedDescription, details: nil)
  }

  private static func finish(_ result: @escaping FlutterResult, error: NSError?, ok: Any?) {
    if let error {
      result(flutterError("EMBEDDED_JVM_ERROR", error))
    } else {
      result(ok)
    }
  }
}
