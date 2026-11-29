import UIKit
import ImageIO
import TDLibFramework

typealias JSON = [String: Any]

extension Notification.Name {
    static let tgAuth = Notification.Name("lg.auth")
    static let tgChats = Notification.Name("lg.chats")
    static let tgUsers = Notification.Name("lg.users")
    static let tgMessage = Notification.Name("lg.message")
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
}

struct Msg {
    var id: Int64
    var text: String
    var date: Int
    var outgoing: Bool
    var senderUser: Int64
    var senderChat: Int64
    var photo: PhotoRef? = nil
}

/// Ссылка на файл фото нужного размера. Сам файл скачивается только когда сообщение попало на экран.
struct PhotoRef {
    var fileId: Int
    var width: Int
    var height: Int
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

    // MARK: - Запуск

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.imageCache.removeAllObjects() }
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

        case "updateNewMessage":
            if let m = o["message"] as? JSON {
                post(chatId: i64(m["chat_id"]), .new(TG.parseMessage(m)))
            }

        case "updateMessageSendSucceeded":
            if let m = o["message"] as? JSON {
                post(chatId: i64(m["chat_id"]), .replaced(old: i64(o["old_message_id"]), TG.parseMessage(m)))
            }

        case "updateMessageContent":
            let b = TG.body(o["new_content"] as? JSON ?? [:])
            post(chatId: i64(o["chat_id"]),
                 .edited(id: i64(o["message_id"]), text: b.text, photo: b.photo))

        case "updateDeleteMessages":
            if (o["is_permanent"] as? Bool) == true {
                let ids = (o["message_ids"] as? [Any] ?? []).map { i64($0) }
                post(chatId: i64(o["chat_id"]), .deleted(ids))
            }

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
        if let t = c["type"] as? JSON {
            let tt = t["@type"] as? String ?? ""
            item.isPrivate = (tt == "chatTypePrivate" || tt == "chatTypeSecret")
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
              "offset": 0, "limit": limit, "only_local": false]) { r in
            let arr = (r["messages"] as? [Any]) ?? []
            done(arr.compactMap { ($0 as? JSON).map(TG.parseMessage) })
        }
    }

    func sendText(chatId: Int64, text: String, _ done: @escaping (String?) -> Void) {
        let content: JSON = [
            "@type": "inputMessageText",
            "text": ["@type": "formattedText", "text": text, "entities": []],
            "clear_draft": true
        ]
        request(["@type": "sendMessage", "chat_id": chatId, "input_message_content": content], done)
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

    // MARK: - Преобразование сообщений

    static func parseMessage(_ m: JSON) -> Msg {
        let sender = m["sender_id"] as? JSON
        let senderType = sender?["@type"] as? String
        let b = body(m["content"] as? JSON ?? [:])
        return Msg(
            id: i64(m["id"]),
            text: b.text,
            date: Int(i64(m["date"])),
            outgoing: (m["is_outgoing"] as? Bool) ?? false,
            senderUser: senderType == "messageSenderUser" ? i64(sender?["user_id"]) : 0,
            senderChat: senderType == "messageSenderChat" ? i64(sender?["chat_id"]) : 0,
            photo: b.photo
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
        for s in sizes {
            guard let s = s as? JSON, let f = s["photo"] as? JSON else { continue }
            let id = Int(i64(f["id"]))
            guard id != 0 else { continue }
            let cand = PhotoRef(fileId: id,
                                width: max(Int(i64(s["width"])), 1),
                                height: max(Int(i64(s["height"])), 1))
            guard let cur = best else { best = cand; continue }
            let side = max(cand.width, cand.height)
            let curSide = max(cur.width, cur.height)
            if (curSide < 480 && side > curSide) || (curSide >= 480 && side >= 480 && side < curSide) {
                best = cand
            }
        }
        return best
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
