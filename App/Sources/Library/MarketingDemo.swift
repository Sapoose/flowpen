import UIKit

/// `-uitest -marketing`: a realistic demo library for the marketing screenshots
/// (UITests/MarketingShots.swift). Never active for real users (needs `-uitest`).
enum MarketingDemo {
    static var isOn: Bool { TestMode.isUITest && ProcessInfo.processInfo.arguments.contains("-marketing") }

    static let worksheetTitle = "Calculus · Worksheet 5"
    private static let pageSize = CGSize(width: 595.2, height: 841.8)
    private static let margin: CGFloat = 56

    // MARK: Library

    @MainActor
    static func seed(_ store: LibraryStore) {
        let now = Date()
        func stamp(_ nb: Notebook, color: Theme.TileColor, symbol: String, ago: TimeInterval, favorite: Bool = false) {
            var n = nb
            n.color = color
            n.symbol = symbol
            n.openedAt = now.addingTimeInterval(-ago)
            store.update(n)
            if favorite { store.setFavorite(true, for: n.id) }
        }
        let variants: [(String, String, String, String, Theme.TileColor, String, TimeInterval)] = [
            ("Cell Biology", "Membranes, organelles and transport",
             "Cells exchange matter with their surroundings through the plasma membrane. Passive transport moves molecules down a concentration gradient; active transport uses ATP to move them against it.",
             "Biology", .moss, "leaf", 700_000),
            ("World History", "The age of revolutions",
             "The late eighteenth century saw upheaval across the Atlantic world: the American, French and Haitian revolutions each redefined citizenship and sovereignty.",
             "History", .sun, "globe.europe.africa", 520_000),
            ("Organic Chemistry", "Reaction mechanisms, week 4",
             "Nucleophilic substitution proceeds by SN1 or SN2 pathways depending on the substrate, nucleophile, leaving group and solvent.",
             "Chemistry", .coral, "flask", 260_000),
            ("Mechanics", "Newton's laws, energy and momentum",
             "A net force on a body changes its momentum at a rate equal to the force. Work done by the net force equals the change in kinetic energy.",
             "Physics", .lagoon, "atom", 90_000),
            ("Linear Algebra", "Vectors, matrices and eigenvalues",
             "A square matrix A has an eigenvalue λ when A v = λ v for some non-zero vector v. The eigenvalues are the roots of det(A − λI) = 0.",
             "Mathematics", .slate, "square.grid.3x3", 170_000),
        ]
        for (title, sub, text, folder, color, symbol, ago) in variants {
            let url = SamplePDF.makeVariant(title: title, subtitle: sub, text: text, pages: 6)
            if let nb = try? store.importPDF(from: url, title: title, folder: folder) {
                stamp(nb, color: color, symbol: symbol, ago: ago, favorite: title == "Mechanics")
            }
        }
        if let nb = try? store.createBlankNotebook(title: "Spanish Vocabulary", folder: "Languages",
                                                   paper: .lined, color: .rose, symbol: "character.book.closed") {
            stamp(nb, color: .rose, symbol: "character.book.closed", ago: 400_000)
        }
        if let nb = try? store.importPDF(from: SamplePDF.make(), title: "Calculus Lecture Notes", folder: "Mathematics") {
            stamp(nb, color: .plum, symbol: "sum", ago: 7_200)
        }
        if let nb = try? store.importPDF(from: makeWorksheet(), title: worksheetTitle, folder: "Mathematics") {
            stamp(nb, color: .ink, symbol: "function", ago: 60)
            writeInk(for: nb.id, store: store)
        }
    }

    /// The student's handwriting on page 1 (see MarketingInk.swift), written as `.ink` files.
    @MainActor
    private static func writeInk(for id: UUID, store: LibraryStore) {
        guard let src = PDFDocumentLoader.pageCount(store.pdfURL(for: id)), src > 0 else { return }
        let meta = NotebookMeta(pages: (0..<src).map { PageRef(id: UUID(), kind: .pdf(index: $0, crop: nil)) },
                                lastPageID: nil)
        try? store.saveMeta(meta, for: id)
        let ink = InkStore(folder: store.inkFolder(for: id))
        ink.write(MarketingInk.drawing(MarketingInk.page1), for: meta.pages[0].id)
        ink.flush()
    }

    // MARK: Worksheet PDF

    static func makeWorksheet() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Worksheet 5.pdf")
        try? FileManager.default.removeItem(at: url)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: worksheetTitle]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize), format: format)
        try? renderer.writePDF(to: url) { ctx in
            page1(ctx)
            page2(ctx)
        }
        return url
    }

    private static let ink = UIColor(red: 0.106, green: 0.098, blue: 0.082, alpha: 1)
    private static let grey = UIColor(white: 0.42, alpha: 1)

    private static func body(_ size: CGFloat = 11.5, weight: UIFont.Weight = .regular,
                             color: UIColor = ink) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3.5
        return [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: p]
    }

    private static func text(_ s: String, _ x: CGFloat, _ y: CGFloat, width: CGFloat = 463,
                             _ attrs: [NSAttributedString.Key: Any] = body()) {
        NSAttributedString(string: s, attributes: attrs).draw(in: CGRect(x: x, y: y, width: width, height: 200))
    }

    private static func number(_ n: Int, _ y: CGFloat) {
        text("\(n).", margin, y, width: 20, body(11.5, weight: .bold))
    }

    private static func header(_ ctx: UIGraphicsPDFRendererContext, title: String) {
        ctx.beginPage()
        UIColor.white.setFill()
        UIRectFill(CGRect(origin: .zero, size: pageSize))
        let eyebrow: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8.5, weight: .semibold), .foregroundColor: grey, .kern: 1.4]
        NSAttributedString(string: "MATH 151  ·  CALCULUS I", attributes: eyebrow).draw(at: CGPoint(x: margin, y: 44))
        let right = NSAttributedString(string: "WORKSHEET 5", attributes: eyebrow)
        right.draw(at: CGPoint(x: pageSize.width - margin - right.size().width, y: 44))
        NSAttributedString(string: title, attributes: [
            .font: UIFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: ink])
            .draw(at: CGPoint(x: margin, y: 58))
    }

    private static func footer(_ n: Int) {
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 8.5), .foregroundColor: grey]
        NSAttributedString(string: "Math 151  ·  Worksheet 5  ·  Derivatives & Integrals", attributes: a)
            .draw(at: CGPoint(x: margin, y: pageSize.height - 36))
        let num = NSAttributedString(string: "\(n)", attributes: a)
        num.draw(at: CGPoint(x: pageSize.width - margin - num.size().width, y: pageSize.height - 36))
    }

    private static func rule(_ y: CGFloat, width: CGFloat = 0.8, x0: CGFloat = 56, x1: CGFloat? = nil, color: UIColor = ink) {
        color.setFill()
        UIRectFill(CGRect(x: x0, y: y, width: (x1 ?? pageSize.width - margin) - x0, height: width))
    }

    private static func page1(_ ctx: UIGraphicsPDFRendererContext) {
        header(ctx, title: "Derivatives & Integrals")
        // Name / date lines (handwritten on top, see MarketingInk).
        text("Name", margin, 96, width: 40, body(10, color: grey))
        rule(110, width: 0.6, x0: 90, x1: 292, color: grey)
        text("Date", 318, 96, width: 40, body(10, color: grey))
        rule(110, width: 0.6, x0: 348, x1: 470, color: grey)
        rule(126, width: 1.2)

        // 1. Optimization, multiple choice with a figure.
        number(1, 144)
        text("A farmer has 200 m of fencing to enclose a rectangular field along a straight river. No fence is needed on the river side. Which dimensions give the largest possible area?",
             76, 144, width: 296)
        fenceFigure(CGRect(x: 396, y: 140, width: 144, height: 84))
        let choices = [("(A)", "50 m × 100 m", 76.0, 234.0), ("(B)", "40 m × 120 m", 236.0, 234.0),
                       ("(C)", "60 m × 80 m", 396.0, 234.0), ("(D)", "25 m × 150 m", 76.0, 254.0),
                       ("(E)", "66 m × 68 m", 236.0, 254.0)]
        for (l, c, x, y) in choices {
            text(l, x, y, width: 26, body(11, weight: .semibold))
            text(c, x + 24, y, width: 130, body(11))
        }

        // 2. Definite integral (the student's worked solution has a mistake).
        number(2, 298)
        text("Evaluate", 76, 298, width: 60)
        integral(at: CGPoint(x: 128, y: 298), integrand: "(3x² − 4x + 1) dx")

        // 3. Tangent line.
        number(3, 448)
        text("Find the equation of the tangent line to the curve y = x² − 3x + 2 at the point where x = 3.", 76, 448)

        // 4. Critical points.
        number(4, 642)
        text("Find and classify the critical points of g(x) = x³ − 6x² + 9x + 1.", 76, 642)

        // 5. Max height.
        number(5, 728)
        text("A ball's height is h(t) = 20t − 5t² metres after t seconds. When does it reach its maximum height, and how high does it go?", 76, 728)
        footer(1)
    }

    private static func page2(_ ctx: UIGraphicsPDFRendererContext) {
        header(ctx, title: "Applications")
        rule(100, width: 1.2)
        let problems = [
            "A 5 m ladder leans against a wall. Its foot slides away at 0.5 m/s. How fast is the top sliding down when the foot is 3 m from the wall?",
            "Find the area enclosed between y = x² and y = 2x.",
            "Use the derivative to show that f(x) = x³ + x is increasing for every real x.",
            "A box with a square base and no lid must hold 32 000 cm³. Find the dimensions that use the least material.",
            "Evaluate the limit of (sin 3x) / x as x approaches 0.",
            "The population of a culture grows as P(t) = 200 e^(0.3t). How fast is it growing when t = 5?",
        ]
        var y: CGFloat = 120
        for (i, p) in problems.enumerated() {
            number(6 + i, y)
            text(p, 76, y)
            y += 116
        }
        footer(2)
    }

    /// ∫₀² with real limits, then the integrand.
    private static func integral(at p: CGPoint, integrand: String) {
        let sign = NSAttributedString(string: "∫", attributes: [
            .font: UIFont.systemFont(ofSize: 22, weight: .light), .foregroundColor: ink])
        sign.draw(at: CGPoint(x: p.x, y: p.y - 6))
        let small = body(8)
        NSAttributedString(string: "2", attributes: small).draw(at: CGPoint(x: p.x + 9, y: p.y - 7))
        NSAttributedString(string: "0", attributes: small).draw(at: CGPoint(x: p.x + 5, y: p.y + 11))
        text(integrand, p.x + 18, p.y, width: 200)
    }

    /// River along the top, a fenced rectangle below it (the river side open), sides labelled.
    private static func fenceFigure(_ r: CGRect) {
        let water = UIColor(red: 0.55, green: 0.72, blue: 0.86, alpha: 1)
        let wave = UIBezierPath()
        for row in 0..<2 {
            let y = r.minY + 6 + CGFloat(row) * 6
            wave.move(to: CGPoint(x: r.minX, y: y))
            var x = r.minX
            while x < r.maxX {
                wave.addQuadCurve(to: CGPoint(x: x + 12, y: y), controlPoint: CGPoint(x: x + 6, y: y - 3))
                x += 12
            }
        }
        water.setStroke()
        wave.lineWidth = 1
        wave.stroke()
        text("river", r.maxX - 26, r.minY + 14, width: 40, body(8, color: grey))
        let box = CGRect(x: r.minX + 22, y: r.minY + 24, width: r.width - 44, height: r.height - 40)
        let fence = UIBezierPath()
        fence.move(to: CGPoint(x: box.minX, y: box.minY))
        fence.addLine(to: CGPoint(x: box.minX, y: box.maxY))
        fence.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
        fence.addLine(to: CGPoint(x: box.maxX, y: box.minY))
        ink.setStroke()
        fence.lineWidth = 1.4
        fence.stroke()
        let riverSide = UIBezierPath()
        riverSide.move(to: CGPoint(x: box.minX, y: box.minY))
        riverSide.addLine(to: CGPoint(x: box.maxX, y: box.minY))
        riverSide.setLineDash([3, 3], count: 2, phase: 0)
        grey.setStroke()
        riverSide.lineWidth = 0.8
        riverSide.stroke()
        let italic: [NSAttributedString.Key: Any] = [
            .font: UIFont.italicSystemFont(ofSize: 11), .foregroundColor: ink]
        NSAttributedString(string: "x", attributes: italic).draw(at: CGPoint(x: box.minX - 11, y: box.midY - 7))
        NSAttributedString(string: "x", attributes: italic).draw(at: CGPoint(x: box.maxX + 4, y: box.midY - 7))
        NSAttributedString(string: "y", attributes: italic).draw(at: CGPoint(x: box.midX - 3, y: box.maxY + 1))
    }

    // MARK: Pocket

    /// Unit-circle reference card for the Pocket drawer.
    static func unitCircle() -> UIImage {
        let size = CGSize(width: 1200, height: 1200)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 1, green: 0.992, blue: 0.973, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ("Unit circle" as NSString).draw(at: CGPoint(x: 70, y: 56), withAttributes: [
                .font: UIFont.systemFont(ofSize: 56, weight: .semibold), .foregroundColor: ink])
            let c = CGPoint(x: 600, y: 660), R: CGFloat = 380
            let axes = UIBezierPath()
            axes.move(to: CGPoint(x: c.x - R - 60, y: c.y)); axes.addLine(to: CGPoint(x: c.x + R + 60, y: c.y))
            axes.move(to: CGPoint(x: c.x, y: c.y - R - 60)); axes.addLine(to: CGPoint(x: c.x, y: c.y + R + 60))
            UIColor(white: 0.6, alpha: 1).setStroke()
            axes.lineWidth = 2
            axes.stroke()
            let circle = UIBezierPath(ovalIn: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R))
            ink.setStroke()
            circle.lineWidth = 4
            circle.stroke()
            let labels: [(Double, String)] = [(0, "0"), (30, "π/6"), (45, "π/4"), (60, "π/3"), (90, "π/2"),
                                              (120, "2π/3"), (135, "3π/4"), (150, "5π/6"), (180, "π"),
                                              (210, "7π/6"), (240, "4π/3"), (270, "3π/2"), (300, "5π/3"), (330, "11π/6")]
            let accent = UIColor(red: 0.18, green: 0.25, blue: 0.62, alpha: 1)
            let font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30, weight: .medium),
                                                       .foregroundColor: ink]
            for (deg, s) in labels {
                let a = CGFloat(deg) * .pi / 180
                let p = CGPoint(x: c.x + R * cos(a), y: c.y - R * sin(a))
                accent.setFill()
                UIBezierPath(ovalIn: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)).fill()
                let str = NSAttributedString(string: s, attributes: font)
                let sz = str.size()
                let q = CGPoint(x: c.x + (R + 52) * cos(a) - sz.width / 2, y: c.y - (R + 46) * sin(a) - sz.height / 2)
                str.draw(at: q)
            }
            let note: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: grey]
            ("(cos θ, sin θ)" as NSString).draw(at: CGPoint(x: c.x + 40, y: c.y - 70), withAttributes: note)
        }
    }
}

/// Page count without keeping the document open.
enum PDFDocumentLoader {
    static func pageCount(_ url: URL) -> Int? {
        guard let doc = CGPDFDocument(url as CFURL) else { return nil }
        return doc.numberOfPages
    }
}
