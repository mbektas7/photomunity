import AVFAudio
import CallKit
import Flutter
import PushKit
import UIKit
import WebRTC
import flutter_callkit_incoming

@main
@objc class AppDelegate: FlutterAppDelegate, PKPushRegistryDelegate, CallkitIncomingAppDelegate {
  /// Uygulamanın tek Flutter motoru. Sahne (pencere) olmadan da çalışır: VoIP push uygulamayı
  /// arka planda başlattığında CallKit'ten gelen "Cevapla/Reddet" Dart tarafında işlenebilsin diye
  /// açılışta başlatılır; SceneDelegate pencereyi bu motorla kurar.
  lazy var flutterEngine: FlutterEngine = {
    let engine = FlutterEngine(name: "photomunity")
    engine.run()
    GeneratedPluginRegistrant.register(with: engine)
    registerClipboardChannel(engine)
    return engine
  }()

  private var voipRegistry: PKPushRegistry?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    _ = flutterEngine
    // Gelen aramalar için PushKit (VoIP) kaydı; token flutter_callkit_incoming üzerinden Dart'a gider
    let registry = PKPushRegistry(queue: DispatchQueue.main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    voipRegistry = registry
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Panoda görsel var mı (içeriği okumadan; "yapıştırma izni" sorulmaz).
  private func registerClipboardChannel(_ engine: FlutterEngine) {
    let channel = FlutterMethodChannel(name: "photomunity/clipboard", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { call, result in
      if call.method == "hasImage" {
        result(UIPasteboard.general.hasImages)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - PushKit

  func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
    let token = credentials.token.map { String(format: "%02x", $0) }.joined()
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP(token)
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP("")
  }

  /// iOS her VoIP push'unun hemen CallKit'e bildirilmesini şart koşar; yoksa uygulamayı sonlandırır.
  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    guard type == .voIP else {
      completion()
      return
    }
    let p = payload.dictionaryPayload
    let id = (p["id"] as? String) ?? (p["call_id"] as? String) ?? UUID().uuidString
    let name = (p["nameCaller"] as? String) ?? (p["caller_name"] as? String) ?? "Photomunity"
    let username = (p["caller_username"] as? String) ?? (p["handle"] as? String) ?? ""
    let isVideo = (p["isVideo"] as? Bool) ?? ((p["kind"] as? String) == "video")

    let data = flutter_callkit_incoming.Data(id: id, nameCaller: name, handle: username, type: isVideo ? 1 : 0)
    data.appName = "Photomunity"
    data.avatar = (p["caller_avatar"] as? String) ?? ""
    data.duration = 40000  // sunucu 40 sn sonra cevapsız sayar
    data.handleType = "generic"
    data.supportsVideo = true
    data.supportsDTMF = false
    data.supportsHolding = false
    data.supportsGrouping = false
    data.supportsUngrouping = false
    data.includesCallsInRecents = false
    data.maximumCallGroups = 1
    data.maximumCallsPerCallGroup = 1
    data.isShowMissedCallNotification = false  // cevapsız arama bildirimini sunucu gönderir
    var extra: [String: Any] = ["call_id": id, "kind": isVideo ? "video" : "audio"]
    if let cid = p["conversation_id"] as? String { extra["conversation_id"] = cid }
    data.extra = extra as NSDictionary

    if let plugin = SwiftFlutterCallkitIncomingPlugin.sharedInstance {
      plugin.showCallkitIncoming(data, fromPushKit: true) {
        completion()
      }
    } else {
      // Eklenti hazır değilse (olmamalı) yine de bildirip hemen kapat: iOS uygulamayı cezalandırmasın
      reportAndEndFallback(id: id, name: name, video: isVideo, completion: completion)
    }
  }

  private var fallbackProvider: CXProvider?

  private func reportAndEndFallback(id: String, name: String, video: Bool, completion: @escaping () -> Void) {
    let provider = CXProvider(configuration: CXProviderConfiguration())
    fallbackProvider = provider
    let uuid = UUID(uuidString: id) ?? UUID()
    let update = CXCallUpdate()
    update.localizedCallerName = name
    update.hasVideo = video
    provider.reportNewIncomingCall(with: uuid, update: update) { _ in
      provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
      completion()
    }
  }

  // MARK: - CallkitIncomingAppDelegate
  // Kabul/ret/bitir sunucuya Dart tarafında (CallController) bildirilir; burada eylem hemen onaylanır.

  func onAccept(_ call: Call, _ action: CXAnswerCallAction) {
    action.fulfill()
  }

  func onDecline(_ call: Call, _ action: CXEndCallAction) {
    action.fulfill()
  }

  func onEnd(_ call: Call, _ action: CXEndCallAction) {
    action.fulfill()
  }

  func onTimeOut(_ call: Call) {}

  /// CallKit ses oturumunu açınca WebRTC'ye (LiveKit) haber ver; kilit ekranından cevaplanan aramada ses gelsin.
  func didActivateAudioSession(_ audioSession: AVAudioSession) {
    RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
  }

  func didDeactivateAudioSession(_ audioSession: AVAudioSession) {
    RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
  }

  func providerDidReset() {}
}
