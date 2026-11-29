import UIKit

final class ChatViewController: UIViewController {
    private let chatId: Int64
    private var msgs: [Msg] = []          // по возрастанию: старые сверху
    private var showSenders = false
    private var loadingOlder = false
    private var reachedTop = false
    private var stalls = 0
    private var canPost = true

    private let table = UITableView(frame: .zero, style: .plain)
    private let bar = UIView()
    private let input = UITextView()
    private let sendButton = UIButton(type: .system)
    private var barHeight: NSLayoutConstraint!
    private let minInput: CGFloat = 36
    private let maxInput: CGFloat = 110

    init(chatId: Int64) {
        self.chatId = chatId
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Жизненный цикл

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never

        let chat = TG.shared.chats[chatId]
        title = chat?.title
        showSenders = chat.map { !$0.isPrivate && !$0.isChannel } ?? false

        setupViews()

        NotificationCenter.default.addObserver(self, selector: #selector(onMessage(_:)), name: .tgMessage, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onUsers), name: .tgUsers, object: nil)

        TG.shared.openChat(chatId)

        if let chat = chat, chat.isChannel {
            canPost = false
            applyBar()
            TG.shared.canPost(in: chat) { [weak self] ok in
                self?.canPost = ok
                self?.applyBar()
            }
        }
        loadOlder()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { TG.shared.closeChat(chatId) }
    }

    private func setupViews() {
        table.translatesAutoresizingMaskIntoConstraints = false
        table.dataSource = self
        table.delegate = self
        table.register(MessageCell.self, forCellReuseIdentifier: "msg")
        table.separatorStyle = .none
        table.keyboardDismissMode = .interactive
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 48
        view.addSubview(table)

        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = .systemBackground
        bar.clipsToBounds = true
        view.addSubview(bar)

        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = .separator
        bar.addSubview(line)

        input.translatesAutoresizingMaskIntoConstraints = false
        input.font = .systemFont(ofSize: 16)
        input.backgroundColor = .secondarySystemBackground
        input.layer.cornerRadius = 18
        input.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        input.delegate = self
        bar.addSubview(input)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        let cfg = UIImage.SymbolConfiguration(pointSize: 30)
        sendButton.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: cfg), for: .normal)
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        bar.addSubview(sendButton)

        barHeight = bar.heightAnchor.constraint(equalToConstant: minInput + 16)
        // Чуть ослабляем нижний отступ: при скрытой панели (высота 0) он не должен конфликтовать.
        let inputBottom = input.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8)
        inputBottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bar.topAnchor),

            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            barHeight,

            line.topAnchor.constraint(equalTo: bar.topAnchor),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5),

            input.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            input.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            inputBottom,
            input.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -6),

            sendButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            sendButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
            sendButton.widthAnchor.constraint(equalToConstant: 36),
            sendButton.heightAnchor.constraint(equalToConstant: 36)
        ])
    }

    /// В каналах без права публикации панель ввода скрыта.
    private func applyBar() {
        if canPost {
            bar.isHidden = false
            updateInputHeight()
        } else {
            input.resignFirstResponder()
            bar.isHidden = true
            barHeight.constant = 0
        }
    }

    private func updateInputHeight() {
        guard canPost else { return }
        var h = minInput
        if input.bounds.width > 0 {
            let size = input.sizeThatFits(CGSize(width: input.bounds.width, height: .greatestFiniteMagnitude))
            h = min(max(size.height, minInput), maxInput)
            input.isScrollEnabled = size.height > maxInput
        }
        barHeight.constant = h + 16
    }

    // MARK: - История

    private func loadOlder() {
        guard !loadingOlder, !reachedTop else { return }
        loadingOlder = true
        let from = msgs.first?.id ?? 0
        TG.shared.history(chatId: chatId, from: from) { [weak self] page in
            guard let self = self else { return }
            // С offset = 0 в ответ входит и само сообщение from, поэтому отбрасываем уже известные.
            let known = Set(self.msgs.map { $0.id })
            let older = Array(page.filter { !known.contains($0.id) }.reversed())
            if older.isEmpty {
                // Нового нет. TDLib мог просто не успеть подгрузить страницу, поэтому пробуем ещё пару раз.
                self.stalls += 1
                if self.stalls >= 3 {
                    self.reachedTop = true
                    self.loadingOlder = false
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                        self?.loadingOlder = false
                        self?.loadOlder()
                    }
                }
                return
            }
            self.stalls = 0
            self.loadingOlder = false
            self.prepend(older)
            self.markLatestRead()
            // В коротком чате добираем, чтобы экран не оставался полупустым.
            if self.msgs.count < 20 { self.loadOlder() }
        }
    }

    private func prepend(_ older: [Msg]) {
        guard !older.isEmpty else { return }
        let wasEmpty = msgs.isEmpty
        let oldHeight = table.contentSize.height
        let oldOffset = table.contentOffset.y
        msgs.insert(contentsOf: older, at: 0)
        table.reloadData()
        table.layoutIfNeeded()
        if wasEmpty {
            scrollToBottom()
        } else {
            table.contentOffset.y = oldOffset + (table.contentSize.height - oldHeight)
        }
    }

    private func markLatestRead() {
        if let last = msgs.last, !last.outgoing {
            TG.shared.markRead(chat: chatId, ids: [last.id])
        }
    }

    private func scrollToBottom() {
        guard !msgs.isEmpty else { return }
        table.scrollToRow(at: IndexPath(row: msgs.count - 1, section: 0), at: .bottom, animated: false)
    }

    private var nearBottom: Bool {
        table.contentOffset.y > table.contentSize.height - table.bounds.height - 120
    }

    // MARK: - События

    @objc private func onMessage(_ n: Notification) {
        guard let id = n.userInfo?["chatId"] as? Int64, id == chatId,
              let event = n.userInfo?["event"] as? MsgEvent else { return }

        switch event {
        case .new(let m):
            guard !msgs.contains(where: { $0.id == m.id }) else { return }
            let stick = nearBottom || m.outgoing
            msgs.append(m)
            if table.window == nil || msgs.count == 1 {
                table.reloadData()
            } else {
                table.insertRows(at: [IndexPath(row: msgs.count - 1, section: 0)], with: .none)
            }
            if stick { scrollToBottom() }
            if !m.outgoing { TG.shared.markRead(chat: chatId, ids: [m.id]) }

        case .replaced(let old, let m):
            if let i = msgs.firstIndex(where: { $0.id == old }) {
                msgs[i] = m
                table.reloadRows(at: [IndexPath(row: i, section: 0)], with: .none)
            }

        case .edited(let mid, let text, let photo):
            if let i = msgs.firstIndex(where: { $0.id == mid }) {
                msgs[i].text = text
                msgs[i].photo = photo
                table.reloadRows(at: [IndexPath(row: i, section: 0)], with: .none)
            }

        case .deleted(let ids):
            let gone = Set(ids)
            msgs.removeAll { gone.contains($0.id) }
            table.reloadData()
        }
    }

    @objc private func onUsers() {
        guard showSenders, let rows = table.indexPathsForVisibleRows else { return }
        table.reloadRows(at: rows, with: .none)
    }

    @objc private func sendTapped() {
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input.text = ""
        updateInputHeight()
        TG.shared.sendText(chatId: chatId, text: text) { [weak self] error in
            if let error = error { self?.showAlert(error, title: "Не отправлено") }
        }
    }
}

extension ChatViewController: UITableViewDataSource, UITableViewDelegate, UITextViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        msgs.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "msg", for: indexPath) as! MessageCell
        let m = msgs[indexPath.row]
        let sender = (showSenders && !m.outgoing) ? TG.shared.senderName(m) : nil
        cell.configure(m, sender: sender)
        return cell
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        let text = msgs[indexPath.row].text
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: "Копировать", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = text
                }
            ])
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.contentOffset.y < 200 { loadOlder() }
    }

    func textViewDidChange(_ textView: UITextView) {
        updateInputHeight()
    }
}

final class MessageCell: UITableViewCell {
    private let bubble = UIView()
    private let nameLabel = UILabel()
    private let textLab = UILabel()
    private let timeLabel = UILabel()
    private let photoView = UIImageView()
    private var photoW: NSLayoutConstraint!
    private var photoH: NSLayoutConstraint!
    private var currentId: Int64 = 0
    private var incomingConstraint: NSLayoutConstraint!
    private var outgoingConstraint: NSLayoutConstraint!

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear

        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.layer.cornerRadius = 14
        contentView.addSubview(bubble)

        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .systemTeal

        textLab.font = .systemFont(ofSize: 16)
        textLab.numberOfLines = 0

        timeLabel.font = .systemFont(ofSize: 11)
        timeLabel.textAlignment = .right

        photoView.contentMode = .scaleAspectFill
        photoView.clipsToBounds = true
        photoView.layer.cornerRadius = 8
        photoView.backgroundColor = .tertiarySystemFill
        photoView.isHidden = true
        photoW = photoView.widthAnchor.constraint(equalToConstant: 240)
        photoW.priority = UILayoutPriority(999)
        photoH = photoView.heightAnchor.constraint(equalToConstant: 180)
        NSLayoutConstraint.activate([photoW, photoH])

        let stack = UIStackView(arrangedSubviews: [nameLabel, photoView, textLab, timeLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(stack)

        incomingConstraint = bubble.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8)
        outgoingConstraint = bubble.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8)

        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.82),

            stack.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentId = 0
        photoView.image = nil
    }

    /// Размер превью считаем по размерам из TDLib, поэтому высота строки не прыгает, когда картинка догрузится.
    private static func photoSize(_ p: PhotoRef) -> (CGFloat, CGFloat) {
        let w = CGFloat(max(p.width, 1))
        let h = CGFloat(max(p.height, 1))
        let k = min(240 / w, 320 / h)
        return (max(w * k, 100), max(h * k, 60))
    }

    func configure(_ m: Msg, sender: String?) {
        currentId = m.id
        textLab.text = m.text
        textLab.isHidden = m.text.isEmpty

        if let p = m.photo {
            let size = MessageCell.photoSize(p)
            photoW.constant = size.0
            photoH.constant = size.1
            photoView.isHidden = false
            photoView.image = nil
            let id = m.id
            TG.shared.image(for: p) { [weak self] img in
                guard let self = self, self.currentId == id else { return }
                self.photoView.image = img
            }
        } else {
            photoView.isHidden = true
            photoView.image = nil
        }
        timeLabel.text = MessageCell.timeFormat.string(from: Date(timeIntervalSince1970: TimeInterval(m.date)))

        if let sender = sender, !sender.isEmpty {
            nameLabel.text = sender
            nameLabel.isHidden = false
        } else {
            nameLabel.isHidden = true
        }

        if m.outgoing {
            bubble.backgroundColor = .systemBlue
            textLab.textColor = .white
            timeLabel.textColor = UIColor.white.withAlphaComponent(0.75)
            incomingConstraint.isActive = false
            outgoingConstraint.isActive = true
        } else {
            bubble.backgroundColor = .secondarySystemBackground
            textLab.textColor = .label
            timeLabel.textColor = .secondaryLabel
            outgoingConstraint.isActive = false
            incomingConstraint.isActive = true
        }
    }
}
