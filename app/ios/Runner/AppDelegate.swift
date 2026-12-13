import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var speech: SpeechBridge?
  private var live: LiveBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Pontes de fala e da ligação, as mesmas do Mac (macos/Runner/MainFlutterWindow.swift).
    let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "MultuaBridges")!.messenger()
    speech = SpeechBridge(messenger: messenger)
    live = LiveBridge(messenger: messenger)
  }
}
