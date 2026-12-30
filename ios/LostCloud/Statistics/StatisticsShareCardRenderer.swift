import UIKit

/// Renders a crisp 1080x1350 monthly recap card using UIGraphicsImageRenderer (iOS 15.4+).
enum StatisticsShareCardRenderer {
    static func render(
        recap: MonthlyRecapData,
        dark: Bool,
        accent: UIColor = AppAccent.currentUIColor
    ) -> UIImage {
        let size = CGSize(width: 1080, height: 1350)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let bgTop = dark
            ? UIColor(red: 22/255, green: 20/255, blue: 25/255, alpha: 1)
            : UIColor(red: 255/255, green: 250/255, blue: 246/255, alpha: 1)
        let bgBottom = dark
            ? UIColor(red: 10/255, green: 10/255, blue: 12/255, alpha: 1)
            : UIColor(red: 242/255, green: 241/255, blue: 246/255, alpha: 1)
        let primary = dark
            ? UIColor(red: 245/255, green: 245/255, blue: 247/255, alpha: 1)
            : UIColor(red: 20/255, green: 20/255, blue: 24/255, alpha: 1)
        let secondary = dark
            ? UIColor(red: 170/255, green: 172/255, blue: 180/255, alpha: 1)
            : UIColor(red: 92/255, green: 94/255, blue: 104/255, alpha: 1)
        let tileBg = dark
            ? UIColor.white.withAlphaComponent(0.07)
            : UIColor.black.withAlphaComponent(0.045)
        let tileBorder = dark
            ? UIColor.white.withAlphaComponent(0.10)
            : UIColor.black.withAlphaComponent(0.08)

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colorSpace = CGColorSpaceCreateDeviceRGB()

            // Background linear gradient
            if let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [bgTop.cgColor, bgBottom.cgColor] as CFArray,
                locations: [0, 1]
            ) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }

            // Warm accent glow in top-right corner
            if let glow = CGGradient(
                colorsSpace: colorSpace,
                colors: [accent.withAlphaComponent(dark ? 0.28 : 0.16).cgColor, accent.withAlphaComponent(0).cgColor] as CFArray,
                locations: [0, 1]
            ) {
                cg.drawRadialGradient(
                    glow,
                    startCenter: CGPoint(x: size.width - 120, y: 120),
                    startRadius: 20,
                    endCenter: CGPoint(x: size.width - 120, y: 120),
                    endRadius: 620,
                    options: []
                )
            }

            let margin: CGFloat = 76
            let contentWidth = size.width - margin * 2
            var y: CGFloat = 84

            // Header row: LOSTCLOUD + timezone
            drawText(
                "LOSTCLOUD",
                in: CGRect(x: margin, y: y, width: contentWidth * 0.55, height: 34),
                font: .systemFont(ofSize: 24, weight: .bold),
                color: accent,
                kern: 3.0
            )
            drawText(
                recap.timezone,
                in: CGRect(x: margin + contentWidth * 0.5, y: y + 2, width: contentWidth * 0.5, height: 32),
                font: .systemFont(ofSize: 22, weight: .medium),
                color: secondary,
                alignment: .right
            )
            y += 66

            // Month title
            drawText(
                recap.monthTitle,
                in: CGRect(x: margin, y: y, width: contentWidth, height: 64),
                font: .systemFont(ofSize: 50, weight: .bold),
                color: primary
            )
            y += 80

            // Hero listening time (scales down gracefully for 1 000+ hour totals)
            let heroText = StatisticsFormatting.compactDuration(recap.totalSeconds)
            let heroFont = fittingFont(
                for: heroText,
                maxWidth: contentWidth,
                maxSize: 94,
                minSize: 52,
                weight: .bold,
                monospacedDigits: true
            )
            drawText(
                heroText,
                in: CGRect(x: margin, y: y, width: contentWidth, height: 112),
                font: heroFont,
                color: primary
            )
            y += 112
            drawText(
                "время прослушивания",
                in: CGRect(x: margin, y: y, width: contentWidth, height: 36),
                font: .systemFont(ofSize: 26, weight: .medium),
                color: secondary
            )
            y += 68

            // Two stat tiles: Active days + Best day
            let tileGap: CGFloat = 24
            let tileWidth = (contentWidth - tileGap) / 2
            let tileHeight: CGFloat = 148
            let bestText = recap.bestDay.map {
                "\(StatisticsFormatting.dayShort($0.date)) · \(StatisticsFormatting.compactDuration($0.seconds))"
            } ?? "—"

            drawStatTile(
                rect: CGRect(x: margin, y: y, width: tileWidth, height: tileHeight),
                title: "Активные дни",
                value: "\(recap.activeDays) из \(recap.daysInMonth)",
                fill: tileBg,
                border: tileBorder,
                titleColor: secondary,
                valueColor: primary
            )
            drawStatTile(
                rect: CGRect(x: margin + tileWidth + tileGap, y: y, width: tileWidth, height: tileHeight),
                title: "Лучший день",
                value: bestText,
                fill: tileBg,
                border: tileBorder,
                titleColor: secondary,
                valueColor: primary
            )
            y += tileHeight + 52

            // Top 3 Tracks
            if !recap.topTracks.isEmpty {
                drawText(
                    "ТОП-3 ТРЕКА",
                    in: CGRect(x: margin, y: y, width: contentWidth, height: 34),
                    font: .systemFont(ofSize: 22, weight: .bold),
                    color: secondary,
                    kern: 2.2
                )
                y += 46

                let rowHeight: CGFloat = 128
                let rowGap: CGFloat = 18
                for track in recap.topTracks.prefix(3) {
                    let rect = CGRect(x: margin, y: y, width: contentWidth, height: rowHeight)
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: 24)
                    tileBg.setFill()
                    path.fill()
                    tileBorder.setStroke()
                    path.lineWidth = 1.5
                    path.stroke()

                    drawText(
                        "\(track.rank)",
                        in: CGRect(x: rect.minX + 28, y: rect.minY + 42, width: 40, height: 44),
                        font: .monospacedDigitSystemFont(ofSize: 32, weight: .bold),
                        color: track.rank == 1 ? accent : secondary
                    )

                    let durationWidth: CGFloat = 210
                    let textX = rect.minX + 82
                    let textWidth = rect.width - 82 - durationWidth - 36
                    drawText(
                        track.title,
                        in: CGRect(x: textX, y: rect.minY + (track.artist.isEmpty ? 42 : 26), width: textWidth, height: 42),
                        font: .systemFont(ofSize: 31, weight: .semibold),
                        color: primary
                    )
                    if !track.artist.isEmpty {
                        drawText(
                            track.artist,
                            in: CGRect(x: textX, y: rect.minY + 72, width: textWidth, height: 34),
                            font: .systemFont(ofSize: 24, weight: .regular),
                            color: secondary
                        )
                    }
                    let durationText = StatisticsFormatting.compactDuration(track.seconds)
                    let durationFont = fittingFont(
                        for: durationText,
                        maxWidth: durationWidth,
                        maxSize: 26,
                        minSize: 18,
                        weight: .semibold,
                        monospacedDigits: true
                    )
                    drawText(
                        durationText,
                        in: CGRect(x: rect.maxX - durationWidth - 28, y: rect.minY + 46, width: durationWidth, height: 38),
                        font: durationFont,
                        color: secondary,
                        alignment: .right
                    )
                    y += rowHeight + rowGap
                }
            }

            // Footer: Top Artist if available
            if let topArtist = recap.topArtist {
                let footerRect = CGRect(x: margin, y: size.height - 140, width: contentWidth, height: 74)
                let path = UIBezierPath(roundedRect: footerRect, cornerRadius: 20)
                tileBg.setFill()
                path.fill()
                let artistDuration = StatisticsFormatting.compactDuration(topArtist.seconds)
                let artistDurationFont = fittingFont(
                    for: artistDuration,
                    maxWidth: 190,
                    maxSize: 25,
                    minSize: 18,
                    weight: .bold,
                    monospacedDigits: true
                )
                drawText(
                    "Главный исполнитель: \(topArtist.artist)",
                    in: CGRect(x: footerRect.minX + 26, y: footerRect.minY + 21, width: footerRect.width - 250, height: 34),
                    font: .systemFont(ofSize: 25, weight: .semibold),
                    color: primary
                )
                drawText(
                    artistDuration,
                    in: CGRect(x: footerRect.maxX - 216, y: footerRect.minY + 21, width: 190, height: 34),
                    font: artistDurationFont,
                    color: accent,
                    alignment: .right
                )
            }
        }
    }

    private static func drawStatTile(
        rect: CGRect,
        title: String,
        value: String,
        fill: UIColor,
        border: UIColor,
        titleColor: UIColor,
        valueColor: UIColor
    ) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 24)
        fill.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 1.5
        path.stroke()

        let textWidth = rect.width - 56
        drawText(
            title,
            in: CGRect(x: rect.minX + 28, y: rect.minY + 28, width: textWidth, height: 32),
            font: .systemFont(ofSize: 24, weight: .medium),
            color: titleColor
        )
        let valueFont = fittingFont(
            for: value,
            maxWidth: textWidth,
            maxSize: 34,
            minSize: 20,
            weight: .bold,
            monospacedDigits: true
        )
        drawText(
            value,
            in: CGRect(x: rect.minX + 28, y: rect.minY + 72, width: textWidth, height: 48),
            font: valueFont,
            color: valueColor
        )
    }

    private static func fittingFont(
        for text: String,
        maxWidth: CGFloat,
        maxSize: CGFloat,
        minSize: CGFloat,
        weight: UIFont.Weight,
        monospacedDigits: Bool
    ) -> UIFont {
        var size = maxSize
        while size > minSize {
            let font = monospacedDigits
                ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                : UIFont.systemFont(ofSize: size, weight: weight)
            let measured = (text as NSString).size(withAttributes: [.font: font]).width
            if measured <= maxWidth { return font }
            size -= 2
        }
        return monospacedDigits
            ? UIFont.monospacedDigitSystemFont(ofSize: minSize, weight: weight)
            : UIFont.systemFont(ofSize: minSize, weight: weight)
    }

    private static func drawText(
        _ text: String,
        in rect: CGRect,
        font: UIFont,
        color: UIColor,
        alignment: NSTextAlignment = .left,
        kern: CGFloat = 0
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        if kern != 0 {
            attrs[.kern] = kern
        }
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
    }
}
