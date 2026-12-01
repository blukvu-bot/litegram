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
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
        return true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var authVC: AuthViewController?
    private var mainTabs: UITabBarController?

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
            if mainTabs == nil {
                let chats = UINavigationController(rootViewController: ChatListViewController())
                chats.tabBarItem = UITabBarItem(title: "Чаты",
                                                image: UIImage(systemName: "bubble.left.and.bubble.right"), tag: 0)
                let settings = UINavigationController(rootViewController: SettingsViewController())
                settings.tabBarItem = UITabBarItem(title: "Параметры",
                                                   image: UIImage(systemName: "gearshape"), tag: 1)
                let tabs = UITabBarController()
                tabs.viewControllers = [chats, settings]
                mainTabs = tabs
            }
            authVC = nil
            window?.rootViewController = mainTabs
        } else {
            mainTabs = nil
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
