// Offline render harness for the Werk muscle heat-map figures.
// Authors the anatomy in a 220x440 unit space per figure (SVG-style, y-down),
// renders front + back side by side to PNG so the shapes can be iterated visually
// before porting into HistoryView.swift.
//
// Run: swift render.swift && open muscle.png (the orchestrator Reads the PNG instead)

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - Tiny SVG path-data parser (absolute M/L/C/Q/Z only — all data is authored absolute)

func parsePath(_ d: String) -> CGMutablePath {
    let path = CGMutablePath()
    var nums: [CGFloat] = []
    var cmd: Character = " "
    var i = d.startIndex

    func flush() {
        var k = 0
        func pt() -> CGPoint { defer { k += 2 }; return CGPoint(x: nums[k], y: nums[k+1]) }
        while k < nums.count {
            switch cmd {
            case "M": path.move(to: pt()); cmd = "L"     // implicit lineto after moveto
            case "L": path.addLine(to: pt())
            case "C": let c1 = pt(), c2 = pt(), p = pt(); path.addCurve(to: p, control1: c1, control2: c2)
            case "Q": let c = pt(), p = pt(); path.addQuadCurve(to: p, control: c)
            default: k = nums.count
            }
        }
        nums.removeAll()
    }

    while i < d.endIndex {
        let ch = d[i]
        if "MLCQZ".contains(ch) {
            flush()
            cmd = ch
            if ch == "Z" { path.closeSubpath() }
            i = d.index(after: i)
        } else if ch == " " || ch == "," || ch == "\n" {
            i = d.index(after: i)
        } else {
            var j = i
            while j < d.endIndex, "0123456789.-".contains(d[j]) { j = d.index(after: j) }
            nums.append(CGFloat(Double(d[i..<j]) ?? 0))
            i = j
        }
    }
    flush()
    return path
}

// MARK: - Figure data
// Coordinate space: 220 wide x 440 tall per figure, centerline x = 110.
// Regions are authored for the viewer-LEFT side and mirrored; `mirror: false` = already symmetric/centered.

struct Region {
    let muscle: String      // Muscle rawValue, or "" for structural silhouette detail
    let d: String
    var mirror: Bool = true
}

// Open outer contour, crown -> down the viewer-left side -> crotch. Stroked as-is (x2 mirrored),
// filled with an added centerline close for the solid body.
let frontContour = """
M  110 6 C  99 6  91.5 15  91.5 30 C  91.5 41  96 48  102 53 L  101 64 \
C  95 72  83 75  70 80 C  56 85  47 93  47 106 C  46 126  45 146  42.5 164 C  39 174  37 188  35 198 C  34.5 204  35.5 208  36.5 211 \
C  32.9 217.1  27.6 226.9  26.3 234.6 C  25.1 240.1  29.1 240.1  31.2 236.8 C  29 243.4  26.7 249.9  27.5 255.4 C  28.4 259.8  31.4 258.7  32.6 254.3 \
C  32.4 259.8  34.3 262  36.4 258.7 C  39.6 254.3  41.9 246.6  44.1 240.1 L  48.6 225.8 C  50.8 219.3  52 215.2  50 211 C  52.5 196  54.5 180  57 166 C  59 154  60.5 143  62 134 L  70 118 \
C  74 131.8  78 145  78 156.6 C  78 169.8  77 179.7  77 187 C  76.5 191  77.5 194.5  79 198 \
C  73 210  69.4 232  68.7 252 C  67.8 276  70 298  74.4 314.5 C  75 325.4  75.7 334.2  76.5 340.7 \
C  72.3 345  69.8 360.1  70.1 377.5 C  70.6 392.6  75.1 405.6  78.9 413.2 C  78.7 418.6  77.5 424  74.3 428.3 \
C  71.2 432.7  73 437  78 437 L  92 437 C  96 437  98.1 433.8  97.3 428.3 L  95.9 412.1 \
C  95.4 399.1  93.9 384  93.5 366.6 C  93.9 355.8  95.3 345  96.7 334.2 L  96.9 327.6 C  97.3 318.9  98.5 312.3  99.8 303.5 \
C  101.5 283.8  103.2 264.2  104.9 246.6 C  106.3 233.5  107.7 222.6  110 216
"""

let backContour = frontContour   // same outer silhouette both views

// FRONT regions
let frontRegions: [Region] = [
    // traps visible from the front: slope from neck to shoulder
    Region(muscle: "traps", d: "M  102 64 C  96 70  86 74  75 78 C  84 80  96 77  102 72 Z"),
    // shoulder caps: front delt (inner lobe) + side delt (outer)
    Region(muscle: "frontDelts", d: "M  82 82 C  75 84  71 90  71 98 C  75 94  82 90  88 88 C  87 84  85 81  82 82 Z"),
    Region(muscle: "sideDelts", d: "M  78 82 C  64 85  50 94  50 106 C  50 114  55 117  59 113 C  66 106  70 96  78 90 Z"),
    // pec slab: clavicle line to sternum, rounded lower edge
    Region(muscle: "chest", d: "M  108 84 L  86 85 C  77 86  71 93  71 102 C  71 116  82 128  95 131 C  102 131.8  108 129  108 122 Z"),
    // biceps + forearm flexors
    Region(muscle: "biceps", d: "M  60 116 C  52 122  47 133.5  46 144.4 C  45.5 155.3  50 162.9  55 166.2 C  62 162.4  64.5 151  64.5 139.1 C  64.5 128  63 119  60 116 Z"),
    Region(muscle: "forearms", d: "M  54 169.8 C  46 176.4  40 187.9  37.5 199.5 C  36.5 206.1  37 211  39 213.5 C  46 208.6  51 197.8  54.5 186.3 C  56.5 178.9  56.5 173.9  54 169.8 Z"),
    // rectus abdominis: 4 stacked cells (left column; mirror makes the six-pack grid)
    Region(muscle: "abs", d: "M  108 136.8 L  96 138.4 C  94 141.7  94 146.7  96 150 L  108 150.8 Z"),
    Region(muscle: "abs", d: "M  108 154.1 L  96 153.3 C  94 156.6  94 161.5  96 164.8 L  108 165.7 Z"),
    Region(muscle: "abs", d: "M  108 169 L  96 168.1 C  94 171.4  94 176.4  96 179.7 L  108 180.5 Z"),
    Region(muscle: "abs", d: "M  108 183.8 L  96 183 C  95 189.6  98 197.8  104 202.8 C  106 199.5  108 192.9  108 187.9 Z"),
    // obliques: slanted side strip
    Region(muscle: "abs", d: "M  92 140.1 C  86 145  82 154.9  82 164.8 C  82 176.4  86 186.3  92 192.9 C  94 186.3  93 176.4  92 166.5 C  91 156.6  91 146.7  92 140.1 Z"),
    // quads: vastus lateralis (outer), rectus femoris (mid), vastus medialis (inner teardrop)
    Region(muscle: "quads", d: "M  77.4 231.3 C  71.9 244.5  70.1 268.5  71.3 290.4 C  71.8 303.5  74.4 314.5  78.3 318.9 C  82.6 310.1  84.4 288.2  84.1 268.5 C  83.8 248.8  81.3 235.7  77.4 231.3 Z"),
    Region(muscle: "quads", d: "M  89.5 229.1 C  86 242.3  84.2 266.3  84.4 288.2 C  84.9 301.4  86.6 310.1  89.5 312.3 C  93.8 303.5  96.6 281.7  97.4 259.8 C  97 242.3  93.4 231.3  89.5 229.1 Z"),
    Region(muscle: "quads", d: "M  97.8 275.1 C  95.4 286  94.9 301.4  96.5 312.3 C  98.3 318.9  101.3 317.8  102.6 310.1 C  104 299.2  103.5 283.8  101.8 276.2 C  100 270.7  99 270.7  97.8 275.1 Z"),
    // adductors: inner-thigh wedge
    Region(muscle: "adductors", d: "M  101.5 229.1 C  98.1 240.1  96.6 253.2  98.1 268.5 C  101.2 264.2  104.7 251  106.2 237.9 C  106.5 229.1  104.6 225.8  101.5 229.1 Z"),
    // calves from the front: outer sliver (tib/peroneal area reads as calf mass)
    Region(muscle: "calves", d: "M  79.5 340.7 C  75.1 351.5  73.5 368.8  74.8 386.1 C  75.5 394.8  78.3 400.2  81.3 401.3 C  84.6 392.6  86.3 373.1  85.8 358 C  85.3 346.1  82.5 340.7  79.5 340.7 Z"),
]

// BACK regions
let backRegions: [Region] = [
    // traps: half-diamond from neck to shoulder, tapering to mid-spine
    Region(muscle: "traps", d: "M  110 58 C  103 64  93 71  80 78 C  89 85  98 99  103 119 C  106 131  109 140.9  110 145.9 Z"),
    Region(muscle: "rearDelts", d: "M  72 82 C  60 86  51 95  51 106 C  51 112  56 116  60 112 C  66 105  71 96  76 88 C  75 84  74 81  72 82 Z"),
    // upper back (rhomboid / teres area) between trap edge and lat top
    Region(muscle: "back", d: "M  90 96 C  83 100  78 108  78 118 C  82 124  88 127  93 128 C  96 120  97 108  95 100 C  94 96  92 94  90 96 Z"),
    // lats: wing from armpit to waist taper
    Region(muscle: "lats", d: "M  76 124 C  85 129  97 131.8  105 133.5 L  107 138.4 C  106 156.6  102 173.1  95 183 C  90 174.7  83 161.5  79 150 C  76 140.1  75 131.8  76 124 Z"),
    // erectors: column beside the spine
    Region(muscle: "lowerBack", d: "M  108 148.3 L  101 151.6 C  99 164.8  100 184.6  103 201.1 C  105 206.1  108 207.7  108 201.1 Z"),
    // triceps: long+lateral head mass
    Region(muscle: "triceps", d: "M  60 114 C  52 120  47 133.5  46 146 C  45.5 156.9  50 164.5  55 167.8 C  62 163.2  64.5 151  64.5 137.4 C  64.5 126  63 117  60 114 Z"),
    Region(muscle: "forearms", d: "M  52 171.4 C  45 178  39 189.6  37.5 201.1 C  36.5 207.7  37.5 211.9  39.5 214.3 C  46 208.6  51 197.8  54 186.3 C  55.5 179.7  54.5 174.7  52 171.4 Z"),
    // glutes: big rounded slab
    Region(muscle: "glutes", d: "M  109 209.4 C  94 209.4  83 215.2  79.6 226.9 C  75.9 244.5  80.3 262  92.1 268.5 C  100.9 272.9  107.1 267.4  107.6 253.2 Z"),
    // hamstrings: two long heads
    Region(muscle: "hamstrings", d: "M  77.8 277.3 C  73.3 290.4  71.6 310.1  73.9 329.8 C  75.5 340.7  78.2 347.2  81.2 349.3 C  84.5 340.7  86.3 318.9  86 299.2 C  85.5 284.9  81.8 277.3  77.8 277.3 Z"),
    Region(muscle: "hamstrings", d: "M  89.7 279.5 C  86.2 292.6  84.5 312.3  85.8 332 C  86.4 342.8  89.2 349.3  92.1 350.4 C  96.5 340.7  98.3 318.9  98 299.2 C  97.5 284.9  93.7 279.5  89.7 279.5 Z"),
    // gastrocnemius: two heads per leg
    Region(muscle: "calves", d: "M  77.2 349.3 C  72.8 360.1  71.1 377.5  72.6 392.6 C  73.3 401.3  77.1 405.6  80.3 401.3 C  83.6 392.6  84.3 373.1  83.8 360.1 C  83.1 351.5  80.3 346.1  77.2 349.3 Z"),
    Region(muscle: "calves", d: "M  89.1 351.5 C  86.8 360.1  85.2 375.3  86.8 388.3 C  87.5 395.9  90.4 398  92.6 393.7 C  94.9 384  95.5 366.6  94.9 356.9 C  94.2 349.3  91.3 346.1  89.1 351.5 Z"),
]

// MARK: - Render

let W = 560, H = 500
let ctx = CGContext(data: nil, width: W * 2, height: H * 2, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: 2, y: 2)
// background
ctx.setFillColor(CGColor(red: 0.035, green: 0.045, blue: 0.05, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
// flip to SVG-style y-down
ctx.translateBy(x: 0, y: CGFloat(H))
ctx.scaleBy(x: 1, y: -1)

// sample heat palette to preview all states
let heat: [String: CGColor] = [
    "chest":      CGColor(red: 0.44, green: 0.86, blue: 0.51, alpha: 1),   // on target
    "frontDelts": CGColor(red: 0.95, green: 0.65, blue: 0.25, alpha: 1),   // high
    "sideDelts":  CGColor(red: 0.95, green: 0.65, blue: 0.25, alpha: 1),
    "quads":      CGColor(red: 0.16, green: 0.55, blue: 0.40, alpha: 1),   // low-green
    "triceps":    CGColor(red: 0.90, green: 0.28, blue: 0.25, alpha: 1),   // over
    "traps":      CGColor(red: 0.95, green: 0.80, blue: 0.30, alpha: 1),
    "lats":       CGColor(red: 0.90, green: 0.28, blue: 0.25, alpha: 1),
    "glutes":     CGColor(red: 0.44, green: 0.86, blue: 0.51, alpha: 1),
]
let dim = CGColor(gray: 0.22, alpha: 1)
let bodyFill = CGColor(red: 0.06, green: 0.07, blue: 0.075, alpha: 1)
let outline = CGColor(gray: 0.55, alpha: 0.9)

func mirrored(_ p: CGPath) -> CGPath {
    var t = CGAffineTransform(translationX: 220, y: 0).scaledBy(x: -1, y: 1)
    return p.copy(using: &t)!
}

func drawFigure(contour: String, regions: [Region], at offset: CGPoint) {
    ctx.saveGState()
    ctx.translateBy(x: offset.x, y: offset.y)

    let half = parsePath(contour)
    // fill: close each half to the centerline; the two fills abut seamlessly
    for p in [half as CGPath, mirrored(half)] {
        let closed = p.mutableCopy()!
        closed.closeSubpath()
        ctx.addPath(closed)
    }
    ctx.setFillColor(bodyFill)
    ctx.fillPath()
    // stroke: outer contour only
    for p in [half as CGPath, mirrored(half)] { ctx.addPath(p) }
    ctx.setStrokeColor(outline)
    ctx.setLineWidth(1.2)
    ctx.setLineCap(.round)
    ctx.strokePath()

    for r in regions {
        let p = parsePath(r.d)
        for path in r.mirror ? [p as CGPath, mirrored(p)] : [p as CGPath] {
            ctx.addPath(path)
            ctx.setFillColor(heat[r.muscle] ?? dim)
            ctx.fillPath()
        }
    }
    ctx.restoreGState()
}

drawFigure(contour: frontContour, regions: frontRegions, at: CGPoint(x: 30, y: 30))
drawFigure(contour: backContour, regions: backRegions, at: CGPoint(x: 310, y: 30))

let img = ctx.makeImage()!
let url = URL(fileURLWithPath: "muscle.png")
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("wrote muscle.png")
