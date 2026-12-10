//
//  TextSinglePageViewController.swift
//  Aidoku
//

import UIKit

class TextSinglePageViewController: UIViewController {
    let page: TextPage
    weak var parentReader: ReaderPagedTextViewController?

    private(set) lazy var textView: NovelCoreTextView = {
        let tv = NovelCoreTextView()
        tv.backgroundColor = ReaderTextTheme.getCurrentBackground()
        return tv
    }()

    init(page: TextPage, parentReader: ReaderPagedTextViewController? = nil) {
        self.page = page
        self.parentReader = parentReader
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = ReaderTextTheme.getCurrentBackground()
        view.addSubview(textView)
        textView.translatesAutoresizingMaskIntoConstraints = false

        // Pin to view edges (not safe area) so text doesn't shift when bars hide/show.
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        textView.writingMode = parentReader?.writingMode ?? .horizontal
        textView.textInsets = parentReader?.textInsets ?? .zero
        textView.attributedText = page.attributedContent
        textView.highlightedRange = parentReader?.highlightRange(forPage: page)
    }

    /// Update the highlighted range (TTS sentence / search hit) without rebuilding the page.
    func setHighlight(_ range: NSRange?) {
        textView.highlightedRange = range
    }
}
