import Flutter
import UIKit

/// Pencere, AppDelegate'in açılışta başlattığı Flutter motoruyla kurulur (storyboard kullanılmaz):
/// VoIP push uygulamayı pencere olmadan başlattığında da aynı motor çalışıyor olur.
class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let windowScene = scene as? UIWindowScene,
       let app = UIApplication.shared.delegate as? AppDelegate {
      let controller = FlutterViewController(engine: app.flutterEngine, nibName: nil, bundle: nil)
      let window = UIWindow(windowScene: windowScene)
      window.rootViewController = controller
      self.window = window
      window.makeKeyAndVisible()
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }
}
