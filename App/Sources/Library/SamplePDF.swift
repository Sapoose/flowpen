import UIKit

/// Generates a 14-page A4 calculus handout in code (text layer, math questions, a graph, an image-only page).
enum SamplePDF {
    private static let pageSize = CGSize(width: 595.2, height: 841.8)
    private static let margin: CGFloat = 56

    static func make() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Calculus Sample.pdf")
        try? FileManager.default.removeItem(at: url)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "Calculus Sample"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize), format: format)
        try? renderer.writePDF(to: url) { ctx in
            titlePage(ctx)
            textPage(ctx, number: 2, heading: "1. Limits and continuity", body: limitsText)
            textPage(ctx, number: 3, heading: "2. The derivative", body: derivativeText)
            questionPage(ctx, number: 4, heading: "Practice: derivatives", questions: questionsA, start: 1)
            graphPage(ctx, number: 5)
            imageOnlyPage(ctx, number: 6)
            textPage(ctx, number: 7, heading: "3. Applications of derivatives", body: applicationsText)
            questionPage(ctx, number: 8, heading: "Practice: optimization", questions: questionsB, start: 5)
            textPage(ctx, number: 9, heading: "4. Integration", body: integrationText + "\n\n" + integrationText2)
            textPage(ctx, number: 10, heading: "5. Techniques of integration", body: techniquesText + "\n\n" + techniquesText2)
            textPage(ctx, number: 11, heading: "6. The fundamental theorem", body: ftcText + "\n\n" + ftcText2)
            questionPage(ctx, number: 12, heading: "Practice: integrals", questions: questionsC, start: 9)
            textPage(ctx, number: 13, heading: "7. Sequences and series", body: seriesText + "\n\n" + seriesText2)
            textPage(ctx, number: 14, heading: "Summary", body: summaryText)
        }
        return url
    }

    // MARK: Pages

    private static func begin(_ ctx: UIGraphicsPDFRendererContext) {
        ctx.beginPage()
        UIColor.white.setFill()
        UIRectFill(CGRect(origin: .zero, size: pageSize))
    }

    private static func footer(_ number: Int) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9),
            .foregroundColor: UIColor.gray
        ]
        NSString(string: "Calculus I  -  Lecture notes  -  \(number)")
            .draw(at: CGPoint(x: margin, y: pageSize.height - 36), withAttributes: attrs)
    }

    private static func titlePage(_ ctx: UIGraphicsPDFRendererContext) {
        begin(ctx)
        let title = NSAttributedString(string: "Calculus I", attributes: [
            .font: UIFont.systemFont(ofSize: 44, weight: .bold), .foregroundColor: UIColor.black])
        title.draw(at: CGPoint(x: margin, y: 260))
        let sub = NSAttributedString(string: "Lecture notes: limits, derivatives and integrals", attributes: [
            .font: UIFont.systemFont(ofSize: 18), .foregroundColor: UIColor.darkGray])
        sub.draw(at: CGPoint(x: margin, y: 322))
        let line = UIBezierPath(rect: CGRect(x: margin, y: 360, width: 80, height: 4))
        UIColor(red: 0.106, green: 0.098, blue: 0.082, alpha: 1).setFill()
        line.fill()
        let meta = NSAttributedString(string: "Department of Mathematics  -  Autumn semester\nProf. A. Lindqvist", attributes: [
            .font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.gray])
        meta.draw(in: CGRect(x: margin, y: 380, width: 400, height: 50))
        footer(1)
    }

    private static func headingAttrs() -> [NSAttributedString.Key: Any] {
        [.font: UIFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: UIColor.black]
    }

    private static func bodyAttrs() -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        p.paragraphSpacing = 8
        return [.font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: UIColor(white: 0.1, alpha: 1), .paragraphStyle: p]
    }

    private static func textPage(_ ctx: UIGraphicsPDFRendererContext, number: Int, heading: String, body: String) {
        begin(ctx)
        NSAttributedString(string: heading, attributes: headingAttrs()).draw(at: CGPoint(x: margin, y: 60))
        let rect = CGRect(x: margin, y: 104, width: pageSize.width - 2 * margin, height: pageSize.height - 104 - 60)
        NSAttributedString(string: body, attributes: bodyAttrs()).draw(in: rect)
        footer(number)
    }

    private static func questionPage(_ ctx: UIGraphicsPDFRendererContext, number: Int, heading: String,
                                     questions: [(String, [String])], start: Int) {
        begin(ctx)
        NSAttributedString(string: heading, attributes: headingAttrs()).draw(at: CGPoint(x: margin, y: 60))
        var y: CGFloat = 108
        let width = pageSize.width - 2 * margin
        let qAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: UIColor.black]
        let oAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor(white: 0.15, alpha: 1)]
        for (i, q) in questions.enumerated() {
            let text = NSAttributedString(string: "\(start + i). \(q.0)", attributes: qAttrs)
            let h = text.boundingRect(with: CGSize(width: width, height: 200),
                                      options: .usesLineFragmentOrigin, context: nil).height
            text.draw(in: CGRect(x: margin, y: y, width: width, height: h + 2))
            y += h + 8
            for (j, opt) in q.1.enumerated() {
                let letter = ["A", "B", "C", "D"][j]
                NSAttributedString(string: "(\(letter))  \(opt)", attributes: oAttrs)
                    .draw(at: CGPoint(x: margin + 18, y: y))
                y += 18
            }
            y += 22
        }
        footer(number)
    }

    private static func graphPage(_ ctx: UIGraphicsPDFRendererContext, number: Int) {
        begin(ctx)
        NSAttributedString(string: "The graph of f(x) = x^2 - 4x + 3", attributes: headingAttrs())
            .draw(at: CGPoint(x: margin, y: 60))
        NSAttributedString(string: "The parabola opens upward with its vertex at (2, -1) and crosses the x-axis at x = 1 and x = 3. Use the graph to answer the questions below.",
                           attributes: bodyAttrs())
            .draw(in: CGRect(x: margin, y: 98, width: pageSize.width - 2 * margin, height: 50))

        let plot = CGRect(x: margin + 20, y: 170, width: pageSize.width - 2 * margin - 40, height: 360)
        let sx = plot.width / 6      // x from -1 to 5
        let sy = plot.height / 8     // y from -2 to 6
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: plot.minX + (x + 1) * sx, y: plot.maxY - (y + 2) * sy)
        }
        // grid
        let grid = UIBezierPath()
        for i in 0...6 { grid.move(to: pt(CGFloat(i) - 1, -2)); grid.addLine(to: pt(CGFloat(i) - 1, 6)) }
        for j in 0...8 { grid.move(to: pt(-1, CGFloat(j) - 2)); grid.addLine(to: pt(5, CGFloat(j) - 2)) }
        UIColor(white: 0.88, alpha: 1).setStroke()
        grid.lineWidth = 0.5
        grid.stroke()
        // axes
        let axes = UIBezierPath()
        axes.move(to: pt(-1, 0)); axes.addLine(to: pt(5, 0))
        axes.move(to: pt(0, -2)); axes.addLine(to: pt(0, 6))
        UIColor.black.setStroke()
        axes.lineWidth = 1.2
        axes.stroke()
        // curve
        let curve = UIBezierPath()
        var x: CGFloat = -0.5
        var first = true
        while x <= 4.5 {
            let y = x * x - 4 * x + 3
            if first { curve.move(to: pt(x, y)); first = false } else { curve.addLine(to: pt(x, y)) }
            x += 0.05
        }
        UIColor(red: 0.106, green: 0.098, blue: 0.082, alpha: 1).setStroke()
        curve.lineWidth = 2.4
        curve.lineJoinStyle = .round
        curve.stroke()
        // key points
        UIColor(red: 0.9, green: 0.27, blue: 0.3, alpha: 1).setFill()
        for p in [pt(1, 0), pt(3, 0), pt(2, -1), pt(0, 3)] {
            UIBezierPath(ovalIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)).fill()
        }
        let lbl: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.darkGray]
        NSString(string: "(1, 0)").draw(at: CGPoint(x: pt(1, 0).x - 14, y: pt(1, 0).y - 18), withAttributes: lbl)
        NSString(string: "(3, 0)").draw(at: CGPoint(x: pt(3, 0).x - 14, y: pt(3, 0).y - 18), withAttributes: lbl)
        NSString(string: "(2, -1)").draw(at: CGPoint(x: pt(2, -1).x - 16, y: pt(2, -1).y + 8), withAttributes: lbl)
        NSString(string: "x").draw(at: CGPoint(x: pt(5, 0).x - 10, y: pt(5, 0).y + 4), withAttributes: lbl)
        NSString(string: "y").draw(at: CGPoint(x: pt(0, 6).x + 6, y: pt(0, 6).y), withAttributes: lbl)

        let qs = [("From the graph, for which x is f(x) < 0?", ["x < 1", "1 < x < 3", "x > 3", "x < 1 or x > 3"])]
        var y: CGFloat = 560
        for q in qs {
            NSAttributedString(string: "13. \(q.0)", attributes: [.font: UIFont.systemFont(ofSize: 12.5, weight: .semibold)])
                .draw(at: CGPoint(x: margin, y: y))
            y += 24
            for (j, o) in q.1.enumerated() {
                NSString(string: "(\(["A", "B", "C", "D"][j]))  \(o)")
                    .draw(at: CGPoint(x: margin + 18, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                y += 18
            }
        }
        footer(number)
    }

    /// Text drawn into a bitmap, then the bitmap placed on the page: no text layer.
    private static func imageOnlyPage(_ ctx: UIGraphicsPDFRendererContext, number: Int) {
        begin(ctx)
        let size = CGSize(width: pageSize.width - 2 * margin, height: 560)
        let img = UIGraphicsImageRenderer(size: size, format: {
            let f = UIGraphicsImageRendererFormat()
            f.scale = 2
            return f
        }()).image { _ in
            UIColor(white: 0.97, alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            NSAttributedString(string: "Scanned handout: the chain rule", attributes: [
                .font: UIFont(name: "Georgia-Bold", size: 20) ?? UIFont.boldSystemFont(ofSize: 20),
                .foregroundColor: UIColor(white: 0.12, alpha: 1)]).draw(at: CGPoint(x: 8, y: 8))
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 4
            NSAttributedString(string: """
            If y = f(u) and u = g(x) are both differentiable, then
                dy/dx = f'(g(x)) * g'(x).

            Example. Differentiate h(x) = (3x^2 + 1)^5.
            Let u = 3x^2 + 1, so h = u^5.
            Then dh/dx = 5u^4 * 6x = 30x (3x^2 + 1)^4.

            Example. Differentiate k(x) = sin(x^2).
            Let u = x^2, so k = sin u, and dk/dx = cos(u) * 2x = 2x cos(x^2).

            Remember: differentiate the outside function first, keep the inside
            function unchanged, then multiply by the derivative of the inside.
            """, attributes: [
                .font: UIFont(name: "Georgia", size: 15) ?? UIFont.systemFont(ofSize: 15),
                .foregroundColor: UIColor(white: 0.15, alpha: 1), .paragraphStyle: p])
                .draw(in: CGRect(x: 8, y: 50, width: size.width - 16, height: size.height - 60))
        }
        img.draw(in: CGRect(x: margin, y: 80, width: size.width, height: size.height))
    }

    /// A short, differently titled handout so library previews are distinguishable in screenshots.
    static func makeVariant(title: String, subtitle: String, text: String, pages: Int) -> URL {
        let name = title.replacingOccurrences(of: " ", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6)).pdf")
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize), format: format)
        try? renderer.writePDF(to: url) { ctx in
            begin(ctx)
            NSAttributedString(string: title, attributes: [
                .font: UIFont.systemFont(ofSize: 40, weight: .bold), .foregroundColor: UIColor.black])
                .draw(in: CGRect(x: margin, y: 240, width: pageSize.width - 2 * margin, height: 120))
            NSAttributedString(string: subtitle, attributes: [
                .font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.darkGray])
                .draw(at: CGPoint(x: margin, y: 372))
            footer(1)
            for n in 2...max(2, pages) {
                textPage(ctx, number: n, heading: "\(n - 1). " + title, body: text + "\n\n" + text)
            }
        }
        return url
    }

    // MARK: Content

    private static let questionsA: [(String, [String])] = [
        ("If f(x) = x^2 - 4x + 3, what is f'(x)?", ["2x - 4", "2x + 4", "x - 4", "2x^2 - 4"]),
        ("What is the slope of the tangent to f(x) = x^2 - 4x + 3 at x = 3?", ["0", "1", "2", "3"]),
        ("Differentiate g(x) = 3x^4 - 2x^2 + 7.", ["12x^3 - 4x", "12x^3 - 4x + 7", "3x^3 - 2x", "12x^4 - 4x^2"]),
        ("If h(x) = x^3 / 3 - x, at which x does h'(x) = 0 with x > 0?", ["x = 0", "x = 1", "x = 2", "x = 3"]),
    ]

    private static let questionsB: [(String, [String])] = [
        ("A rectangle has perimeter 40. What is the largest possible area?", ["50", "75", "100", "125"]),
        ("The function f(x) = x^3 - 3x has a local minimum at which x?", ["x = -1", "x = 0", "x = 1", "x = 3"]),
        ("What is the maximum value of f(x) = -x^2 + 6x - 5 on the real line?", ["3", "4", "5", "9"]),
        ("A ball is thrown so that s(t) = 20t - 5t^2. When is its velocity zero?", ["t = 1", "t = 2", "t = 4", "t = 5"]),
    ]

    private static let questionsC: [(String, [String])] = [
        ("Evaluate the integral of 2x dx from 0 to 3.", ["3", "6", "9", "12"]),
        ("What is the integral of (3x^2 + 2) dx?", ["x^3 + 2x + C", "6x + C", "x^3 + C", "3x^3 + 2x + C"]),
        ("Evaluate the integral of 1/x dx from 1 to e.", ["0", "1", "e", "e - 1"]),
        ("The area under f(x) = x^2 from x = 0 to x = 3 equals", ["3", "6", "9", "27"]),
    ]

    private static let limitsText = """
    The limit of f(x) as x approaches a describes the value that f(x) gets arbitrarily close to when x is close to a, without requiring x to equal a. We write lim f(x) = L as x -> a. Limits make precise the idea of instantaneous change and are the foundation of both the derivative and the integral.

    A function f is continuous at a if three conditions hold: f(a) is defined, the limit of f(x) as x approaches a exists, and the two are equal. Polynomials, exponentials and sine and cosine are continuous everywhere; rational functions are continuous wherever the denominator is not zero.

    Limit laws. If lim f(x) = L and lim g(x) = M, then the limit of f(x) + g(x) is L + M, the limit of f(x) * g(x) is L * M, and, provided M is not zero, the limit of f(x) / g(x) is L / M.

    Example 1. lim (x^2 - 1) / (x - 1) as x -> 1. Direct substitution gives 0/0, which is indeterminate. Factor the numerator: (x - 1)(x + 1) / (x - 1) = x + 1 for x not equal to 1, so the limit is 2.

    Example 2. lim sin(x) / x as x -> 0 equals 1. This standard limit is proved with the squeeze theorem and is used to differentiate the sine function.

    The squeeze theorem. If g(x) <= f(x) <= h(x) near a, and both g and h approach L as x approaches a, then f(x) also approaches L.
    """

    private static let derivativeText = """
    The derivative of f at x is defined as f'(x) = lim (f(x + h) - f(x)) / h as h -> 0, whenever the limit exists. Geometrically it is the slope of the tangent line to the graph at that point; physically it is an instantaneous rate of change.

    Basic rules. The power rule: d/dx x^n = n x^(n-1). The constant multiple rule: (c f)' = c f'. The sum rule: (f + g)' = f' + g'. The product rule: (f g)' = f' g + f g'. The quotient rule: (f / g)' = (f' g - f g') / g^2.

    Example. For f(x) = x^2 - 4x + 3 we get f'(x) = 2x - 4. The tangent line at x = 3 has slope 2, and since f(3) = 0 its equation is y = 2(x - 3).

    Standard derivatives. d/dx sin x = cos x, d/dx cos x = -sin x, d/dx e^x = e^x, d/dx ln x = 1/x for x > 0.

    The chain rule. If y = f(g(x)) then dy/dx = f'(g(x)) g'(x). It is the most used rule in practice: differentiate the outer function, keep the inner one, and multiply by the derivative of the inner function.

    Differentiability implies continuity, but the converse is false: f(x) = |x| is continuous at 0 and has a corner there, so it is not differentiable at 0.
    """

    private static let applicationsText = """
    Critical points. A point c where f'(c) = 0 or f'(c) does not exist is called a critical point. Local maxima and minima of a differentiable function occur only at critical points.

    First derivative test. If f' changes from positive to negative at c, then f has a local maximum at c. If f' changes from negative to positive, f has a local minimum there.

    Second derivative test. If f'(c) = 0 and f''(c) > 0 the graph is concave up and c is a local minimum; if f''(c) < 0 the graph is concave down and c is a local maximum. If f''(c) = 0 the test is inconclusive.

    Optimization recipe. 1. Draw a picture and name the quantities. 2. Write the quantity to optimize as a function of one variable using the constraint. 3. Find the critical points and compare values, including the endpoints of the interval. 4. State the answer with units.

    Example. Among all rectangles with perimeter 40, the square with side 10 has the largest area, 100. Indeed, with width x the area is A(x) = x (20 - x), so A'(x) = 20 - 2x vanishes at x = 10 and A''(x) = -2 < 0.

    Related rates and linear approximation are further applications: near a, f(x) is approximately f(a) + f'(a)(x - a).
    """

    private static let integrationText = """
    The definite integral of f from a to b is the limit of Riemann sums: divide [a, b] into n pieces of width dx, pick a sample point in each, add up f(x) dx, and let n grow. It measures signed area between the graph and the x-axis.

    Properties. The integral is linear. Reversing the limits changes the sign. Splitting the interval is allowed: the integral from a to b plus the integral from b to c equals the integral from a to c. If f(x) >= 0 on [a, b] then the integral is at least 0.

    An antiderivative of f is a function F with F' = f. Any two antiderivatives differ by a constant, so we write the indefinite integral of f(x) dx = F(x) + C.

    Basic antiderivatives. Integral of x^n dx = x^(n+1) / (n + 1) + C for n not equal to -1. Integral of 1/x dx = ln|x| + C. Integral of e^x dx = e^x + C. Integral of cos x dx = sin x + C. Integral of sin x dx = -cos x + C.
    """

    private static let integrationText2 = """
    Example. The integral of 2x dx from 0 to 3 equals [x^2] evaluated from 0 to 3, which is 9. The region under y = 2x above [0, 3] is a triangle with base 3 and height 6, whose area is 9, confirming the computation.

    Example. The integral of (3x^2 + 2) dx = x^3 + 2x + C. Differentiate the answer to check: 3x^2 + 2.

    A note on units: if f is a rate, such as liters per minute, then the integral over a time interval is the total amount, in liters. This interpretation is useful in physics, economics and biology.
    """

    private static let techniquesText = """
    Substitution. For an integral of the form f(g(x)) g'(x) dx, set u = g(x), so du = g'(x) dx, and the integral becomes the integral of f(u) du. It reverses the chain rule.

    Example. Integral of 2x cos(x^2) dx. Let u = x^2, du = 2x dx. The integral becomes cos u du = sin u + C = sin(x^2) + C.

    Integration by parts. The integral of u dv = u v - the integral of v du. It reverses the product rule. Choose u so that it becomes simpler when differentiated and dv so that it can be integrated.

    Example. Integral of x e^x dx. Take u = x, dv = e^x dx, so du = dx and v = e^x. Then the integral is x e^x - the integral of e^x dx = x e^x - e^x + C = e^x (x - 1) + C.
    """

    private static let techniquesText2 = """
    Partial fractions. A rational function with a factorable denominator can be split into simpler fractions. For example 1 / (x^2 - 1) = (1/2) [1 / (x - 1) - 1 / (x + 1)], and each term integrates to a logarithm.

    Trigonometric integrals. For powers of sine and cosine, use the identities sin^2 x = (1 - cos 2x) / 2 and cos^2 x = (1 + cos 2x) / 2 to reduce the power. If one of the powers is odd, split off one factor and substitute.

    Strategy: first try to simplify, then substitution, then parts, then partial fractions. Keep a table of basic antiderivatives close at hand and check every answer by differentiating it.
    """

    private static let ftcText = """
    Fundamental theorem of calculus, part 1. If f is continuous on [a, b] and F(x) is the integral of f(t) dt from a to x, then F is differentiable and F'(x) = f(x). Accumulating a quantity and then differentiating gives back the rate.

    Part 2. If F is any antiderivative of f on [a, b], then the integral of f(x) dx from a to b equals F(b) - F(a). This turns the problem of computing a limit of sums into the problem of finding an antiderivative.

    Example. The integral of x^2 dx from 0 to 3 equals 3^3 / 3 - 0 = 9. The area under the parabola f(x) = x^2 between 0 and 3 is therefore 9.
    """

    private static let ftcText2 = """
    Average value. The average value of f on [a, b] is 1 / (b - a) times the integral of f from a to b. For f(x) = x^2 on [0, 3] it is 9 / 3 = 3.

    Area between curves. If f(x) >= g(x) on [a, b], the area between the graphs is the integral of (f(x) - g(x)) dx from a to b. Sketch the curves first, find the intersection points to get the limits, and decide which function is on top.

    Improper integrals extend the idea to infinite intervals or unbounded functions: the integral of 1/x^2 dx from 1 to infinity converges to 1, while the integral of 1/x dx from 1 to infinity diverges.
    """

    private static let seriesText = """
    A sequence a_n converges to L if a_n gets arbitrarily close to L as n grows. A series is the sum of the terms of a sequence; it converges if its partial sums converge.

    Geometric series. The sum of a r^n for n = 0, 1, 2, ... equals a / (1 - r) if |r| < 1 and diverges otherwise. Example: 1 + 1/2 + 1/4 + 1/8 + ... = 2.

    The harmonic series 1 + 1/2 + 1/3 + 1/4 + ... diverges, even though its terms tend to zero. The p-series sum of 1/n^p converges exactly when p > 1.

    Tests for convergence. The divergence test: if a_n does not tend to 0 the series diverges. The comparison test, the ratio test (limit of |a_(n+1) / a_n|; less than 1 means convergence) and the alternating series test.
    """

    private static let seriesText2 = """
    Power series and Taylor polynomials. A function that is smooth near a can be approximated by T_n(x) = f(a) + f'(a)(x - a) + f''(a)(x - a)^2 / 2! + ... + f^(n)(a)(x - a)^n / n!. For a = 0 this gives e^x = 1 + x + x^2/2! + x^3/3! + ..., sin x = x - x^3/3! + x^5/5! - ..., and cos x = 1 - x^2/2! + x^4/4! - ...

    The radius of convergence tells where the series represents the function. For e^x, sin x and cos x it is infinite; for 1 / (1 - x) = 1 + x + x^2 + ... it is 1.

    The error of a Taylor polynomial can be bounded with the Lagrange remainder: |R_n(x)| <= M |x - a|^(n+1) / (n + 1)!, where M bounds the (n + 1)-st derivative between a and x.
    """

    private static let summaryText = """
    Key ideas of the course.

    - Limits describe behavior near a point and define continuity.
    - The derivative is the limit of difference quotients; it is the slope of the tangent and the instantaneous rate of change.
    - Derivatives locate maxima and minima, describe concavity and solve optimization problems.
    - The integral is the limit of Riemann sums; it measures accumulated change and area.
    - The fundamental theorem links the two: differentiation and integration are inverse operations.
    - Series and Taylor polynomials approximate complicated functions by polynomials.

    Before the exam. Re-do the practice questions on pages 4, 8 and 12 without notes. For each wrong answer, write down the rule you forgot. Check every derivative by differentiating the antiderivative and every limit by plugging in nearby values.
    """
}
