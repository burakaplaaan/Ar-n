import ActivityKit
import Flutter
import CoreLocation
import UIKit
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var compassStreamHandler: ArinCompassStreamHandler?

  // Şehir değişimi arka plan kontrolü: BGTaskScheduler kimliği Info.plist'teki
  // `BGTaskSchedulerPermittedIdentifiers` ile ve Dart tarafındaki
  // `BackgroundLocationTask.taskId` ile birebir aynı olmalı. Frekans yalnızca
  // bir öneridir — iOS gerçek çalıştırma sıklığına kullanım alışkanlığına göre
  // kendi karar verir.
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: "com.arin.arin.locationSync",
      frequency: NSNumber(value: 3 * 60 * 60)
    )
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()

    // ─────────────────────────────────────────────────────────────────
    // Keşfet derin Stories paylaşım kanalı.
    //
    // Genel paylaşım (share sheet) artık Flutter tarafında `share_plus`
    // ile yapılıyor. Bu kanal sadece:
    //   • shareToInstagramStories — instagram-stories://share URL scheme
    //     + com.instagram.sharedSticker.backgroundImage pasteboard item
    //   • shareToFacebookStories  — facebook-stories://share URL scheme
    //
    // Info.plist → LSApplicationQueriesSchemes içinde
    // "instagram-stories" ve "facebook-stories" tanımlı olmalı;
    // aksi halde canOpenURL her zaman false döner.
    // ─────────────────────────────────────────────────────────────────
    let storiesChannel = FlutterMethodChannel(
      name: "com.arin.arin/kesfet_share",
      binaryMessenger: messenger
    )
    storiesChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "shareToInstagramStories":
        guard let path = call.arguments as? String, !path.isEmpty else {
          result(FlutterError(code: "bad_args", message: "path missing", details: nil))
          return
        }
        Self.openStoriesUrl(
          path: path,
          scheme: "instagram-stories",
          stickerKey: "com.instagram.sharedSticker.backgroundImage",
          result: result
        )
      case "shareToFacebookStories":
        guard let args = call.arguments as? [String: Any],
              let path = args["path"] as? String, !path.isEmpty else {
          result(FlutterError(code: "bad_args", message: "path missing", details: nil))
          return
        }
        let appId = (args["appId"] as? String) ?? ""
        Self.openStoriesUrl(
          path: path,
          scheme: "facebook-stories",
          stickerKey: "com.facebook.sharedSticker.backgroundImage",
          appId: appId,
          result: result
        )
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Üyelik teklifinin Dinamik Ada / kilit ekranı geri sayımı.
    let offerActivityChannel = FlutterMethodChannel(
      name: "com.arin.arin/offer_activity",
      binaryMessenger: messenger
    )
    offerActivityChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "start":
        guard let args = call.arguments as? [String: Any] else {
          result(FlutterError(code: "bad_args", message: "args missing", details: nil))
          return
        }
        if #available(iOS 16.2, *) {
          ArinOfferActivityManager.start(args: args)
        }
        result(nil)
      case "end":
        if #available(iOS 16.2, *) {
          ArinOfferActivityManager.endAll()
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let compassHandler = ArinCompassStreamHandler()
    compassStreamHandler = compassHandler
    FlutterEventChannel(
      name: "com.arin.arin/rotation_compass",
      binaryMessenger: messenger
    ).setStreamHandler(compassHandler)

    let carPlayChannel = FlutterMethodChannel(
      name: "com.arin.arin/carplay",
      binaryMessenger: messenger
    )
    ArinCarPlayBridge.channel = carPlayChannel
    carPlayChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "hostReady":
        ArinCarPlayBridge.dartReady = true
        DispatchQueue.main.async {
          ArinCarPlayBridge.session?.notifyDartIfNeeded()
        }
        result(nil)
      case "onState":
        let args = call.arguments as? [String: Any] ?? [:]
        DispatchQueue.main.async {
          ArinCarPlayBridge.session?.apply(args)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    FlutterMethodChannel(
      name: "com.arin.arin/compass_geomagnetic",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      switch call.method {
      case "update":
        // iOS CLLocationManager already exposes trueHeading when available;
        // Dart keeps this channel for Android parity.
        result(0.0)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // ─── Stories derin paylaşım helper ──────────────────────────────────
  private static func openStoriesUrl(
    path: String,
    scheme: String,
    stickerKey: String,
    appId: String = "",
    result: @escaping FlutterResult
  ) {
    guard FileManager.default.fileExists(atPath: path) else {
      result(FlutterError(code: "not_found", message: path, details: nil))
      return
    }

    var urlString = "\(scheme)://share"
    if !appId.isEmpty {
      urlString += "?source_application=\(appId)"
    }
    guard let url = URL(string: urlString) else {
      result(FlutterError(code: "share_failed", message: "bad_url", details: nil))
      return
    }

    let app = UIApplication.shared
    guard app.canOpenURL(url) else {
      result(FlutterError(code: "not_installed", message: scheme, details: nil))
      return
    }

    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
      result(FlutterError(code: "read_failed", message: path, details: nil))
      return
    }

    // Stories için standart pasteboard kontratı — Instagram & Facebook.
    let pasteboardItems: [[String: Any]] = [[
      stickerKey: data
    ]]
    let pasteboardOptions: [UIPasteboard.OptionsKey: Any] = [
      .expirationDate: Date().addingTimeInterval(60 * 5)
    ]
    UIPasteboard.general.setItems(pasteboardItems, options: pasteboardOptions)

    DispatchQueue.main.async {
      app.open(url, options: [:]) { ok in
        result(ok)
      }
    }
  }
}

final class ArinCompassStreamHandler: NSObject, FlutterStreamHandler, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var sink: FlutterEventSink?

  override init() {
    super.init()
    manager.delegate = self
    manager.headingFilter = 1
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    guard CLLocationManager.headingAvailable() else {
      events(FlutterError(code: "heading_unavailable", message: "Compass heading is unavailable on this device.", details: nil))
      return nil
    }
    manager.startUpdatingHeading()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    manager.stopUpdatingHeading()
    sink = nil
    return nil
  }

  func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
    let trueHeading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    let normalized = fmod(trueHeading + 360.0, 360.0)
    sink?([
      "heading": normalized,
      "rawHeading": normalized,
      "pitch": 0.0,
      "roll": 0.0,
      "accuracy": Int(newHeading.headingAccuracy),
      "jitter": 0.0,
      "stable": newHeading.headingAccuracy >= 0 && newHeading.headingAccuracy <= 35,
      "guidance": (newHeading.headingAccuracy >= 0 && newHeading.headingAccuracy <= 35) ? "good" : "calibrate"
    ])
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    sink?(FlutterError(code: "heading_error", message: error.localizedDescription, details: nil))
  }
}

// MARK: - Üyelik teklifi Live Activity

/// Widget eklentisindeki (`ArinWidgets`) tanımla birebir aynı olmalı:
/// ActivityKit iki hedefteki türü adıyla eşleştirir.
struct ArinOfferAttributes: ActivityAttributes {
  public struct ContentState: Codable, Hashable {
    var endsAt: Date
  }

  var startedAt: Date
  var title: String
  var body: String
  var badge: String
  var remainingLabel: String
  var expiredLabel: String
}

@available(iOS 16.2, *)
enum ArinOfferActivityManager {
  static func start(args: [String: Any]) {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    guard let startedMs = (args["startedAtMs"] as? NSNumber)?.doubleValue,
          let endsMs = (args["endsAtMs"] as? NSNumber)?.doubleValue else { return }
    let startedAt = Date(timeIntervalSince1970: startedMs / 1000)
    let endsAt = Date(timeIntervalSince1970: endsMs / 1000)
    guard endsAt > Date() else { return }

    // Aynı teklif için ikinci bir activity açma.
    if Activity<ArinOfferAttributes>.activities.contains(where: {
      abs($0.content.state.endsAt.timeIntervalSince(endsAt)) < 1
    }) {
      return
    }

    let attributes = ArinOfferAttributes(
      startedAt: startedAt,
      title: args["title"] as? String ?? "",
      body: args["body"] as? String ?? "",
      badge: args["badge"] as? String ?? "",
      remainingLabel: args["remainingLabel"] as? String ?? "",
      expiredLabel: args["expiredLabel"] as? String ?? ""
    )
    let content = ActivityContent(
      state: ArinOfferAttributes.ContentState(endsAt: endsAt),
      staleDate: endsAt
    )
    Task {
      for activity in Activity<ArinOfferAttributes>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
      _ = try? Activity.request(attributes: attributes, content: content, pushType: nil)
    }
  }

  static func endAll() {
    Task {
      for activity in Activity<ArinOfferAttributes>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
  }
}
