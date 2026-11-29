import UIKit
import CoreImage

/// Один экран на все шаги входа: ключи API → номер или QR → код → пароль (если включён).
final class AuthViewController: UIViewController, UITextFieldDelegate {
    private let titleLabel = UILabel()
    private let hintLabel = UILabel()
    private let qrView = UIImageView()
    private let linkButton = UIButton(type: .system)
    private let field = UITextField()
    private let button = UIButton(type: .system)
    private let altButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let errorLabel = UILabel()

    private var keyStage = 0        // 0 = вводим api_id, 1 = вводим api_hash
    private var pendingApiId = 0
    private var forcePhone = false  // на шаге QR пользователь выбрал вход по номеру
    private var qrLink = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        titleLabel.font = .boldSystemFont(ofSize: 28)
        titleLabel.textAlignment = .center

        hintLabel.font = .systemFont(ofSize: 15)
        hintLabel.textColor = .secondaryLabel
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0

        qrView.contentMode = .scaleAspectFit
        qrView.backgroundColor = .white
        qrView.layer.cornerRadius = 8
        qrView.clipsToBounds = true
        qrView.layer.magnificationFilter = .nearest
        qrView.isHidden = true

        linkButton.setTitle("Открыть в Telegram на этом телефоне", for: .normal)
        linkButton.titleLabel?.font = .systemFont(ofSize: 16)
        linkButton.addTarget(self, action: #selector(tapLink), for: .touchUpInside)
        linkButton.isHidden = true

        field.borderStyle = .roundedRect
        field.font = .systemFont(ofSize: 18)
        field.textAlignment = .center
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.delegate = self

        button.backgroundColor = .systemBlue
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = .boldSystemFont(ofSize: 17)
        button.layer.cornerRadius = 10
        button.addTarget(self, action: #selector(tapNext), for: .touchUpInside)

        altButton.titleLabel?.font = .systemFont(ofSize: 16)
        altButton.addTarget(self, action: #selector(tapAlt), for: .touchUpInside)
        altButton.isHidden = true

        errorLabel.font = .systemFont(ofSize: 14)
        errorLabel.textColor = .systemRed
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [titleLabel, hintLabel, qrView, linkButton,
                                                   field, button, altButton, spinner, errorLabel])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 40),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            qrView.heightAnchor.constraint(equalToConstant: 240),
            field.heightAnchor.constraint(equalToConstant: 48),
            button.heightAnchor.constraint(equalToConstant: 48)
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(render), name: .tgAuth, object: nil)
        render()
    }

    // MARK: - Отрисовка шага

    @objc private func render() {
        // Ссылка QR обновляется раз в минуту; если человек вводит номер, не сбиваем ему ввод.
        if forcePhone, case .qr = TG.shared.step { return }
        if case .qr = TG.shared.step {} else { forcePhone = false }

        spinner.stopAnimating()
        button.isEnabled = true
        altButton.isEnabled = true
        errorLabel.text = nil
        field.text = ""
        field.isSecureTextEntry = false
        field.textContentType = nil
        qrView.isHidden = true
        linkButton.isHidden = true
        altButton.isHidden = true

        switch TG.shared.step {
        case .starting:
            layout(title: "LiteGram", hint: "Подключение…", buttonTitle: nil)
        case .needKeys:
            renderKeys()
        case .phone:
            showPhoneEntry(altTitle: "Войти по QR-коду")
        case .qr(let link):
            showQR(link)
        case .code:
            field.textContentType = .oneTimeCode
            layout(title: "Код из Telegram",
                   hint: "Код придёт в приложение Telegram на другом устройстве или по SMS",
                   buttonTitle: "Войти", placeholder: "12345", keyboard: .numberPad)
        case .password:
            field.isSecureTextEntry = true
            layout(title: "Пароль",
                   hint: "Включена двухэтапная проверка. Введите облачный пароль.",
                   buttonTitle: "Войти", placeholder: "Пароль", keyboard: .default)
        case .ready:
            break
        case .unsupported(let message):
            layout(title: "LiteGram", hint: message, buttonTitle: nil)
        }
    }

    private func showPhoneEntry(altTitle: String) {
        qrView.isHidden = true
        linkButton.isHidden = true
        layout(title: "Ваш номер",
               hint: "В международном формате, например +4915112345678",
               buttonTitle: "Далее", placeholder: "+…", keyboard: .phonePad)
        altButton.setTitle(altTitle, for: .normal)
        altButton.isHidden = false
    }

    private func showQR(_ link: String) {
        qrLink = link
        layout(title: "Вход по QR-коду",
               hint: "Откройте Telegram на другом устройстве: Настройки → Устройства → Подключить устройство, и наведите камеру на код.",
               buttonTitle: nil)
        qrView.image = AuthViewController.qrImage(link)
        qrView.isHidden = false
        linkButton.isHidden = false
        altButton.setTitle("Войти по номеру", for: .normal)
        altButton.isHidden = false
    }

    private func renderKeys() {
        if keyStage == 0 {
            layout(title: "Ключи API",
                   hint: "Нужны ваши api_id и api_hash с my.telegram.org (API development tools). Введите api_id:",
                   buttonTitle: "Далее", placeholder: "api_id", keyboard: .numberPad)
        } else {
            layout(title: "Ключи API", hint: "Теперь api_hash:",
                   buttonTitle: "Сохранить", placeholder: "api_hash", keyboard: .asciiCapable)
        }
    }

    private func layout(title: String, hint: String, buttonTitle: String?,
                        placeholder: String? = nil, keyboard: UIKeyboardType = .default) {
        titleLabel.text = title
        hintLabel.text = hint
        let showInput = (buttonTitle != nil)
        field.isHidden = !showInput
        button.isHidden = !showInput
        if let buttonTitle = buttonTitle {
            button.setTitle(buttonTitle, for: .normal)
            field.placeholder = placeholder
            field.keyboardType = keyboard
            field.reloadInputViews()
            field.becomeFirstResponder()
        } else {
            field.resignFirstResponder()
        }
    }

    /// QR из ссылки входа: белый фон и поля вокруг, чтобы код читался и в тёмной теме.
    private static func qrImage(_ text: String) -> UIImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        let side = scaled.extent.width
        let margin: CGFloat = 32
        let size = CGSize(width: side + margin * 2, height: side + margin * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.cgContext.interpolationQuality = .none
            UIImage(cgImage: cg).draw(in: CGRect(x: margin, y: margin, width: side, height: side))
        }
    }

    // MARK: - Действия

    @objc private func tapLink() {
        if let url = URL(string: qrLink) { UIApplication.shared.open(url) }
    }

    @objc private func tapAlt() {
        errorLabel.text = nil
        switch TG.shared.step {
        case .phone:
            spinner.startAnimating()
            altButton.isEnabled = false
            TG.shared.requestQR { [weak self] error in
                guard let self = self else { return }
                self.spinner.stopAnimating()
                self.altButton.isEnabled = true
                if let error = error { self.errorLabel.text = AuthViewController.friendly(error) }
            }
        case .qr:
            if forcePhone {
                forcePhone = false
                render()
            } else {
                forcePhone = true
                field.text = ""
                showPhoneEntry(altTitle: "Показать QR-код")
            }
        default:
            break
        }
    }

    @objc private func tapNext() {
        let text = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        errorLabel.text = nil

        switch TG.shared.step {
        case .needKeys:
            if keyStage == 0 {
                guard let id = Int(text), id > 0 else {
                    errorLabel.text = "api_id это число"
                    return
                }
                pendingApiId = id
                keyStage = 1
                field.text = ""
                renderKeys()
            } else {
                keyStage = 0
                TG.shared.saveKeys(apiId: pendingApiId, apiHash: text)
            }
        case .phone:
            submit { TG.shared.submitPhone(text, $0) }
        case .qr:
            // Номер можно ввести и пока TDLib ждёт подтверждения QR: он сам вернётся к входу по номеру.
            if forcePhone { submit { TG.shared.submitPhone(text, $0) } }
        case .code:
            submit { TG.shared.submitCode(text, $0) }
        case .password:
            submit { TG.shared.submitPassword(text, $0) }
        default:
            break
        }
    }

    private func submit(_ action: (@escaping (String?) -> Void) -> Void) {
        button.isEnabled = false
        spinner.startAnimating()
        action { [weak self] error in
            // При успехе экран перерисует render() по смене шага авторизации.
            guard let self = self, let error = error else { return }
            self.spinner.stopAnimating()
            self.button.isEnabled = true
            self.errorLabel.text = AuthViewController.friendly(error)
        }
    }

    private static func friendly(_ message: String) -> String {
        if message.contains("API_ID_INVALID") {
            if !Config.keysAreBuiltIn { Config.save(apiId: 0, apiHash: "") }
            return "Неверные api_id или api_hash. Закройте приложение, откройте снова и введите ключи заново."
        }
        if message.contains("PHONE_NUMBER_INVALID") { return "Неверный номер телефона" }
        if message.contains("PHONE_CODE_INVALID") { return "Неверный код" }
        if message.contains("PHONE_CODE_EXPIRED") { return "Код истёк, закройте приложение и войдите заново" }
        if message.contains("PASSWORD_HASH_INVALID") { return "Неверный пароль" }
        if message.contains("FLOOD") { return "Слишком много попыток, подождите и повторите позже" }
        return message
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        tapNext()
        return true
    }
}
