//
//  TextDoublePageViewController.swift
//  Aidoku
//

import UIKit

class TextDoublePageViewController: UIViewController {
    enum Direction {
        case ltr
        case rtl
    }

    /// The page read first (lower index). In RTL / vertical mode it's displayed on the right.
    let leftPage: TextPage
    /// The page read second (higher index).
    let rightPage: TextPage
    let direction: Direction
    weak var parentReader: ReaderPagedTextViewController?

    private lazy var stackView: UIStackView = {
        let sv = UIStackView()
        sv.axis = .horizontal
        sv.distribution = .fillEqually
        return sv
    }()

    private(set) lazy var firstTextView = makeTextView()
    private(set) lazy var secondTextView = makeTextView()
    private lazy var dividerView: UIView = {
        let v = UIView()
        v.backgroundColor = .separator
        return v
    }()

    init(leftPage: TextPage, rightPage: TextPage, direction: Direction, parentReader: ReaderPagedTextViewController? = nil) {
        self.leftPage = leftPage
        self.rightPage = rightPage
        self.direction = direction
        self.parentReader = parentReader
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = ReaderTextTheme.getCurrentBackground()
        view.addSubview(stackView)
        view.addSubview(dividerView)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.translatesAutoresizingMaskIntoConstraints = false

        // RTL (vertical Japanese / Chinese books): first page sits on the right
        if direction == .rtl {
            stackView.addArrangedSubview(secondTextView)
            stackView.addArrangedSubview(firstTextView)
        } else {
            stackView.addArrangedSubview(firstTextView)
            stackView.addArrangedSubview(secondTextView)
        }

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: view.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dividerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            dividerView.topAnchor.constraint(equalTo: stackView.topAnchor, constant: 20),
            dividerView.bottomAnchor.constraint(equalTo: stackView.bottomAnchor, constant: -20),
            dividerView.widthAnchor.constraint(equalToConstant: 1)
        ])

        let mode = parentReader?.writingMode ?? .horizontal
        let insets = parentReader?.textInsets ?? .zero
        for (tv, page) in [(firstTextView, leftPage), (secondTextView, rightPage)] {
            tv.writingMode = mode
            tv.textInsets = insets
            tv.attributedText = page.attributedContent
            tv.highlightedRange = parentReader?.highlightRange(forPage: page)
        }
    }

    func setHighlight(_ range: NSRange?, onPage pageId: Int) {
        if pageId == leftPage.id {
            firstTextView.highlightedRange = range
            secondTextView.highlightedRange = nil
        } else if pageId == rightPage.id {
            secondTextView.highlightedRange = range
            firstTextView.highlightedRange = nil
        } else {
            firstTextView.highlightedRange = nil
            secondTextView.highlightedRange = nil
        }
    }

    private func makeTextView() -> NovelCoreTextView {
        let tv = NovelCoreTextView()
        tv.backgroundColor = ReaderTextTheme.getCurrentBackground()
        return tv
    }
}
