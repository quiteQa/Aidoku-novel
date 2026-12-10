//
//  NovelCoverGenerator.swift
//  Aidoku
//

import UIKit

enum NovelCoverGenerator {
    private static let palettes: [(UIColor, UIColor)] = [
        (UIColor(red: 0.16, green: 0.22, blue: 0.34, alpha: 1), UIColor(red: 0.09, green: 0.12, blue: 0.2, alpha: 1)),
        (UIColor(red: 0.33, green: 0.18, blue: 0.22, alpha: 1), UIColor(red: 0.18, green: 0.09, blue: 0.12, alpha: 1)),
        (UIColor(red: 0.15, green: 0.28, blue: 0.25, alpha: 1), UIColor(red: 0.08, green: 0.16, blue: 0.14, alpha: 1)),
        (UIColor(red: 0.28, green: 0.23, blue: 0.16, alpha: 1), UIColor(red: 0.16, green: 0.13, blue: 0.09, alpha: 1)),
        (UIColor(red: 0.24, green: 0.19, blue: 0.34, alpha: 1), UIColor(red: 0.13, green: 0.1, blue: 0.2, alpha: 1))
    ]

    static func generateCover(
        title: String,
        author: String? = nil,
        size: CGSize = CGSize(width: 480, height: 720)
    ) -> UIImage {
        let hash = abs(title.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        let palette = palettes[hash % palettes.count]

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cgContext = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)

            // Gradient background
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [palette.0.cgColor, palette.1.cgColor] as CFArray,
                locations: [0, 1]
            ) {
                cgContext.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            } else {
                palette.0.setFill()
                cgContext.fill(rect)
            }

            // Book spine crease & inner border frame
            UIColor(white: 1, alpha: 0.09).setFill()
            cgContext.fill(CGRect(x: 0, y: 0, width: 22, height: size.height))
            UIColor(white: 0, alpha: 0.22).setFill()
            cgContext.fill(CGRect(x: 22, y: 0, width: 3, height: size.height))

            let frameRect = CGRect(x: 46, y: 48, width: size.width - 78, height: size.height - 96)
            let framePath = UIBezierPath(roundedRect: frameRect, cornerRadius: 8)
            framePath.lineWidth = 1.5
            UIColor(white: 1, alpha: 0.22).setStroke()
            framePath.stroke()

            // Title text
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = cleanTitle.isEmpty ? NSLocalizedString("UNTITLED") : cleanTitle

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .left
            paragraph.lineSpacing = 8
            paragraph.lineBreakMode = .byWordWrapping

            let serifDescriptor = UIFont.systemFont(ofSize: 42, weight: .bold)
                .fontDescriptor
                .withDesign(.serif)
            let titleFont = serifDescriptor.map { UIFont(descriptor: $0, size: 42) }
                ?? UIFont.systemFont(ofSize: 42, weight: .bold)

            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: UIColor(white: 0.97, alpha: 1),
                .paragraphStyle: paragraph
            ]
            let titleRect = CGRect(
                x: frameRect.minX + 28,
                y: frameRect.minY + 48,
                width: frameRect.width - 56,
                height: frameRect.height * 0.62
            )
            (displayTitle as NSString).draw(
                with: titleRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: titleAttributes,
                context: nil
            )

            // Decorative divider
            let dividerY = frameRect.maxY - 96
            UIColor(white: 1, alpha: 0.28).setFill()
            cgContext.fill(CGRect(x: frameRect.minX + 28, y: dividerY, width: 56, height: 2))

            // Author or Novel subtitle
            let subtitleText = (author?.isEmpty == false) ? author! : NSLocalizedString("NOVEL")
            let subtitleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .medium),
                .foregroundColor: UIColor(white: 0.85, alpha: 0.9)
            ]
            let subtitleRect = CGRect(
                x: frameRect.minX + 28,
                y: dividerY + 18,
                width: frameRect.width - 56,
                height: 44
            )
            (subtitleText as NSString).draw(
                with: subtitleRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: subtitleAttrs,
                context: nil
            )
        }
    }
}
