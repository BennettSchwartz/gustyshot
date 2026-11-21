import Accelerate
import Foundation

/// Per-row fingerprints of one frame, used to work out how far content scrolled between frames.
///
/// * `hashes` — an exact 64-bit hash of each row's RGBA bytes (screen content that merely scrolls
///   is pixel-identical, so equal hashes are the strongest evidence).
/// * `bins` — the row's grayscale luminance averaged into `binCount` column bins. Used for a
///   tolerant comparison, so a row that differs only in a narrow strip (an overlay scroll bar
///   thumb, a blinking caret) still counts as the same row.
/// * `rowMeans` — each row's average luminance, a coarse profile for when no row matches exactly.
/// * `distinctive` — rows whose exact content occurs at most `maxRepeats` times in the frame.
///   Blank rows and repeated rules match anywhere, so they carry no position information.
///
/// The per-pixel work runs in Accelerate (vImage / vDSP), so it stays fast even in debug builds.
struct FrameSignature {
    let width: Int
    let height: Int
    let binCount: Int
    let hashes: [UInt64]
    let bins: [UInt8]
    let rowMeans: [UInt8]
    let distinctive: [Bool]
    /// hash → topmost row with that hash, for distinctive rows only; further rows via `nextSameRow`.
    let firstRowForHash: [UInt64: Int32]
    let nextSameRow: [Int32]

    static let maxRepeats = 3

    static func binCount(forWidth width: Int) -> Int { max(1, min(64, width / 4)) }

    init(_ pixels: PixelBuffer) {
        let w = pixels.width, h = pixels.height
        let nb = FrameSignature.binCount(forWidth: w)
        // Equal-width bins over the centred columns; the few leftover edge columns (< nb) are
        // covered by the exact hash only.
        let binWidth = max(w / nb, 1)
        let used = nb * binWidth
        let firstColumn = (w - used) / 2
        width = w
        height = h
        binCount = nb

        let rowBytes = w * 4
        var hashes = [UInt64](repeating: 0, count: h)
        var luma = [UInt8](repeating: 0, count: h * used)
        pixels.bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            // Exact row hashes (the standard library's SipHash; its per-process seed is fine
            // because hashes are only ever compared within one session).
            for y in 0..<h {
                var hasher = Hasher()
                hasher.combine(bytes: UnsafeRawBufferPointer(start: base + y * rowBytes, count: rowBytes))
                hashes[y] = UInt64(UInt(bitPattern: hasher.finalize()))
            }
            // Luminance (Rec. 601 weights on R, G, B; alpha ignored), rounded.
            luma.withUnsafeMutableBytes { out in
                var src = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base + firstColumn * 4),
                    height: vImagePixelCount(h), width: vImagePixelCount(used), rowBytes: rowBytes
                )
                var dst = vImage_Buffer(
                    data: out.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(used), rowBytes: used
                )
                let weights: [Int16] = [77, 150, 29, 0]
                _ = vImageMatrixMultiply_ARGB8888ToPlanar8(&src, &dst, weights, 256, nil, 128, vImage_Flags(kvImageNoFlags))
            }
        }

        // The luminance plane is one contiguous signal of h × nb runs of `binWidth` samples, so a
        // single box-filter decimation averages every bin of every row; a second one averages
        // each row's bins into the row mean.
        var lumaF = [Float](repeating: 0, count: luma.count)
        vDSP_vfltu8(luma, 1, &lumaF, 1, vDSP_Length(luma.count))
        var binsF = [Float](repeating: 0, count: h * nb)
        let box = [Float](repeating: 1 / Float(binWidth), count: binWidth)
        vDSP_desamp(lumaF, vDSP_Stride(binWidth), box, &binsF, vDSP_Length(h * nb), vDSP_Length(binWidth))
        var meansF = [Float](repeating: 0, count: h)
        let rowBox = [Float](repeating: 1 / Float(nb), count: nb)
        vDSP_desamp(binsF, vDSP_Stride(nb), rowBox, &meansF, vDSP_Length(h), vDSP_Length(nb))
        let bins = FrameSignature.roundedBytes(&binsF)
        let means = FrameSignature.roundedBytes(&meansF)

        // Frequency of each exact row, and chains of rows sharing a hash (bottom-up so each
        // chain runs top to bottom).
        var counts = [UInt64: Int32](minimumCapacity: h)
        for hash in hashes { counts[hash, default: 0] += 1 }
        var distinctive = [Bool](repeating: false, count: h)
        var first = [UInt64: Int32](minimumCapacity: h)
        var next = [Int32](repeating: -1, count: h)
        for y in stride(from: h - 1, through: 0, by: -1) {
            let hash = hashes[y]
            guard let n = counts[hash], n <= FrameSignature.maxRepeats else { continue }
            distinctive[y] = true
            if let below = first[hash] { next[y] = below }
            first[hash] = Int32(y)
        }

        self.hashes = hashes
        self.bins = bins
        self.rowMeans = means
        self.distinctive = distinctive
        self.firstRowForHash = first
        self.nextSameRow = next
    }

    /// Rounds non-negative floats to the nearest byte (in place scratch, then converted).
    private static func roundedBytes(_ values: inout [Float]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: values.count)
        var half: Float = 0.5
        values.withUnsafeMutableBufferPointer { v in
            guard let p = v.baseAddress else { return }
            vDSP_vsadd(p, 1, &half, p, 1, vDSP_Length(v.count))
            vDSP_vfixu8(p, 1, &out, 1, vDSP_Length(v.count))
        }
        return out
    }
}

/// Thresholds for frame matching, derived from the frame size.
struct MatchTuning: Equatable {
    /// Luminance levels two bins may differ by and still count as equal.
    var binTolerance = 6
    /// Luminance levels a bin may differ from the background by in a blank row.
    var blankTolerance = 2
    /// How many bins may differ for two rows to still be "similar" (scroll bar strip, caret…).
    var maxBadBins: Int
    /// Fewest overlapping rows a scroll offset must leave to be considered.
    var minOverlap: Int
    /// Fewest informative rows that must agree before an offset is trusted.
    var minEvidence = 5
    /// Fraction of informative rows that must agree.
    var acceptRatio = 0.8

    init(width: Int, height: Int) {
        let nb = FrameSignature.binCount(forWidth: width)
        // A strip of about 40 px (or 6% of the width) may differ: wide enough for a scroll bar.
        let fraction = max(0.06, 40 / Double(max(width, 1)))
        maxBadBins = min(max(2, Int((Double(nb) * fraction).rounded(.up))), max(nb / 4, 1))
        minOverlap = max(8, height / 40)
    }
}

enum RowComparison { case exact, similar, different }

/// Score of one candidate scroll offset over the overlapping band of two frames.
struct OffsetScore: Equatable {
    var offset: Int
    var exact = 0
    var similar = 0
    var bad = 0

    var evidence: Int { exact + similar }
    var total: Int { exact + similar + bad }
    /// Share of informative rows that agree (exact or similar).
    var agreement: Double { total == 0 ? 0 : Double(evidence) / Double(total) }
    /// Agreement that prefers pixel-exact rows, used to choose between candidates.
    var ranking: Double { total == 0 ? 0 : (Double(exact) + 0.75 * Double(similar)) / Double(total) }

    func isAccepted(_ tuning: MatchTuning) -> Bool {
        evidence >= tuning.minEvidence && agreement >= tuning.acceptRatio
    }
}

enum MatchDecision: Equatable {
    /// Nothing scrolled (or the change is too small to measure yet).
    case identical
    /// Content moved by `offset` rows: row `j` of the new frame shows what row `j + offset` of the
    /// previous frame showed. Positive = scrolled down. `top`/`bottom` are the fixed bands
    /// (sticky header / footer rows that stayed put).
    case shifted(offset: Int, top: Int, bottom: Int)
    /// No offset explains the change with confidence.
    case noMatch
}

/// Finds the vertical scroll offset between two frames. Pure functions over `FrameSignature`s.
enum FrameMatcher {
    static func compare(_ a: FrameSignature, _ i: Int, _ b: FrameSignature, _ j: Int, _ tuning: MatchTuning) -> RowComparison {
        if a.hashes[i] == b.hashes[j] { return .exact }
        let nb = a.binCount
        var bad = 0
        let ai = i * nb, bj = j * nb
        for k in 0..<nb where abs(Int(a.bins[ai + k]) - Int(b.bins[bj + k])) > tuning.binTolerance {
            bad += 1
            if bad > tuning.maxBadBins { return .different }
        }
        return .similar
    }

    /// True when rows `range` all show one flat colour (an empty background), allowing a narrow
    /// strip that differs, such as an overlay scroll bar.
    static func isBlank(_ s: FrameSignature, rows range: Range<Int>, _ tuning: MatchTuning) -> Bool {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= s.height else { return false }
        let nb = s.binCount
        // The background is the most common bin value across the band.
        var histogram = [Int](repeating: 0, count: 256)
        for i in (range.lowerBound * nb)..<(range.upperBound * nb) { histogram[Int(s.bins[i])] += 1 }
        guard let background = histogram.indices.max(by: { histogram[$0] < histogram[$1] }) else { return false }
        for y in range {
            var odd = 0
            let row = y * nb
            for k in 0..<nb where abs(Int(s.bins[row + k]) - background) > tuning.blankTolerance {
                odd += 1
                if odd > tuning.maxBadBins { return false }
            }
        }
        return true
    }

    /// Rows at the top and bottom that look the same at the same position in both frames
    /// (toolbars, sticky headers, status bars — or blank margins, which is harmless).
    static func fixedBands(_ a: FrameSignature, _ b: FrameSignature, _ tuning: MatchTuning) -> (top: Int, bottom: Int) {
        let h = a.height
        var top = 0
        while top < h, compare(a, top, b, top, tuning) != .different { top += 1 }
        if top == h { return (h, 0) }
        var bottom = 0
        while bottom < h - top, compare(a, h - 1 - bottom, b, h - 1 - bottom, tuning) != .different { bottom += 1 }
        return (top, bottom)
    }

    /// Scores `offset` over the rows outside the fixed bands.
    static func score(_ prev: FrameSignature, _ next: FrameSignature, offset d: Int, top: Int, bottom: Int, _ tuning: MatchTuning) -> OffsetScore {
        let h = prev.height
        let lo = max(top, top - d)
        let hi = min(h - bottom, h - bottom - d)
        var s = OffsetScore(offset: d)
        guard hi > lo else { return s }
        for j in lo..<hi {
            let i = j + d
            let informative = prev.distinctive[i] || next.distinctive[j]
            switch compare(prev, i, next, j, tuning) {
            case .exact: if informative { s.exact += 1 }
            case .similar: if informative { s.similar += 1 }
            case .different: s.bad += 1
            }
        }
        return s
    }

    /// Candidate offsets voted for by rows whose exact content appears in both frames.
    static func votedOffsets(_ prev: FrameSignature, _ next: FrameSignature, top: Int, bottom: Int, maxShift: Int, limit: Int = 6) -> [Int] {
        let h = prev.height
        guard maxShift > 0 else { return [] }
        var votes = [Int32](repeating: 0, count: 2 * maxShift + 1)
        for j in top..<(h - bottom) where next.distinctive[j] {
            guard var i = prev.firstRowForHash[next.hashes[j]].map(Int.init) else { continue }
            while i >= 0 {
                let d = i - j
                if i >= top, i < h - bottom, abs(d) <= maxShift { votes[d + maxShift] += 1 }
                i = Int(prev.nextSameRow[i])
            }
        }
        var ranked: [(offset: Int, votes: Int32)] = []
        for (k, v) in votes.enumerated() where v >= 2 { ranked.append((k - maxShift, v)) }
        ranked.sort { $0.votes != $1.votes ? $0.votes > $1.votes : abs($0.offset) < abs($1.offset) }
        return ranked.prefix(limit).map(\.offset)
    }

    /// Fallback candidates from the per-row mean-luminance profile, for content where no row is
    /// pixel-identical between frames (e.g. an overlay covering every row).
    static func profileOffsets(_ prev: FrameSignature, _ next: FrameSignature, top: Int, bottom: Int, maxShift: Int, minOverlap: Int, limit: Int = 4) -> [Int] {
        let h = prev.height
        guard maxShift > 0 else { return [] }
        var ranked: [(offset: Int, agreement: Double)] = []
        prev.rowMeans.withUnsafeBufferPointer { pm in
            next.rowMeans.withUnsafeBufferPointer { nm in
                for d in -maxShift...maxShift {
                    let lo = max(top, top - d)
                    let hi = min(h - bottom, h - bottom - d)
                    let overlap = hi - lo
                    guard overlap >= minOverlap else { continue }
                    let step = max(1, overlap / 256)
                    var agree = 0, n = 0
                    var j = lo
                    while j < hi {
                        if abs(Int(pm[j + d]) - Int(nm[j])) <= 1 { agree += 1 }
                        n += 1
                        j += step
                    }
                    ranked.append((d, Double(agree) / Double(max(n, 1))))
                }
            }
        }
        ranked.sort { $0.agreement != $1.agreement ? $0.agreement > $1.agreement : abs($0.offset) < abs($1.offset) }
        return ranked.prefix(limit).map(\.offset)
    }

    /// Best accepted score: highest ranking; among near ties, the one backed by more rows
    /// (the smaller shift when content repeats periodically).
    static func best(_ scores: [OffsetScore], _ tuning: MatchTuning) -> OffsetScore? {
        let accepted = scores.filter { $0.isAccepted(tuning) }
        guard let top = accepted.map(\.ranking).max() else { return nil }
        return accepted
            .filter { $0.ranking >= top - 0.02 }
            .max { a, b in a.evidence != b.evidence ? a.evidence < b.evidence : abs(a.offset) > abs(b.offset) }
    }

    static func match(_ prev: FrameSignature, _ next: FrameSignature, _ tuning: MatchTuning) -> MatchDecision {
        guard prev.width == next.width, prev.height == next.height, prev.binCount == next.binCount else { return .noMatch }
        if prev.hashes == next.hashes { return .identical }
        let h = prev.height
        let (top, bottom) = fixedBands(prev, next, tuning)
        let region = h - top - bottom
        let maxShift = region - tuning.minOverlap
        // Only a sliver changed: nothing measurable scrolled yet (a caret blink, a hover effect).
        guard maxShift >= 1 else { return .identical }

        var tried = Set<Int>()
        var scores: [OffsetScore] = []
        func consider(_ offsets: [Int]) {
            for d in offsets where tried.insert(d).inserted {
                scores.append(score(prev, next, offset: d, top: top, bottom: bottom, tuning))
            }
        }
        consider([0] + votedOffsets(prev, next, top: top, bottom: bottom, maxShift: maxShift))
        if best(scores, tuning) == nil {
            consider(profileOffsets(prev, next, top: top, bottom: bottom, maxShift: maxShift, minOverlap: tuning.minOverlap))
        }
        guard let winner = best(scores, tuning) else { return .noMatch }
        return winner.offset == 0 ? .identical : .shifted(offset: winner.offset, top: top, bottom: bottom)
    }
}
