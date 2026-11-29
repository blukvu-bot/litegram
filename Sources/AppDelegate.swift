import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Непрозрачная навигационная панель: без размытия и прозрачности, меньше нагрузка на GPU.
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
        return true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var authVC: AuthViewController?
    private var listNav: UINavigationController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: windowScene)
        w.rootViewController = UIViewController()
        w.makeKeyAndVisible()
        window = w

        NotificationCenter.default.addObserver(self, selector: #selector(route), name: .tgAuth, object: nil)
        TG.shared.start()
        route()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        TG.shared.setOnline(true)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        TG.shared.setOnline(false)
    }

    @objc private func route() {
        if TG.shared.step == .ready {
            if listNav == nil {
                listNav = UINavigationController(rootViewController: ChatListViewController())
            }
            authVC = nil
            window?.rootViewController = listNav
        } else {
            listNav = nil
            if authVC == nil {
                authVC = AuthViewController()
            }
            window?.rootViewController = authVC
        }
    }
}

extension UIViewController {
    func showAlert(_ text: String, title: String? = nil) {
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
