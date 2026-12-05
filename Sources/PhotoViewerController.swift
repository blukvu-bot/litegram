import UIKit

/// Просмотр фото на весь экран: сначала показывается уже загруженное превью, потом подменяется крупным.
/// Двойное касание увеличивает, щипок масштабирует, смахивание вниз или крестик закрывает.
final class PhotoViewerController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let ref: PhotoRef
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let closeButton = UIButton(type: .system)
    private let errorLabel = UILabel()
    private var hasFull = false

    init(ref: PhotoRef) {
        self.ref = ref
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        scroll.frame = view.bounds
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scroll.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        view.addSubview(spinner)

        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.text = "Не удалось загрузить фото"
        errorLabel.textColor = .white
        errorLabel.font = .systemFont(ofSize: 15)
        errorLabel.isHidden = true
        view.addSubview(errorLabel)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        let cfg = UIImage.SymbolConfiguration(pointSize: 30)
        closeButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: cfg), for: .normal)
        closeButton.tintColor = UIColor.white.withAlphaComponent(0.85)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            closeButton.widthAnchor.constraint(equalToConstant: 40),
            closeButton.heightAnchor.constraint(equalToConstant: 40)
        ])

        spinner.startAnimating()
        // Превью уже есть в кэше, поэтому появляется мгновенно.
        TG.shared.image(for: ref) { [weak self] img in
            guard let self = self, !self.hasFull, let img = img else { return }
            self.imageView.image = img
        }
        TG.shared.fullImage(for: ref) { [weak self] img in
            guard let self = self else { return }
            self.spinner.stopAnimating()
            if let img = img {
                self.hasFull = true
                self.imageView.image = img
            } else if self.imageView.image == nil {
                self.errorLabel.isHidden = false
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if scroll.zoomScale == 1 {
            imageView.frame = scroll.bounds
            scroll.contentSize = scroll.bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        if scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: true)
        } else {
            let scale: CGFloat = 2.5
            let p = g.location(in: imageView)
            let w = scroll.bounds.width / scale
            let h = scroll.bounds.height / scale
            scroll.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
        }
    }

    /// Смахивание вниз закрывает просмотр, пока фото не увеличено.
    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard scroll.zoomScale <= 1.01 else { return }
        let dy = g.translation(in: view).y
        switch g.state {
        case .changed:
            scroll.transform = CGAffineTransform(translationX: 0, y: dy)
            view.backgroundColor = UIColor.black.withAlphaComponent(max(0.3, 1 - abs(dy) / 400))
        case .ended, .cancelled:
            let v = g.velocity(in: view).y
            if abs(dy) > 120 || abs(v) > 900 {
                dismiss(animated: true)
            } else {
                UIView.animate(withDuration: 0.2) {
                    self.scroll.transform = .identity
                    self.view.backgroundColor = .black
                }
            }
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
