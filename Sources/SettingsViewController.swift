import UIKit

/// Вкладка «Параметры». Пока простая: переключатель удалённых сообщений и выход из аккаунта.
final class SettingsViewController: UITableViewController {
    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Параметры"
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return "Удалённые сообщения остаются в чате с пометкой. Сохраняются только те, что удалили, пока приложение было запущено. После выхода из аккаунта они стираются."
        }
        return "LiteGram 1.0"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if indexPath.section == 0 {
            cell.textLabel?.text = "Показывать удалённые сообщения"
            cell.textLabel?.numberOfLines = 0
            let toggle = UISwitch()
            toggle.isOn = Config.keepDeleted
            toggle.addTarget(self, action: #selector(toggleKeep(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
        } else {
            cell.textLabel?.text = "Выйти из аккаунта"
            cell.textLabel?.textColor = .systemRed
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard indexPath.section == 1 else { return }
        let alert = UIAlertController(title: "Выйти из аккаунта?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Выйти", style: .destructive) { _ in TG.shared.logOut() })
        present(alert, animated: true)
    }

    @objc private func toggleKeep(_ sender: UISwitch) {
        Config.keepDeleted = sender.isOn
        if !sender.isOn { TG.shared.clearDeleted() }
    }
}
