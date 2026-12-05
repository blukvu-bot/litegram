import UIKit
import ImageIO
import TDLibFramework

typealias JSON = [String: Any]

extension Notification.Name {
    static let tgAuth = Notification.Name("lg.auth")
    static let tgChats = Notification.Name("lg.chats")
    static let tgUsers = Notification.Name("lg.users")
    static let tgMessage = Notification.Name("lg.message")
    static let tgStatus = Notification.Name("lg.status")
    static let tgRead = Notification.Name("lg.read")
    static let tgReply = Notification.Name("lg.reply")
}

/// Короткая выдержка из сообщения, на которое отвечают.
struct ReplyPreview {
    var name: String
    var text: String
}

/// TDLib отдаёт int53 числами, а int64 строками, поэтому разбираем оба варианта.
func i64(_ v: Any?) -> Int64 {
    if let n = v as? NSNumber { return n.int64Value }
    if let s = v as? String { return Int64(s) ?? 0 }
    return 0
}

struct ChatItem {
    var id: Int64
    var title = ""
    var preview = ""
    var date = 0
    var unread = 0
    var order: Int64 = 0        // позиция в главном списке, 0 = чата в списке нет
    var isPrivate = false
    var isChannel = false
    var supergroupId: Int64 = 0
    var userId: Int64 = 0           // собеседник в личном чате
    var lastReadOutbox: Int64 = 0   // последнее мое сообщение, которое собеседник уже прочитал
}

enum UserStatus {
    case online(expires: Int)
    case offline(was: Int)
    case recently, lastWeek, lastMonth, longAgo
}

struct Msg: Codable {
    var id: Int64
    var text: String
    var date: Int
    var outgoing: Bool
    var senderUser: Int64
    var senderChat: Int64
    var photo: PhotoRef? = nil
    var deleted = false
    var sendState = 0               // 0 отправлено, 1 отправляется, 2 ошибка
    var replyTo: Int64? = nil       // id сообщения, на которое это сообщение отвечает
}

/// Удалённое сообщение, сохранённое локально, чтобы оно осталось видно в чате.
struct GhostEntry: Codable {
    var chat: Int64
    var msg: Msg
}

/// Ссылка на файл фото нужного размера. Сам файл скачивается только когда сообщение попало на экран.
struct PhotoRef: Codable {
    var fileId: Int
    var width: Int
    var height: Int
    var fullId: Int? = nil          // самый крупный размер, нужен для просмотра на весь экран
}

enum MsgEvent {
    case new(Msg)
    case replaced(old: Int64, Msg)
    case edited(id: Int64, text: String, photo: PhotoRef?)
    case deleted([Int64])
}

/// Тонкая обёртка над JSON-интерфейсом TDLib. Никаких сгенерированных моделей:
/// запросы и ответы это обычные словари, лишнего в памяти не держим.
final class TG {
    static let shared = TG()
    private init() {}

    enum Step: Equatable {
        case starting, needKeys, phone, code, password, ready
        case qr(String)
        case unsupported(String)
    }

    private(set) var step: Step = .starting {
        didSet {
            if oldValue != step { NotificationCenter.default.post(name: .tgAuth, object: nil) }
        }
    }

    private(set) var chats: [Int64: ChatItem] = [:]
    private(set) var users: [Int64: String] = [:]

    private var clientId: Int32 = 0
    private var started = false
    private var counter = 0
    private var callbacks: [String: (JSON) -> Void] = [:]
    private var pendingUsers = Set<Int64>()
    private var loadingChats = false
    private var allChatsLoaded = false
    private var chatsWork: DispatchWorkItem?
    private var usersWork: DispatchWorkItem?

    // Кэш уменьшенных фото: жёсткий лимит по числу и по размеру в памяти.
    private let imageCache: NSCache<NSNumber, UIImage> = {
        let c = NSCache<NSNumber, UIImage>()
        c.countLimit = 40
        c.totalCostLimit = 16 * 1024 * 1024
        return c
    }()
    private var imageWaiters: [Int: [(UIImage?) -> Void]] = [:]
    private let decodeQueue = DispatchQueue(label: "lg.decode", qos: .utility)

    // Статусы собеседников.
    private var statuses: [Int64: UserStatus] = [:]
    private var bots = Set<Int64>()
    private var statusWork: DispatchWorkItem?

    // Недавние сообщения (до 600 штук) и сохранённые удалённые (до 300 штук, лежат в файле).
    private struct MsgKey: Hashable {
        let chat: Int64
        let id: Int64
    }
    private var recent: [MsgKey: Msg] = [:]
    private var recentOrder: [MsgKey] = []
    private var ghostList: [GhostEntry] = []
    private var ghostsWork: DispatchWorkItem?
    // Выдержки сообщений, на которые отвечают (не больше 300 штук).
    private var replyCache: [MsgKey: ReplyPreview] = [:]
    private var replyPending = Set<MsgKey>()
    private static let ghostsURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("lg_deleted.json")

    // MARK: - Запуск

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.imageCache.removeAllObjects() }
        loadGhosts()
        // Без логов TDLib: меньше записи на диск и работы процессора.
        _ = td_execute("{\"@type\":\"setLogVerbosityLevel\",\"new_verbosity_level\":0}")
        createClient()
        let thread = Thread(block: { [weak self] in self?.receiveLoop() })
        thread.name = "tdlib-receive"
        thread.qualityOfService = .utility
        thread.start()
    }

    private func createClient() {
        clientId = td_create_client_id()
        // Любой первый запрос запускает поток обновлений.
        send(["@type": "getOption", "name": "version"])
    }

    /// Блокирующее ожидание: пока ничего не приходит, поток спит и батарею не тратит.
    private func receiveLoop() {
        while true {
            autoreleasepool {
                guard let ptr = td_receive(30.0) else { return }
                let text = String(cString: ptr)
                guard let data = text.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return }
                DispatchQueue.main.async { [weak self] in self?.handle(obj) }
            }
        }
    }

    /// Вызывать только с главного потока.
    func send(_ request: JSON, _ completion: ((JSON) -> Void)? = nil) {
        var req = request
        if let completion = completion {
            counter += 1
            let key = "r\(counter)"
            callbacks[key] = completion
            req["@extra"] = key
        }
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let text = String(data: data, encoding: .utf8) else { return }
        td_send(clientId, text)
    }

    private func request(_ req: JSON, _ done: @escaping (String?) -> Void) {
        send(req) { r in
            if r["@type"] as? String == "error" {
                done((r["message"] as? String) ?? "Ошибка")
            } else {
                done(nil)
            }
        }
    }

    // MARK: - Разбор входящего

    private func handle(_ o: JSON) {
        if let extra = o["@extra"] as? String, let cb = callbacks.removeValue(forKey: extra) {
            cb(o)
            return
        }
        switch o["@type"] as? String ?? "" {
        case "updateAuthorizationState":
            if let st = o["authorization_state"] as? JSON { handleAuth(st) }

        case "updateNewChat":
            if let c = o["chat"] as? JSON { upsertChat(c) }

        case "updateChatTitle":
            let id = i64(o["chat_id"])
            if var c = chats[id] {
                c.title = (o["title"] as? String) ?? c.title
                chats[id] = c
                chatsChanged()
            }

        case "updateChatLastMessage":
            let id = i64(o["chat_id"])
            if var c = chats[id] {
                if let m = o["last_message"] as? JSON {
                    c.preview = TG.describe(m["content"] as? JSON ?? [:])
                    c.date = Int(i64(m["date"]))
                } else {
                    c.preview = ""
                    c.date = 0
                }
                c.order = TG.mainOrder(o["positions"] as? [Any])
                chats[id] = c
                chatsChanged()
            }

        case "updateChatPosition":
            let id = i64(o["chat_id"])
            if var c = chats[id], let p = o["position"] as? JSON,
               (p["list"] as? JSON)?["@type"] as? String == "chatListMain" {
                c.order = i64(p["order"])
                chats[id] = c
                chatsChanged()
            }

        case "updateChatReadInbox":
            let id = i64(o["chat_id"])
            if var c = chats[id] {
                c.unread = Int(i64(o["unread_count"]))
                chats[id] = c
                chatsChanged()
            }

        case "updateUser":
            if let u = o["user"] as? JSON { cacheUser(u) }

        case "updateUserStatus":
            if let st = o["status"] as? JSON {
                statuses[i64(o["user_id"])] = TG.parseStatus(st)
                statusChanged()
            }

        case "updateChatReadOutbox":
            let id = i64(o["chat_id"])
            if var c = chats[id] {
                c.lastReadOutbox = i64(o["last_read_outbox_message_id"])
                chats[id] = c
                NotificationCenter.default.post(name: .tgRead, object: nil, userInfo: ["chatId": id])
            }

        case "updateNewMessage":
            if let m = o["message"] as? JSON {
                let chat = i64(m["chat_id"])
                let msg = TG.parseMessage(m)
                remember(chat, msg)
                post(chatId: chat, .new(msg))
            }

        case "updateMessageSendSucceeded":
            if let m = o["message"] as? JSON {
                let chat = i64(m["chat_id"])
                let msg = TG.parseMessage(m)
                remember(chat, msg)
                post(chatId: chat, .replaced(old: i64(o["old_message_id"]), msg))
            }

        case "updateMessageSendFailed":
            if let m = o["message"] as? JSON {
                var msg = TG.parseMessage(m)
                msg.sendState = 2
                post(chatId: i64(m["chat_id"]), .replaced(old: i64(o["old_message_id"]), msg))
            }

        case "updateMessageContent":
            let chat = i64(o["chat_id"])
            let mid = i64(o["message_id"])
            let b = TG.body(o["new_content"] as? JSON ?? [:])
            let key = MsgKey(chat: chat, id: mid)
            if var old = recent[key] {
                old.text = b.text
                old.photo = b.photo
                recent[key] = old
            }
            post(chatId: chat, .edited(id: mid, text: b.text, photo: b.photo))

        case "updateDeleteMessages":
            // from_cache = true значит, что сообщения просто пропали из кэша, а не удалены.
            guard (o["is_permanent"] as? Bool) == true, (o["from_cache"] as? Bool) != true else { break }
            let chat = i64(o["chat_id"])
            let ids = (o["message_ids"] as? [Any] ?? []).map { i64($0) }
            if Config.keepDeleted {
                for id in ids {
                    if var m = recent.removeValue(forKey: MsgKey(chat: chat, id: id)) {
                        m.deleted = true
                        addGhost(chat, m)
                    }
                }
            }
            post(chatId: chat, .deleted(ids))

        default:
            break
        }
    }

    private func post(chatId: Int64, _ event: MsgEvent) {
        NotificationCenter.default.post(name: .tgMessage, object: nil,
                                        userInfo: ["chatId": chatId, "event": event])
    }

    // MARK: - Авторизация

    private func handleAuth(_ st: JSON) {
        let type = st["@type"] as? String ?? ""
        switch type {
        case "authorizationStateWaitTdlibParameters":
            sendParameters()
        case "authorizationStateWaitPhoneNumber":
            step = .phone
        case "authorizationStateWaitCode":
            step = .code
        case "authorizationStateWaitPassword":
            step = .password
        case "authorizationStateWaitOtherDeviceConfirmation":
            step = .qr((st["link"] as? String) ?? "")
        case "authorizationStateReady":
            step = .ready
            send(["@type": "setOption", "name": "online",
                  "value": ["@type": "optionValueBoolean", "value": true]])
            loadMoreChats()
        case "authorizationStateLoggingOut", "authorizationStateClosing":
            break
        case "authorizationStateClosed":
            restart()
        case "authorizationStateWaitRegistration":
            step = .unsupported("Этот номер ещё не зарегистрирован в Telegram. Сначала зарегистрируйтесь в официальном приложении.")
        case "authorizationStateWaitEmailAddress", "authorizationStateWaitEmailCode":
            step = .unsupported("Для входа нужно подтверждение по email, этот клиент его не поддерживает.")
        default:
            step = .unsupported("Неподдерживаемый шаг входа: \(type)")
        }
    }

    private func sendParameters() {
        let id = Config.apiId
        let hash = Config.apiHash
        guard id != 0, !hash.isEmpty else {
            step = .needKeys
            return
        }
        let fm = FileManager.default
        let dbDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tdlib", isDirectory: true)
        let filesDir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tdlib_files", isDirectory: true)
        try? fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: filesDir, withIntermediateDirectories: true)

        send([
            "@type": "setTdlibParameters",
            "use_test_dc": false,
            "database_directory": dbDir.path,
            "files_directory": filesDir.path,
            "database_encryption_key": "",
            "use_file_database": false,
            "use_chat_info_database": true,
            "use_message_database": true,
            "use_secret_chats": false,
            "api_id": id,
            "api_hash": hash,
            "system_language_code": Locale.preferredLanguages.first ?? "en",
            "device_model": "iPhone",
            "system_version": UIDevice.current.systemVersion,
            "application_version": "1.0"
        ]) { [weak self] r in
            guard let self = self else { return }
            if r["@type"] as? String == "error" {
                self.step = .unsupported("Ошибка запуска TDLib: \((r["message"] as? String) ?? "")")
            } else {
                self.applyLeanOptions()
            }
        }
    }

    /// Мелкие опции TDLib, чтобы он делал меньше лишней работы. Если опции нет в этой версии, ответ-ошибка игнорируется.
    private func applyLeanOptions() {
        for name in ["ignore_inline_thumbnails", "disable_animated_emoji", "disable_top_chats"] {
            send(["@type": "setOption", "name": name,
                  "value": ["@type": "optionValueBoolean", "value": true]])
        }
    }

    func saveKeys(apiId: Int, apiHash: String) {
        Config.save(apiId: apiId, apiHash: apiHash)
        sendParameters()
    }

    func submitPhone(_ phone: String, _ done: @escaping (String?) -> Void) {
        let clean = phone.filter { ($0.isASCII && $0.isNumber) || $0 == "+" }
        request(["@type": "setAuthenticationPhoneNumber", "phone_number": clean], done)
    }

    func submitCode(_ code: String, _ done: @escaping (String?) -> Void) {
        request(["@type": "checkAuthenticationCode", "code": code], done)
    }

    func submitPassword(_ password: String, _ done: @escaping (String?) -> Void) {
        request(["@type": "checkAuthenticationPassword", "password": password], done)
    }

    /// Вход по QR-коду: TDLib пришлёт ссылку, которую нужно показать как QR и подтвердить в другом Telegram.
    func requestQR(_ done: @escaping (String?) -> Void) {
        request(["@type": "requestQrCodeAuthentication", "other_user_ids": []], done)
    }

    func logOut() {
        send(["@type": "logOut"])
    }

    private func restart() {
        chats.removeAll()
        users.removeAll()
        pendingUsers.removeAll()
        callbacks.removeAll()
        imageCache.removeAllObjects()
        imageWaiters.removeAll()
        statuses.removeAll()
        bots.removeAll()
        replyCache.removeAll()
        replyPending.removeAll()
        clearDeleted()
        loadingChats = false
        allChatsLoaded = false
        step = .starting
        createClient()
    }

    func setOnline(_ online: Bool) {
        guard step == .ready else { return }
        send(["@type": "setOption", "name": "online",
              "value": ["@type": "optionValueBoolean", "value": online]])
    }

    // MARK: - Чаты

    func sortedChats() -> [ChatItem] {
        chats.values.filter { $0.order > 0 }.sorted { $0.order > $1.order }
    }

    func loadMoreChats(limit: Int = 50) {
        guard step == .ready, !loadingChats, !allChatsLoaded else { return }
        loadingChats = true
        send(["@type": "loadChats", "chat_list": ["@type": "chatListMain"], "limit": limit]) { [weak self] r in
            guard let self = self else { return }
            self.loadingChats = false
            // 404 значит, что все чаты уже загружены.
            if r["@type"] as? String == "error", i64(r["code"]) == 404 {
                self.allChatsLoaded = true
            }
            self.chatsChanged()
        }
    }

    private func upsertChat(_ c: JSON) {
        let id = i64(c["id"])
        var item = chats[id] ?? ChatItem(id: id)
        item.title = (c["title"] as? String) ?? item.title
        item.unread = Int(i64(c["unread_count"]))
        item.lastReadOutbox = i64(c["last_read_outbox_message_id"])
        if let t = c["type"] as? JSON {
            let tt = t["@type"] as? String ?? ""
            item.isPrivate = (tt == "chatTypePrivate" || tt == "chatTypeSecret")
            if item.isPrivate { item.userId = i64(t["user_id"]) }
            if tt == "chatTypeSupergroup" {
                item.isChannel = (t["is_channel"] as? Bool) ?? false
                item.supergroupId = i64(t["supergroup_id"])
            }
        }
        if let m = c["last_message"] as? JSON {
            item.preview = TG.describe(m["content"] as? JSON ?? [:])
            item.date = Int(i64(m["date"]))
        }
        item.order = TG.mainOrder(c["positions"] as? [Any])
        chats[id] = item
        chatsChanged()
    }

    private static func mainOrder(_ positions: [Any]?) -> Int64 {
        for p in positions ?? [] {
            if let p = p as? JSON, (p["list"] as? JSON)?["@type"] as? String == "chatListMain" {
                return i64(p["order"])
            }
        }
        return 0
    }

    /// Склеиваем частые обновления в одну перерисовку: меньше работы для процессора.
    private func chatsChanged() {
        chatsWork?.cancel()
        let work = DispatchWorkItem { NotificationCenter.default.post(name: .tgChats, object: nil) }
        chatsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: - Пользователи

    private func cacheUser(_ u: JSON) {
        let id = i64(u["id"])
        let name = ((u["first_name"] as? String) ?? "") + " " + ((u["last_name"] as? String) ?? "")
        users[id] = name.trimmingCharacters(in: .whitespaces)
        if let st = u["status"] as? JSON {
            statuses[id] = TG.parseStatus(st)
            statusChanged()
        }
        if (u["type"] as? JSON)?["@type"] as? String == "userTypeBot" { bots.insert(id) }
        usersWork?.cancel()
        let work = DispatchWorkItem { NotificationCenter.default.post(name: .tgUsers, object: nil) }
        usersWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Имя отправителя для групповых чатов. Если имени ещё нет, запрашиваем его и возвращаем пустую строку.
    func senderName(_ m: Msg) -> String {
        if m.senderUser != 0 {
            if let n = users[m.senderUser] { return n }
            if !pendingUsers.contains(m.senderUser) {
                pendingUsers.insert(m.senderUser)
                send(["@type": "getUser", "user_id": m.senderUser]) { [weak self] r in
                    if r["@type"] as? String == "user" { self?.cacheUser(r) }
                }
            }
            return ""
        }
        if m.senderChat != 0 { return chats[m.senderChat]?.title ?? "" }
        return ""
    }

    // MARK: - Сообщения

    func openChat(_ id: Int64) { send(["@type": "openChat", "chat_id": id]) }

    func closeChat(_ id: Int64) { send(["@type": "closeChat", "chat_id": id]) }

    func markRead(chat: Int64, ids: [Int64]) {
        guard !ids.isEmpty else { return }
        send(["@type": "viewMessages", "chat_id": chat, "message_ids": ids, "force_read": true])
    }

    /// Страница истории, от новых к старым. from = 0 означает самое новое.
    func history(chatId: Int64, from: Int64, limit: Int = 40, _ done: @escaping ([Msg]) -> Void) {
        send(["@type": "getChatHistory", "chat_id": chatId, "from_message_id": from,
              "offset": 0, "limit": limit, "only_local": false]) { [weak self] r in
            let arr = (r["messages"] as? [Any]) ?? []
            let list = arr.compactMap { ($0 as? JSON).map(TG.parseMessage) }
            for m in list { self?.remember(chatId, m) }
            done(list)
        }
    }

    func sendText(chatId: Int64, text: String, replyTo: Int64 = 0, _ done: @escaping (String?) -> Void) {
        let content: JSON = [
            "@type": "inputMessageText",
            "text": ["@type": "formattedText", "text": text, "entities": []],
            "clear_draft": true
        ]
        var req: JSON = ["@type": "sendMessage", "chat_id": chatId, "input_message_content": content]
        if replyTo != 0 {
            req["reply_to"] = ["@type": "inputMessageReplyToMessage", "message_id": replyTo]
        }
        request(req, done)
    }

    // MARK: - Ответы

    /// Имя автора сообщения для строки ответа. В личных чатах, если имени ещё нет, берём название чата.
    func replyName(_ m: Msg, chat: Int64) -> String {
        if m.outgoing { return "Вы" }
        let n = senderName(m)
        if !n.isEmpty { return n }
        if chats[chat]?.isPrivate == true { return chats[chat]?.title ?? "" }
        return ""
    }

    /// Первая строка текста сообщения, у фото без подписи метка.
    static func previewText(_ m: Msg) -> String {
        let t = m.text.isEmpty ? (m.photo != nil ? "📷 Фото" : "") : m.text
        let line = t.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? t
        return String(line.prefix(120))
    }

    /// Выдержка из сообщения, на которое отвечают. Если её ещё нет, запрашивает у Telegram и сообщает через .tgReply.
    func cachedReply(chat: Int64, id: Int64) -> ReplyPreview? {
        let key = MsgKey(chat: chat, id: id)
        if let r = replyCache[key] { return r }
        guard !replyPending.contains(key) else { return nil }
        replyPending.insert(key)
        send(["@type": "getMessage", "chat_id": chat, "message_id": id]) { [weak self] r in
            guard let self = self else { return }
            self.replyPending.remove(key)
            var p = ReplyPreview(name: "", text: "Сообщение недоступно")
            if r["@type"] as? String == "message" {
                let m = TG.parseMessage(r)
                p = ReplyPreview(name: self.replyName(m, chat: chat), text: TG.previewText(m))
            }
            if self.replyCache.count > 300 { self.replyCache.removeAll() }
            self.replyCache[key] = p
            NotificationCenter.default.post(name: .tgReply, object: nil, userInfo: ["chatId": chat])
        }
        return nil
    }

    /// В каналах писать могут только владелец и админы с правом публикации.
    func canPost(in chat: ChatItem, _ done: @escaping (Bool) -> Void) {
        guard chat.isChannel else { done(true); return }
        send(["@type": "getSupergroup", "supergroup_id": chat.supergroupId]) { r in
            let status = r["status"] as? JSON
            let type = status?["@type"] as? String
            var ok = (type == "chatMemberStatusCreator")
            if type == "chatMemberStatusAdministrator" {
                ok = ((status?["rights"] as? JSON)?["can_post_messages"] as? Bool) ?? false
            }
            done(ok)
        }
    }

    // MARK: - Статусы и прочтение

    func loadUser(_ id: Int64) {
        guard id != 0 else { return }
        send(["@type": "getUser", "user_id": id]) { [weak self] r in
            if r["@type"] as? String == "user" { self?.cacheUser(r) }
        }
    }

    static func parseStatus(_ s: JSON) -> UserStatus {
        switch s["@type"] as? String ?? "" {
        case "userStatusOnline": return .online(expires: Int(i64(s["expires"])))
        case "userStatusOffline": return .offline(was: Int(i64(s["was_online"])))
        case "userStatusRecently": return .recently
        case "userStatusLastWeek": return .lastWeek
        case "userStatusLastMonth": return .lastMonth
        default: return .longAgo
        }
    }

    /// Склеиваем частые обновления статусов: шапка чата перерисуется не чаще раза в полсекунды.
    private func statusChanged() {
        statusWork?.cancel()
        let work = DispatchWorkItem { NotificationCenter.default.post(name: .tgStatus, object: nil) }
        statusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Строка статуса для шапки личного чата. nil, если статус ещё неизвестен.
    func statusText(_ id: Int64) -> String? {
        if bots.contains(id) { return "бот" }
        guard let s = statuses[id] else { return nil }
        switch s {
        case .online(let expires):
            if expires == 0 || expires > Int(Date().timeIntervalSince1970) { return "в сети" }
            return "был(а) недавно"
        case .offline(let was):
            return "был(а) в сети " + TG.lastSeen(was)
        case .recently:
            return "был(а) недавно"
        case .lastWeek:
            return "был(а) на этой неделе"
        case .lastMonth:
            return "был(а) в этом месяце"
        case .longAgo:
            return "был(а) давно"
        }
    }

    private static let hmFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy"
        return f
    }()
    private static let fullFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy HH:mm:ss"
        return f
    }()

    static func lastSeen(_ ts: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(ts))
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "сегодня в " + hmFormat.string(from: d) }
        if cal.isDateInYesterday(d) { return "вчера в " + hmFormat.string(from: d) }
        return dayFormat.string(from: d) + " в " + hmFormat.string(from: d)
    }

    static func fullDate(_ ts: Int) -> String {
        fullFormat.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    /// Когда собеседник прочитал моё сообщение (только личные чаты, Telegram хранит это не вечно).
    func readDate(chatId: Int64, messageId: Int64, _ done: @escaping (String) -> Void) {
        send(["@type": "getMessageReadDate", "chat_id": chatId, "message_id": messageId]) { r in
            switch r["@type"] as? String ?? "" {
            case "messageReadDateRead":
                done("Прочитано: " + TG.fullDate(Int(i64(r["read_date"]))))
            case "messageReadDateUnread":
                done("Ещё не прочитано")
            case "messageReadDateTooOld":
                done("Время прочтения недоступно: сообщение слишком старое")
            case "messageReadDateUserPrivacyRestricted":
                done("Собеседник скрыл время прочтения")
            case "messageReadDateMyPrivacyRestricted":
                done("Время прочтения скрыто вашими настройками приватности")
            default:
                done("Время прочтения недоступно")
            }
        }
    }

    // MARK: - Удалённые сообщения

    /// Запоминаем недавние сообщения: когда придёт удаление, от сообщения в TDLib уже ничего не остаётся.
    private func remember(_ chat: Int64, _ m: Msg) {
        guard Config.keepDeleted else { return }
        let key = MsgKey(chat: chat, id: m.id)
        if recent.updateValue(m, forKey: key) == nil { recentOrder.append(key) }
        if recentOrder.count > 600 {
            for k in recentOrder.prefix(100) { recent.removeValue(forKey: k) }
            recentOrder.removeFirst(100)
        }
    }

    private func addGhost(_ chat: Int64, _ m: Msg) {
        ghostList.append(GhostEntry(chat: chat, msg: m))
        if ghostList.count > 300 { ghostList.removeFirst(ghostList.count - 300) }
        saveGhostsSoon()
    }

    func ghosts(for chat: Int64) -> [Msg] {
        ghostList.filter { $0.chat == chat }.map { $0.msg }
    }

    func clearDeleted() {
        recent.removeAll()
        recentOrder.removeAll()
        ghostList.removeAll()
        ghostsWork?.cancel()
        try? FileManager.default.removeItem(at: TG.ghostsURL)
    }

    private func loadGhosts() {
        guard let data = try? Data(contentsOf: TG.ghostsURL),
              let list = try? JSONDecoder().decode([GhostEntry].self, from: data) else { return }
        ghostList = list
    }

    private func saveGhostsSoon() {
        ghostsWork?.cancel()
        let list = ghostList
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(list) {
                try? data.write(to: TG.ghostsURL, options: .atomic)
            }
        }
        ghostsWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: work)
    }

    // MARK: - Преобразование сообщений

    static func parseMessage(_ m: JSON) -> Msg {
        let sender = m["sender_id"] as? JSON
        let senderType = sender?["@type"] as? String
        let b = body(m["content"] as? JSON ?? [:])
        var state = 0
        if let ss = m["sending_state"] as? JSON {
            state = (ss["@type"] as? String == "messageSendingStateFailed") ? 2 : 1
        }
        var reply: Int64? = nil
        if let r = m["reply_to"] as? JSON, r["@type"] as? String == "messageReplyToMessage" {
            let rid = i64(r["message_id"])
            if rid != 0 { reply = rid }
        }
        return Msg(
            id: i64(m["id"]),
            text: b.text,
            date: Int(i64(m["date"])),
            outgoing: (m["is_outgoing"] as? Bool) ?? false,
            senderUser: senderType == "messageSenderUser" ? i64(sender?["user_id"]) : 0,
            senderChat: senderType == "messageSenderChat" ? i64(sender?["chat_id"]) : 0,
            photo: b.photo,
            sendState: state,
            replyTo: reply
        )
    }

    /// Для фото текстом остаётся только подпись, сама картинка идёт отдельно.
    static func body(_ c: JSON) -> (text: String, photo: PhotoRef?) {
        if c["@type"] as? String == "messagePhoto", let ref = photoRef(c["photo"] as? JSON) {
            return (((c["caption"] as? JSON)?["text"] as? String) ?? "", ref)
        }
        return (describe(c), nil)
    }

    /// Выбираем наименьший размер от 480 px по длинной стороне, а если таких нет, то самый крупный.
    private static func photoRef(_ photo: JSON?) -> PhotoRef? {
        guard let sizes = photo?["sizes"] as? [Any] else { return nil }
        var best: PhotoRef?
        var biggest: PhotoRef?
        for s in sizes {
            guard let s = s as? JSON, let f = s["photo"] as? JSON else { continue }
            let id = Int(i64(f["id"]))
            guard id != 0 else { continue }
            let cand = PhotoRef(fileId: id,
                                width: max(Int(i64(s["width"])), 1),
                                height: max(Int(i64(s["height"])), 1))
            let side = max(cand.width, cand.height)
            if let big = biggest {
                if side > max(big.width, big.height) { biggest = cand }
            } else {
                biggest = cand
            }
            guard let cur = best else { best = cand; continue }
            let curSide = max(cur.width, cur.height)
            if (curSide < 480 && side > curSide) || (curSide >= 480 && side >= 480 && side < curSide) {
                best = cand
            }
        }
        guard var result = best else { return nil }
        result.fullId = biggest?.fileId
        return result
    }

    // MARK: - Загрузка фото

    /// Скачивает фото (если ещё не скачано), уменьшает до 480 px и отдаёт на главном потоке.
    func image(for ref: PhotoRef, _ done: @escaping (UIImage?) -> Void) {
        let key = NSNumber(value: ref.fileId)
        if let img = imageCache.object(forKey: key) {
            done(img)
            return
        }
        if imageWaiters[ref.fileId] != nil {
            imageWaiters[ref.fileId]?.append(done)
            return
        }
        imageWaiters[ref.fileId] = [done]
        send(["@type": "downloadFile", "file_id": ref.fileId, "priority": 1,
              "offset": 0, "limit": 0, "synchronous": true]) { [weak self] r in
            guard let self = self else { return }
            let local = r["local"] as? JSON
            let path = (local?["path"] as? String) ?? ""
            let completed = (local?["is_downloading_completed"] as? Bool) ?? false
            guard r["@type"] as? String == "file", completed, !path.isEmpty else {
                self.finishImage(ref.fileId, nil)
                return
            }
            self.decodeQueue.async {
                let img = TG.thumbnail(path: path, maxPixel: 480)
                DispatchQueue.main.async {
                    if let img = img {
                        let cost = Int(img.size.width * img.scale * img.size.height * img.scale * 4)
                        self.imageCache.setObject(img, forKey: key, cost: cost)
                    }
                    self.finishImage(ref.fileId, img)
                }
            }
        }
    }

    /// Крупное фото для просмотра на весь экран: скачивается самый большой размер, сжимается до 2048 px, в кэш не кладётся.
    func fullImage(for ref: PhotoRef, _ done: @escaping (UIImage?) -> Void) {
        let fileId = ref.fullId ?? ref.fileId
        send(["@type": "downloadFile", "file_id": fileId, "priority": 32,
              "offset": 0, "limit": 0, "synchronous": true]) { [weak self] r in
            guard let self = self else { done(nil); return }
            let local = r["local"] as? JSON
            let path = (local?["path"] as? String) ?? ""
            let completed = (local?["is_downloading_completed"] as? Bool) ?? false
            guard r["@type"] as? String == "file", completed, !path.isEmpty else {
                done(nil)
                return
            }
            self.decodeQueue.async {
                let img = TG.thumbnail(path: path, maxPixel: 2048)
                DispatchQueue.main.async { done(img) }
            }
        }
    }

    private func finishImage(_ id: Int, _ img: UIImage?) {
        let list = imageWaiters.removeValue(forKey: id) ?? []
        for cb in list { cb(img) }
    }

    /// Декодирование сразу в маленький размер: большой оригинал в память не попадает.
    private static func thumbnail(path: String, maxPixel: Int) -> UIImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Текстовое представление содержимого. Медиа не грузим, показываем только метку.
    static func describe(_ c: JSON) -> String {
        let type = c["@type"] as? String ?? ""
        let caption = ((c["caption"] as? JSON)?["text"] as? String) ?? ""
        func withCaption(_ label: String) -> String {
            caption.isEmpty ? label : label + "\n" + caption
        }
        switch type {
        case "messageText":
            return ((c["text"] as? JSON)?["text"] as? String) ?? ""
        case "messagePhoto":
            return withCaption("📷 Фото")
        case "messageVideo":
            return withCaption("🎬 Видео")
        case "messageAnimation":
            return withCaption("GIF")
        case "messageAudio":
            return withCaption("🎵 Аудио")
        case "messageDocument":
            let name = ((c["document"] as? JSON)?["file_name"] as? String) ?? "Файл"
            return withCaption("📎 " + name)
        case "messageVoiceNote":
            return withCaption("🎤 Голосовое сообщение")
        case "messageVideoNote":
            return "⭕ Видеосообщение"
        case "messageSticker":
            let emoji = ((c["sticker"] as? JSON)?["emoji"] as? String) ?? ""
            return emoji + " Стикер"
        case "messagePoll":
            return "📊 Опрос"
        case "messageContact":
            return "👤 Контакт"
        case "messageLocation", "messageVenue":
            return "📍 Геопозиция"
        case "messageCall":
            return "📞 Звонок"
        case "messagePinMessage":
            return "📌 Сообщение закреплено"
        case "messageChatAddMembers", "messageChatJoinByLink", "messageChatJoinByRequest":
            return "Новые участники"
        case "messageChatChangeTitle":
            return "Название чата изменено"
        case "":
            return ""
        default:
            return "[" + type.replacingOccurrences(of: "message", with: "") + "]"
        }
    }
}
