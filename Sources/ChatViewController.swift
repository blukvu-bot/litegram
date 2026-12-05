import UIKit

/// Цвета переписки.
enum Palette {
    /// Свои сообщения: светло-розовые, чтобы на них читались и чёрный текст, и зелёные галочки.
    static let pink = UIColor(red: 1.0, green: 0.76, blue: 0.86, alpha: 1)
    /// Акцент на розовом: полоска и имя в ответе, кнопка ответа.
    static let accent = UIColor(red: 0.85, green: 0.2, blue: 0.5, alpha: 1)
    /// Яркая зелёная галочка «прочитано».
    static let readGreen = UIColor(red: 0.0, green: 0.85, blue: 0.2, alpha: 1)
}

/// Состояние своего сообщения: одна чёрная галочка, пока не прочитано, две зелёные после прочтения.
enum Tick {
    case none, sending, failed, sent, read
}

final class ChatViewController: UIViewController {
    private let chatId: Int64
    private var msgs: [Msg] = []          // по возрастанию: старые сверху
    private var showSenders = false
    private var loadingOlder = false
    private var reachedTop = false
    private var stalls = 0
    private var canPost = true
    private var isPrivate = false
    private var peerId: Int64 = 0
    private var readOutbox: Int64 = 0
    private var replyTarget: Msg?
    private var lastWidth: CGFloat = 0
    private let titleLab = UILabel()
    private let subLab = UILabel()

    private let table = UITableView(frame: .zero, style: .plain)
    private let bar = UIView()
    private let input = UITextView()
    private let sendButton = UIButton(type: .system)
    private var barHeight: NSLayoutConstraint!
    private let minInput: CGFloat = 36
    private let maxInput: CGFloat = 110

    // Полоска «Ответ» над строкой ввода.
    private let replyPanel = UIView()
    private let replyTitleLab = UILabel()
    private let replyTextLab = UILabel()
    private let replyClose = UIButton(type: .system)
    private var replyHeight: NSLayoutConstraint!

    init(chatId: Int64) {
        self.chatId = chatId
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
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
        isPrivate = chat?.isPrivate ?? false
        peerId = chat?.userId ?? 0
        readOutbox = chat?.lastReadOutbox ?? 0

        setupHeader(name: chat?.title)
        setupViews()

        NotificationCenter.default.addObserver(self, selector: #selector(onMessage(_:)), name: .tgMessage, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onUsers), name: .tgUsers, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onStatus), name: .tgStatus, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onRead(_:)), name: .tgRead, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onReply(_:)), name: .tgReply, object: nil)

        if isPrivate { TG.shared.loadUser(peerId) }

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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Ширина пузыря считается от ширины таблицы, поэтому при её изменении перерисовываем строки.
        let w = table.bounds.width
        if abs(w - lastWidth) > 0.5 {
            lastWidth = w
            if !msgs.isEmpty { table.reloadData() }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { TG.shared.closeChat(chatId) }
    }

    /// Шапка из двух строк: имя и статус («в сети», «был(а) в сети сегодня в 21:15»).
    private func setupHeader(name: String?) {
        titleLab.text = name
        titleLab.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLab.textAlignment = .center
        subLab.font = .systemFont(ofSize: 12)
        subLab.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [titleLab, subLab])
        stack.axis = .vertical
        stack.alignment = .center
        navigationItem.titleView = stack
        updateSubtitle()
    }

    private func updateSubtitle() {
        let text = (isPrivate && peerId != 0) ? TG.shared.statusText(peerId) : nil
        subLab.text = text
        subLab.isHidden = (text == nil)
        subLab.textColor = (text == "в сети") ? .systemBlue : .secondaryLabel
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
        sendButton.tintColor = Palette.accent
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        bar.addSubview(sendButton)

        // Полоска ответа: стоит между таблицей и строкой ввода, когда ответа нет, её высота 0.
        replyPanel.translatesAutoresizingMaskIntoConstraints = false
        replyPanel.backgroundColor = .systemBackground
        replyPanel.clipsToBounds = true
        view.addSubview(replyPanel)

        let accentLine = UIView()
        accentLine.translatesAutoresizingMaskIntoConstraints = false
        accentLine.backgroundColor = Palette.accent
        replyPanel.addSubview(accentLine)

        replyTitleLab.font = .systemFont(ofSize: 13, weight: .semibold)
        replyTitleLab.textColor = Palette.accent
        replyTextLab.font = .systemFont(ofSize: 13)
        replyTextLab.textColor = .secondaryLabel
        let replyStack = UIStackView(arrangedSubviews: [replyTitleLab, replyTextLab])
        replyStack.axis = .vertical
        replyStack.translatesAutoresizingMaskIntoConstraints = false
        replyPanel.addSubview(replyStack)

        replyClose.translatesAutoresizingMaskIntoConstraints = false
        replyClose.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        replyClose.tintColor = .systemGray
        replyClose.addTarget(self, action: #selector(cancelReply), for: .touchUpInside)
        replyPanel.addSubview(replyClose)

        replyHeight = replyPanel.heightAnchor.constraint(equalToConstant: 0)
        let accentTop = accentLine.topAnchor.constraint(equalTo: replyPanel.topAnchor, constant: 6)
        let accentBottom = accentLine.bottomAnchor.constraint(equalTo: replyPanel.bottomAnchor, constant: -6)
        accentTop.priority = UILayoutPriority(999)
        accentBottom.priority = UILayoutPriority(999)

        barHeight = bar.heightAnchor.constraint(equalToConstant: minInput + 16)
        // Чуть ослабляем нижний отступ: при скрытой панели (высота 0) он не должен конфликтовать.
        let inputBottom = input.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8)
        inputBottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: replyPanel.topAnchor),

            replyPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            replyPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            replyPanel.bottomAnchor.constraint(equalTo: bar.topAnchor),
            replyHeight,

            accentLine.leadingAnchor.constraint(equalTo: replyPanel.leadingAnchor, constant: 10),
            accentLine.widthAnchor.constraint(equalToConstant: 3),
            accentTop,
            accentBottom,

            replyStack.leadingAnchor.constraint(equalTo: accentLine.trailingAnchor, constant: 8),
            replyStack.centerYAnchor.constraint(equalTo: replyPanel.centerYAnchor),
            replyStack.trailingAnchor.constraint(equalTo: replyClose.leadingAnchor, constant: -8),

            replyClose.trailingAnchor.constraint(equalTo: replyPanel.trailingAnchor, constant: -10),
            replyClose.centerYAnchor.constraint(equalTo: replyPanel.centerYAnchor),
            replyClose.widthAnchor.constraint(equalToConstant: 32),
            replyClose.heightAnchor.constraint(equalToConstant: 32),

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
            setReply(nil)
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

    // MARK: - Ответы

    /// Показывает над строкой ввода, на какое сообщение отвечаем. nil убирает полоску.
    private func setReply(_ m: Msg?) {
        let stick = nearBottom
        replyTarget = m
        if let m = m {
            let name = TG.shared.replyName(m, chat: chatId)
            replyTitleLab.text = name.isEmpty ? "Ответ" : "Ответ: " + name
            replyTextLab.text = TG.previewText(m)
            replyHeight.constant = 46
        } else {
            replyHeight.constant = 0
        }
        view.layoutIfNeeded()
        if stick { scrollToBottom() }
    }

    @objc private func cancelReply() {
        setReply(nil)
    }

    private func startReply(_ m: Msg) {
        setReply(m)
        input.becomeFirstResponder()
    }

    /// Выдержка для строки «ответ» в пузыре: сначала ищем среди загруженных сообщений, потом спрашиваем Telegram.
    private func replyPreview(for m: Msg) -> ReplyPreview? {
        guard let rid = m.replyTo else { return nil }
        if let orig = msgs.last(where: { $0.id == rid }) {
            return ReplyPreview(name: TG.shared.replyName(orig, chat: chatId), text: TG.previewText(orig))
        }
        return TG.shared.cachedReply(chat: chatId, id: rid) ?? ReplyPreview(name: "", text: "…")
    }

    private func jump(to id: Int64?) {
        guard let id = id, let i = msgs.firstIndex(where: { $0.id == id }) else { return }
        table.scrollToRow(at: IndexPath(row: i, section: 0), at: .middle, animated: true)
    }

    private func openPhoto(_ m: Msg) {
        guard let p = m.photo else { return }
        input.resignFirstResponder()
        present(PhotoViewerController(ref: p), animated: true)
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
            let fresh = Array(page.filter { !known.contains($0.id) }.reversed())
            if fresh.isEmpty {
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
            self.prepend(self.withGhosts(fresh))
            self.markLatestRead()
            // В коротком чате добираем, чтобы экран не оставался полупустым.
            if self.msgs.count < 20 { self.loadOlder() }
        }
    }

    /// Подмешиваем сохранённые удалённые сообщения, которые по id попадают в загружаемый участок истории.
    private func withGhosts(_ older: [Msg]) -> [Msg] {
        guard Config.keepDeleted, let low = older.first?.id else { return older }
        let high = msgs.first?.id ?? Int64.max
        let have = Set(older.map { $0.id }).union(msgs.map { $0.id })
        let extra = TG.shared.ghosts(for: chatId).filter { $0.id >= low && $0.id < high && !have.contains($0.id) }
        return extra.isEmpty ? older : (older + extra).sorted { $0.id < $1.id }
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
            if Config.keepDeleted {
                // Удалённое остаётся в чате с пометкой.
                for i in msgs.indices where gone.contains(msgs[i].id) { msgs[i].deleted = true }
            } else {
                msgs.removeAll { gone.contains($0.id) }
            }
            if let t = replyTarget, gone.contains(t.id) { setReply(nil) }
            table.reloadData()
        }
    }

    @objc private func onStatus() {
        updateSubtitle()
    }

    /// Собеседник прочитал новые сообщения: обновляем галочки.
    @objc private func onRead(_ n: Notification) {
        guard let id = n.userInfo?["chatId"] as? Int64, id == chatId else { return }
        readOutbox = TG.shared.chats[chatId]?.lastReadOutbox ?? readOutbox
        if let rows = table.indexPathsForVisibleRows { table.reloadRows(at: rows, with: .none) }
    }

    /// Пришла выдержка сообщения, на которое кто-то ответил: перерисовываем видимые строки.
    @objc private func onReply(_ n: Notification) {
        guard let id = n.userInfo?["chatId"] as? Int64, id == chatId,
              let rows = table.indexPathsForVisibleRows else { return }
        table.reloadRows(at: rows, with: .none)
    }

    /// Одна чёрная галочка: отправлено, две зелёные: прочитано (только личные чаты).
    private func tick(_ m: Msg) -> Tick {
        guard m.outgoing, !m.deleted else { return .none }
        if m.sendState == 1 { return .sending }
        if m.sendState == 2 { return .failed }
        if isPrivate && m.id <= readOutbox { return .read }
        return .sent
    }

    @objc private func onUsers() {
        guard showSenders, let rows = table.indexPathsForVisibleRows else { return }
        table.reloadRows(at: rows, with: .none)
    }

    @objc private func sendTapped() {
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let replyId = replyTarget?.id ?? 0
        input.text = ""
        updateInputHeight()
        setReply(nil)
        TG.shared.sendText(chatId: chatId, text: text, replyTo: replyId) { [weak self] error in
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
        cell.configure(m, sender: sender, tick: tick(m), reply: replyPreview(for: m),
                       maxWidth: max(tableView.bounds.width, 320))
        cell.onPhotoTap = { [weak self] in self?.openPhoto(m) }
        cell.onReplyTap = { [weak self] in self?.jump(to: m.replyTo) }
        return cell
    }

    /// Свайп справа налево: ответить на сообщение.
    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let m = msgs[indexPath.row]
        guard canPost, !m.deleted, m.sendState == 0 else { return nil }
        let action = UIContextualAction(style: .normal, title: nil) { [weak self] _, _, done in
            self?.startReply(m)
            done(true)
        }
        action.image = UIImage(systemName: "arrowshape.turn.up.left.fill")
        action.backgroundColor = Palette.accent
        return UISwipeActionsConfiguration(actions: [action])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        let m = msgs[indexPath.row]
        let chat = chatId
        let readable = isPrivate && m.outgoing && m.sendState == 0 && !m.deleted
        let canReply = canPost && !m.deleted && m.sendState == 0
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var items: [UIMenuElement] = []
            if canReply {
                items.append(UIAction(title: "Ответить", image: UIImage(systemName: "arrowshape.turn.up.left")) { _ in
                    self?.startReply(m)
                })
            }
            if !m.text.isEmpty {
                items.append(UIAction(title: "Копировать", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = m.text
                })
            }
            items.append(UIAction(title: "Отправлено: " + TG.fullDate(m.date),
                                  image: UIImage(systemName: "clock"), attributes: .disabled) { _ in })
            if readable {
                // Время прочтения запрашивается у Telegram, пока меню открывается.
                items.append(UIDeferredMenuElement.uncached { completion in
                    TG.shared.readDate(chatId: chat, messageId: m.id) { text in
                        completion([UIAction(title: text, image: UIImage(systemName: "eye"),
                                             attributes: .disabled) { _ in }])
                    }
                })
            }
            if m.deleted {
                items.append(UIAction(title: "Сообщение удалено", image: UIImage(systemName: "trash"),
                                      attributes: .disabled) { _ in })
            }
            return UIMenu(children: items)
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
    private let replyView = UIView()
    private let replyBar = UIView()
    private let replyName = UILabel()
    private let replyText = UILabel()
    private let textLab = UILabel()
    private let timeLabel = UILabel()
    private let deletedLabel = UILabel()
    private let photoBox = UIView()
    private let photoView = UIImageView()
    private var photoW: NSLayoutConstraint!
    private var photoH: NSLayoutConstraint!
    private var stackW: NSLayoutConstraint!
    private var currentId: Int64 = 0
    private var incomingConstraint: NSLayoutConstraint!
    private var outgoingConstraint: NSLayoutConstraint!

    var onPhotoTap: (() -> Void)?
    var onReplyTap: (() -> Void)?

    private static let textFont = UIFont.systemFont(ofSize: 16)
    private static let nameFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
    private static let replyFont = UIFont.systemFont(ofSize: 13)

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

        nameLabel.font = MessageCell.nameFont
        nameLabel.textColor = .systemTeal

        textLab.font = MessageCell.textFont
        textLab.numberOfLines = 0

        timeLabel.textAlignment = .right

        // Строка «ответ»: цветная полоска слева, имя и первая строка исходного сообщения.
        replyName.font = MessageCell.nameFont
        replyText.font = MessageCell.replyFont
        replyName.lineBreakMode = .byTruncatingTail
        replyText.lineBreakMode = .byTruncatingTail
        let replyStack = UIStackView(arrangedSubviews: [replyName, replyText])
        replyStack.axis = .vertical
        replyStack.translatesAutoresizingMaskIntoConstraints = false
        replyBar.translatesAutoresizingMaskIntoConstraints = false
        replyView.addSubview(replyBar)
        replyView.addSubview(replyStack)
        replyView.isHidden = true
        replyView.isUserInteractionEnabled = true
        replyView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(replyTapped)))
        NSLayoutConstraint.activate([
            replyBar.leadingAnchor.constraint(equalTo: replyView.leadingAnchor),
            replyBar.topAnchor.constraint(equalTo: replyView.topAnchor),
            replyBar.bottomAnchor.constraint(equalTo: replyView.bottomAnchor),
            replyBar.widthAnchor.constraint(equalToConstant: 3),
            replyStack.leadingAnchor.constraint(equalTo: replyBar.trailingAnchor, constant: 6),
            replyStack.trailingAnchor.constraint(equalTo: replyView.trailingAnchor),
            replyStack.topAnchor.constraint(equalTo: replyView.topAnchor),
            replyStack.bottomAnchor.constraint(equalTo: replyView.bottomAnchor)
        ])

        // Фото лежит в контейнере: контейнер растягивается на ширину пузыря, а само фото держит свой размер.
        photoView.translatesAutoresizingMaskIntoConstraints = false
        photoView.contentMode = .scaleAspectFill
        photoView.clipsToBounds = true
        photoView.layer.cornerRadius = 8
        photoView.backgroundColor = .tertiarySystemFill
        photoView.isUserInteractionEnabled = true
        photoView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(photoTapped)))
        photoBox.addSubview(photoView)
        photoBox.isHidden = true
        photoW = photoView.widthAnchor.constraint(equalToConstant: 240)
        photoH = photoView.heightAnchor.constraint(equalToConstant: 180)
        NSLayoutConstraint.activate([
            photoView.leadingAnchor.constraint(equalTo: photoBox.leadingAnchor),
            photoView.topAnchor.constraint(equalTo: photoBox.topAnchor),
            photoView.bottomAnchor.constraint(equalTo: photoBox.bottomAnchor),
            photoW, photoH
        ])

        deletedLabel.font = .italicSystemFont(ofSize: 12)
        deletedLabel.text = "🗑 удалено"
        deletedLabel.isHidden = true

        let stack = UIStackView(arrangedSubviews: [nameLabel, replyView, deletedLabel, photoBox, textLab, timeLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(stack)

        // Ширину содержимого считаем сами по тексту (см. configure): короткое «ок» не растягивается на пол-экрана.
        stackW = stack.widthAnchor.constraint(equalToConstant: 100)

        incomingConstraint = bubble.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8)
        outgoingConstraint = bubble.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8)

        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),

            stack.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -10),
            stackW
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentId = 0
        photoView.image = nil
        onPhotoTap = nil
        onReplyTap = nil
    }

    @objc private func photoTapped() { onPhotoTap?() }

    @objc private func replyTapped() { onReplyTap?() }

    /// Размер превью считаем по размерам из TDLib, поэтому высота строки не прыгает, когда картинка догрузится.
    private static func photoSize(_ p: PhotoRef) -> (CGFloat, CGFloat) {
        let w = CGFloat(max(p.width, 1))
        let h = CGFloat(max(p.height, 1))
        let k = min(240 / w, 320 / h)
        return (max(w * k, 100), max(h * k, 60))
    }

    /// Ширина текста с переносами по границе limit.
    private static func textWidth(_ text: String, font: UIFont, limit: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let r = (text as NSString).boundingRect(
            with: CGSize(width: limit, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil)
        return min(ceil(r.width) + 1, limit)
    }

    /// Время и галочки. Не прочитано: одна чёрная. Прочитано: две ярко-зелёные.
    private static func timeText(_ time: String, tick: Tick, outgoing: Bool) -> NSAttributedString {
        let timeColor: UIColor = outgoing ? UIColor.black.withAlphaComponent(0.55) : .secondaryLabel
        let s = NSMutableAttributedString(string: time, attributes: [
            .font: UIFont.systemFont(ofSize: 11), .foregroundColor: timeColor
        ])
        let tickFont = UIFont.systemFont(ofSize: 13, weight: .bold)
        switch tick {
        case .none:
            break
        case .sending:
            s.append(NSAttributedString(string: " 🕓", attributes: [.font: UIFont.systemFont(ofSize: 11)]))
        case .failed:
            s.append(NSAttributedString(string: " ⚠️", attributes: [.font: UIFont.systemFont(ofSize: 11)]))
        case .sent:
            s.append(NSAttributedString(string: " ✓", attributes: [.font: tickFont, .foregroundColor: UIColor.black]))
        case .read:
            s.append(NSAttributedString(string: " ✓✓", attributes: [.font: tickFont, .foregroundColor: Palette.readGreen]))
        }
        return s
    }

    func configure(_ m: Msg, sender: String?, tick: Tick, reply: ReplyPreview?, maxWidth: CGFloat) {
        currentId = m.id
        deletedLabel.isHidden = !m.deleted
        bubble.alpha = m.deleted ? 0.6 : 1
        textLab.text = m.text
        textLab.isHidden = m.text.isEmpty

        // Самое широкое из содержимого задаёт ширину пузыря, но не больше 82% экрана.
        let limit = floor(maxWidth * 0.82) - 20
        var need: CGFloat = 0
        var photoWidth: CGFloat = 0

        if let p = m.photo {
            let size = MessageCell.photoSize(p)
            photoW.constant = size.0
            photoH.constant = size.1
            photoWidth = size.0
            photoBox.isHidden = false
            photoView.image = nil
            let id = m.id
            TG.shared.image(for: p) { [weak self] img in
                guard let self = self, self.currentId == id else { return }
                self.photoView.image = img
            }
        } else {
            photoBox.isHidden = true
            photoView.image = nil
        }

        let time = MessageCell.timeFormat.string(from: Date(timeIntervalSince1970: TimeInterval(m.date)))
        let timeStr = MessageCell.timeText(time, tick: tick, outgoing: m.outgoing)
        timeLabel.attributedText = timeStr
        need = max(need, ceil(timeStr.size().width) + 1)
        need = max(need, MessageCell.textWidth(m.text, font: MessageCell.textFont, limit: limit))

        if let sender = sender, !sender.isEmpty {
            nameLabel.text = sender
            nameLabel.isHidden = false
            need = max(need, MessageCell.textWidth(sender, font: MessageCell.nameFont, limit: limit))
        } else {
            nameLabel.isHidden = true
        }

        if let reply = reply {
            replyView.isHidden = false
            replyName.text = reply.name
            replyName.isHidden = reply.name.isEmpty
            replyText.text = reply.text
            let nw = MessageCell.textWidth(reply.name, font: MessageCell.nameFont, limit: limit)
            let tw = MessageCell.textWidth(reply.text, font: MessageCell.replyFont, limit: limit)
            need = max(need, min(max(nw, tw) + 9, limit))
        } else {
            replyView.isHidden = true
        }

        let width = max(min(need, limit), photoWidth, 24)
        stackW.constant = width
        textLab.preferredMaxLayoutWidth = width

        if m.outgoing {
            bubble.backgroundColor = Palette.pink
            textLab.textColor = .black
            deletedLabel.textColor = .darkGray
            replyBar.backgroundColor = Palette.accent
            replyName.textColor = Palette.accent
            replyText.textColor = UIColor.black.withAlphaComponent(0.65)
            incomingConstraint.isActive = false
            outgoingConstraint.isActive = true
        } else {
            bubble.backgroundColor = .secondarySystemBackground
            textLab.textColor = .label
            deletedLabel.textColor = .systemRed
            replyBar.backgroundColor = .systemTeal
            replyName.textColor = .systemTeal
            replyText.textColor = .secondaryLabel
            outgoingConstraint.isActive = false
            incomingConstraint.isActive = true
        }
    }
}
