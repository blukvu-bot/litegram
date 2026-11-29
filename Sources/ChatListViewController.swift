import UIKit

final class ChatListViewController: UITableViewController {
    private var items: [ChatItem] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Чаты"
        tableView.register(ChatCell.self, forCellReuseIdentifier: "chat")
        tableView.rowHeight = 64
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 72, bottom: 0, right: 0)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Выйти", style: .plain, target: self, action: #selector(logoutTapped))

        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .tgChats, object: nil)
        reload()
        TG.shared.loadMoreChats()
    }

    @objc private func reload() {
        items = TG.shared.sortedChats()
        tableView.reloadData()
    }

    @objc private func logoutTapped() {
        let alert = UIAlertController(title: "Выйти из аккаунта?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Выйти", style: .destructive) { _ in TG.shared.logOut() })
        present(alert, animated: true)
    }

    // MARK: - Таблица

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "chat", for: indexPath) as! ChatCell
        cell.configure(items[indexPath.row])
        return cell
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if indexPath.row >= items.count - 10 {
            TG.shared.loadMoreChats()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        let chat = items[indexPath.row]
        navigationController?.pushViewController(ChatViewController(chatId: chat.id), animated: true)
    }
}

final class ChatCell: UITableViewCell {
    private let avatar = UILabel()
    private let titleLabel = UILabel()
    private let previewLabel = UILabel()
    private let timeLabel = UILabel()
    private let badge = UILabel()

    private static let palette: [UIColor] = [
        .systemRed, .systemOrange, .systemGreen, .systemTeal, .systemBlue, .systemIndigo, .systemPink
    ]
    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM"
        return f
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        // Аватарка это просто цветной кружок с первой буквой: никаких картинок в памяти.
        avatar.font = .boldSystemFont(ofSize: 20)
        avatar.textColor = .white
        avatar.textAlignment = .center
        avatar.layer.cornerRadius = 24

        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        previewLabel.font = .systemFont(ofSize: 14)
        previewLabel.textColor = .secondaryLabel
        previewLabel.lineBreakMode = .byTruncatingTail

        timeLabel.font = .systemFont(ofSize: 12)
        timeLabel.textColor = .secondaryLabel
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        badge.font = .boldSystemFont(ofSize: 12)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = .systemBlue
        badge.layer.cornerRadius = 10

        for v in [avatar, titleLabel, previewLabel, timeLabel, badge] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }

        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            avatar.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: 48),
            avatar.heightAnchor.constraint(equalToConstant: 48),

            timeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            timeLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8),

            previewLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            previewLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -48),
            previewLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),

            badge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            badge.centerYAnchor.constraint(equalTo: previewLabel.centerYAnchor),
            badge.heightAnchor.constraint(equalToConstant: 20),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 20)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ chat: ChatItem) {
        let initial = chat.title.first.map { String($0).uppercased() } ?? "?"
        avatar.text = initial
        avatar.backgroundColor = ChatCell.palette[Int(abs(chat.id % 7))]
        titleLabel.text = chat.title
        previewLabel.text = chat.preview.replacingOccurrences(of: "\n", with: " ")

        if chat.date > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(chat.date))
            let fmt = Calendar.current.isDateInToday(date) ? ChatCell.timeFormat : ChatCell.dateFormat
            timeLabel.text = fmt.string(from: date)
        } else {
            timeLabel.text = nil
        }

        if chat.unread > 0 {
            badge.isHidden = false
            badge.text = chat.unread > 99 ? " 99+ " : " \(chat.unread) "
        } else {
            badge.isHidden = true
        }
    }
}
