#!/usr/bin/env swift
// Draws the test fixture crm-contacts.png: a screenshot-like CRM contact list with made-up people, companies,
// example.com addresses and 555 phone numbers, plus crm-contacts.expected.csv, the exact text drawn in each cell.
// Like a real CRM screenshot it has a toolbar, logos and avatars beside the text, link icons, cut-off headers and
// values ending in "…", a sort arrow and a half-visible last row (not part of the table).
//
//   swift Scripts/make-crm-fixture.swift
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let fixtures = root.appendingPathComponent("Packages/MakeCSVKit/Tests/MakeCSVKitTests/Fixtures")

let headers = ["Name", "Email", "Phone Number", "Contact…", "Primary company", "Last Acti…", "Lead Sta…", "Marketin…", "Create Date"]

// name, email, phone, owner, company, last activity, lead status
let people: [(String, String, String, String, String, String, String)] = [
    ("Dana Whitfield", "dana.whitfield@harborfinch.example.com", "+1-617-555-0142", "D…", "Harbor & Finch", "Nov 2…", "New"),
    ("Marcus Oyelaran", "moyelaran@northwind.example.com", "+1(571) 555-0179", "L…", "Northwind Labs", "Jun 1,…", "New"),
    ("Priya Castellano", "priya.c@bluefernsystems.example.com", "--", "L…", "Bluefern Systems", "Jun 1,…", "--"),
    ("Tomas Delacroix", "tomas.delacroix@quillstone.example.com", "+1 301-555-0108", "L…", "Quillstone", "May 2…", "--"),
    ("Hannah Brightwater", "hbrightwater@cobaltpeak.example.com", "+1 844-555-0119", "L…", "Cobalt Peak", "Nov 8…", "--"),
    ("Owen Marchetti", "owen.marchetti@lanternworks.example.com", "+1 512-555-0194", "L…", "Lanternworks", "May 2…", "--"),
    ("Greta Lindqvist", "glindqvist@ambertrail.example.com", "+1 425-555-0186", "H…", "Amber Trail", "Sep 2…", "New"),
    ("Felix Okonkwo", "f.okonkwo@tidewell.example.com", "+1 312-555-0105", "H…", "Tidewell", "Aug 6,…", "--"),
    ("Isla Fairbourne", "i.fairbourne@tidewell.example.com", "+44 20 7946 0958", "L…", "Tidewell", "Aug 6,…", "New"),
    ("Rafael Quintero", "r.quintero@tidewell.example.com", "+1 312-555-0191", "H…", "Tidewell", "Jun 1,…", "--"),
    ("Nadia Petrovic", "npetrovic@copperleaf.example.com", "+1 (847) 555-0160", "L…", "Copperleaf Industrial", "Aug 4,…", "--"),
    ("Theo Ashcombe", "theo@vellumdata.example.com", "+1 888-555-0151", "H…", "Vellum Data", "Oct 2…", "New"),
    ("Clara Mbeki", "cmbeki@copperleaf.example.com", "+1 312-555-0138", "L…", "Copperleaf Industrial", "Apr 11…", "--"),
    ("Jonah Westbrook", "jwestbrook@ironbark.example.com", "708.555.0135", "L…", "Ironbark Security", "Nov 1…", "--"),
    ("Leila Haddad", "leilahaddad@stillwater.example.com", "+1 949-555-0126", "L…", "Stillwater Cloud", "Nov 1…", "--"),
    ("Samuel Achterberg", "sachterberg@pinegrove.example.com", "+1 847-555-0117", "L…", "Pinegrove Staffing", "May 2…", "--"),
    ("Ingrid Solberg", "isolberg@pinegrove.example.com", "--", "L…", "Pinegrove Staffing", "May 2…", "--"),
    ("Mateo Ferreira", "mferreira@pinegrove.example.com", "+1 724-555-0143", "L…", "Pinegrove Staffing", "Nov 2…", "--"),
    ("Yusuf Karaman", "yusuf.k@meadowpoint.example.com", "+1 844-555-0109 ext 209", "L…", "Meadowpoint", "Sep 1…", "--"),
    ("Elena Varga", "elena.v@meadowpoint.example.com", "--", "L…", "Meadowpoint", "Apr 9,…", "--"),
    ("Arjun Mehra", "arjun.m@meadowpoint.example.com", "--", "L…", "Meadowpoint", "Apr 1…", "--"),
    ("Beatrix Holloway", "bholloway@redcedar.example.com", "+1 (847) 555-0190", "H…", "Red Cedar", "Nov 2…", "--"),
    ("Kenji Arakawa", "kenji.arakawa1@silverbirch.example.com", "+1 650-555-0100", "H…", "Silverbirch Health", "Sep 2…", "New"),
    ("Rosalind Achebe", "rachebe@redcedar.example.com", "+1 847-555-0165", "H…", "Red Cedar", "Feb 2…", "--"),
    ("Victor Lund", "vlund@redcedar.example.com", "+1 813-555-0128", "H…", "Red Cedar", "Sep 2…", "--"),
    ("Mira Castillo", "mira.castillo@kestrelbots.example.com", "+1 909-555-0127", "H…", "Kestrel Bots", "Jun 1,…", "New"),
    ("Desmond Fairley", "desmond@orchardinsight.example.com", "+1 773-555-0176", "L…", "Orchard Insight", "Jun 1,…", "--"),
    ("Lucia Romano", "lucia@orchardinsight.example.com", "+1 917-555-0141", "L…", "Orchard Insight", "May 2…", "--"),
]
let minutes = [10, 25, 26, 27, 28, 28, 30, 31, 32, 33, 34, 35, 36, 37, 39, 41, 42, 42, 43, 44, 45, 47, 47, 48, 49, 50, 52, 53]
let rows: [[String]] = people.enumerated().map { i, p in
    [p.0, p.1, p.2, p.3, p.4, p.5, p.6, "Non-…", "Mar 4, 2025 9:\(String(format: "%02d", minutes[i])) AM GMT+6"]
}

// MARK: Drawing

let scale: CGFloat = 1
let width = 1940, height = 1372
let ctx = CGContext(data: nil, width: width * Int(scale), height: height * Int(scale), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Top-left origin, like a screen.
ctx.translateBy(x: 0, y: CGFloat(height) * scale)
ctx.scaleBy(x: scale, y: -scale)

func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
let ink = rgb(0x33475B), teal = rgb(0x0B6E6E), muted = rgb(0x516F90), line = rgb(0xDFE3EB), boxLine = rgb(0xB8C4D2)

func font(_ size: CGFloat, _ weight: String = "Medium") -> CTFont {
    CTFontCreateWithName("AvenirNext-\(weight)" as CFString, size, nil)
}

@discardableResult
func text(_ s: String, x: CGFloat, baseline: CGFloat, size: CGFloat = 15, weight: String = "Medium", color: CGColor = ink) -> CGFloat {
    let attr = NSAttributedString(string: s, attributes: [
        // Placeholder dashes in a font with a wider hyphen, as CRMs draw them.
        .init(kCTFontAttributeName as String): s == "--" ? CTFontCreateWithName("HelveticaNeue-Medium" as CFString, size, nil) : font(size, weight),
        .init(kCTForegroundColorAttributeName as String): color,
        // CRMs show an empty value as "--" with the two dashes clearly apart.
        .init(kCTKernAttributeName as String): s == "--" ? 2 : 0,
    ])
    let line = CTLineCreateWithAttributedString(attr)
    ctx.saveGState()
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    ctx.textPosition = CGPoint(x: x, y: baseline)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
    return CTLineGetTypographicBounds(line, nil, nil, nil)
}

func roundRect(_ r: CGRect, radius: CGFloat, fill: CGColor? = nil, stroke: CGColor? = nil, width w: CGFloat = 1.5) {
    let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    if let fill { ctx.addPath(path); ctx.setFillColor(fill); ctx.fillPath() }
    if let stroke { ctx.addPath(path); ctx.setStrokeColor(stroke); ctx.setLineWidth(w); ctx.strokePath() }
}

func chevron(x: CGFloat, y: CGFloat, down: Bool = false, color: CGColor = muted) {
    ctx.setStrokeColor(color); ctx.setLineWidth(1.6); ctx.setLineCap(.round)
    if down {
        ctx.move(to: CGPoint(x: x - 4, y: y - 2)); ctx.addLine(to: CGPoint(x: x, y: y + 2)); ctx.addLine(to: CGPoint(x: x + 4, y: y - 2))
    } else {
        ctx.move(to: CGPoint(x: x - 2, y: y - 4)); ctx.addLine(to: CGPoint(x: x + 2, y: y)); ctx.addLine(to: CGPoint(x: x - 2, y: y + 4))
    }
    ctx.strokePath()
}

/// The small "opens in a new tab" icon after an email address.
func linkIcon(x: CGFloat, y: CGFloat) {
    ctx.setStrokeColor(teal); ctx.setLineWidth(1.3)
    ctx.stroke(CGRect(x: x, y: y - 4, width: 9, height: 9))
    ctx.setFillColor(.white); ctx.fill(CGRect(x: x + 5, y: y - 6, width: 7, height: 7))
    ctx.move(to: CGPoint(x: x + 4, y: y + 1)); ctx.addLine(to: CGPoint(x: x + 11, y: y - 6)); ctx.strokePath()
    ctx.move(to: CGPoint(x: x + 7, y: y - 6)); ctx.addLine(to: CGPoint(x: x + 11, y: y - 6)); ctx.addLine(to: CGPoint(x: x + 11, y: y - 2)); ctx.strokePath()
}

/// A company logo: a coloured shape, sometimes with a letter, like the favicons a CRM shows.
func logo(_ company: String, x: CGFloat, y: CGFloat) {
    let palette = [0x1F6FEB, 0xE8590C, 0x2B8A3E, 0x862E9C, 0xC92A2A, 0x0B7285, 0x495057, 0xF08C00]
    let h = company.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    let color = rgb(palette[h % palette.count])
    let r = CGRect(x: x, y: y - 9, width: 18, height: 18)
    switch h % 4 {
    case 0:
        ctx.setFillColor(color); ctx.fillEllipse(in: r)
        ctx.setFillColor(.white); ctx.fillEllipse(in: r.insetBy(dx: 5, dy: 5))
    case 1:
        roundRect(r, radius: 4, fill: color)
        text(String(company.prefix(1)), x: x + 4.5, baseline: y + 5, size: 12, weight: "Bold", color: .white)
    case 2:
        ctx.setFillColor(color)
        ctx.move(to: CGPoint(x: r.midX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); ctx.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        ctx.fillPath()
    default:
        ctx.setStrokeColor(color); ctx.setLineWidth(2); ctx.strokeEllipse(in: r.insetBy(dx: 1, dy: 1))
        ctx.setFillColor(color); ctx.fill(CGRect(x: r.minX + 4, y: r.midY - 1, width: 10, height: 2))
    }
}

/// The contact owner's photo: a head and shoulders in a rounded square.
func avatar(x: CGFloat, y: CGFloat, tone: Int) {
    let r = CGRect(x: x, y: y - 10, width: 20, height: 20)
    roundRect(r, radius: 4, fill: rgb(0xE9EEF3))
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.clip()
    ctx.setFillColor(rgb(tone == 0 ? 0x8C6A54 : 0xC49A7A)); ctx.fillEllipse(in: CGRect(x: x + 6, y: y - 7, width: 8, height: 9))
    ctx.setFillColor(rgb(tone == 0 ? 0x2F3A4A : 0x5C7080)); ctx.fillEllipse(in: CGRect(x: x + 2, y: y + 3, width: 16, height: 14))
    ctx.restoreGState()
}

func checkbox(x: CGFloat, y: CGFloat) {
    roundRect(CGRect(x: x, y: y - 8, width: 16, height: 16), radius: 3, fill: .white, stroke: boxLine, width: 1.3)
}

ctx.setFillColor(.white)
ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

// Toolbar: title, view tabs, search and filters.
text("Contacts", x: 16, baseline: 38, size: 26, weight: "Regular", color: ink)
chevron(x: 136, y: 28, down: true, color: ink)
roundRect(CGRect(x: 1772, y: 12, width: 168, height: 40), radius: 20, fill: rgb(0x1E4B4B))
text("Add contacts", x: 1802, baseline: 38, size: 15, weight: "DemiBold", color: .white)
roundRect(CGRect(x: 1716, y: 12, width: 40, height: 40), radius: 20, stroke: boxLine)
roundRect(CGRect(x: 12, y: 58, width: 130, height: 36), radius: 6, fill: rgb(0xEAF0F6))
for (title, x) in [("All contacts", 48.0), ("My contacts", 190.0), ("Unassigned contacts", 330.0), ("Prospecting contacts", 530.0)] {
    ctx.setStrokeColor(muted); ctx.setLineWidth(1.2); ctx.stroke(CGRect(x: x - 22, y: 70, width: 12, height: 11))
    text(title, x: x, baseline: 82, size: 14, weight: "Medium", color: ink)
}
text("+", x: 728, baseline: 84, size: 20, weight: "Regular", color: muted)
ctx.setFillColor(line); ctx.fill(CGRect(x: 0, y: 100, width: CGFloat(width), height: 1))
roundRect(CGRect(x: 16, y: 112, width: 220, height: 34), radius: 17, stroke: boxLine)
text("Search", x: 52, baseline: 135, size: 14, weight: "Regular", color: muted)
ctx.setStrokeColor(muted); ctx.setLineWidth(1.5); ctx.strokeEllipse(in: CGRect(x: 30, y: 122, width: 11, height: 11))
roundRect(CGRect(x: 248, y: 112, width: 92, height: 34), radius: 17, fill: rgb(0xB7E5E3), stroke: rgb(0x7FD1CE))
text("Filter", x: 284, baseline: 135, size: 14, weight: "DemiBold", color: ink)
roundRect(CGRect(x: 350, y: 112, width: 104, height: 34), radius: 17, stroke: boxLine)
text("Sort by", x: 386, baseline: 135, size: 14, weight: "DemiBold", color: ink)
var fx: CGFloat = 22
for title in ["Contact owner", "Create date", "Last activity date", "Lead status"] {
    fx += text(title, x: fx, baseline: 175, size: 14, weight: "DemiBold", color: ink) + 8
    chevron(x: fx, y: 170, down: true, color: ink)
    fx += 32
}
text("Advanced filters", x: fx + 30, baseline: 175, size: 14, weight: "DemiBold", color: ink)

// Column positions (x of the text; icons sit to the left of name and company).
let colX: [CGFloat] = [145, 396, 780, 1040, 1202, 1405, 1528, 1615, 1705]
let headerX: [CGFloat] = [81, 396, 780, 1004, 1170, 1405, 1528, 1615, 1705]
let headerY: CGFloat = 215
ctx.setFillColor(line); ctx.fill(CGRect(x: 0, y: headerY + 18, width: CGFloat(width), height: 1))
checkbox(x: 28, y: headerY)
for (c, title) in headers.enumerated() {
    let w = text(title, x: headerX[c], baseline: headerY + 5, size: 13, weight: "DemiBold", color: ink)
    if c == headers.count - 1 {
        // Sort arrow after "Create Date".
        let ax = headerX[c] + w + 14
        ctx.setStrokeColor(ink); ctx.setLineWidth(1.4)
        ctx.move(to: CGPoint(x: ax, y: headerY + 6)); ctx.addLine(to: CGPoint(x: ax, y: headerY - 6))
        ctx.move(to: CGPoint(x: ax - 4, y: headerY - 2)); ctx.addLine(to: CGPoint(x: ax, y: headerY - 6)); ctx.addLine(to: CGPoint(x: ax + 4, y: headerY - 2))
        ctx.strokePath()
    }
}
ctx.setFillColor(line); ctx.fill(CGRect(x: 1928, y: headerY - 8, width: 1, height: 16))

let firstRow: CGFloat = 255, rowStep: CGFloat = 40
// The 28 table rows plus a half-visible row at the bottom edge, as in a real scrolled screenshot.
let partial = ["Nora Blackwood", "nblackwood@harborfinch.example.com", "+1 617-555-0177", "H…", "Harbor & Finch", "Jan 3…", "--", "Non-…", "Mar 4, 2025 9:55 AM GMT+6"]
for (r, row) in (rows + [partial]).enumerated() {
    // The last, half-visible row is scrolled a little further down, so only its top shows.
    let y = firstRow + CGFloat(r) * rowStep + (r == rows.count ? 4 : 0)
    ctx.setFillColor(line); ctx.fill(CGRect(x: 0, y: y + 20, width: CGFloat(width), height: 1))
    checkbox(x: 28, y: y)
    chevron(x: 91, y: y)
    logo(row[4], x: 113, y: y)
    text(row[0], x: colX[0], baseline: y + 5, size: 15, weight: "DemiBold", color: teal)
    let ew = text(row[1], x: colX[1], baseline: y + 5, size: 15, weight: "Medium", color: teal)
    linkIcon(x: colX[1] + ew + 9, y: y)
    // An empty phone is a plain grey placeholder, not a link.
    let noPhone = row[2] == "--"
    text(row[2], x: colX[2], baseline: y + 5, size: 15, weight: noPhone ? "Medium" : "DemiBold", color: noPhone ? ink : teal)
    avatar(x: 1010, y: y, tone: row[3] == "H…" ? 1 : 0)
    text(row[3], x: colX[3], baseline: y + 5, size: 15, weight: "Medium", color: ink)
    logo(row[4], x: 1170, y: y)
    text(row[4], x: colX[4], baseline: y + 5, size: 15, weight: "DemiBold", color: teal)
    for c in 5...8 { text(row[c], x: colX[c], baseline: y + 5, size: 15, weight: "Medium", color: ink) }
}

// MARK: Output

let image = ctx.makeImage()!
let png = fixtures.appendingPathComponent("crm-contacts.png")
let dest = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
precondition(CGImageDestinationFinalize(dest))

func csvField(_ s: String) -> String {
    s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
}
let csv = ([headers] + rows).map { $0.map(csvField).joined(separator: ",") }.joined(separator: "\n") + "\n"
try csv.write(to: fixtures.appendingPathComponent("crm-contacts.expected.csv"), atomically: true, encoding: .utf8)
print(png.path)
