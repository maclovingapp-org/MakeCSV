import Foundation

/// Combines the words several passes read into one set of words, voting on each word's text.
enum Voting {
    /// Two readings are of the same word when their boxes overlap this much.
    static let matchIoU = 0.3

    static func merge(_ passes: [[RawWord]], passCount: Int) -> [Word] {
        // Cluster words across passes. Spatial index by row band keeps this near-linear on huge images.
        struct Cluster {
            var members: [RawWord]
            var box: Box
        }
        var clusters: [Cluster] = []
        var bands: [Int: [Int]] = [:]
        let all = passes.flatMap { $0 }
        guard !all.isEmpty else { return [] }
        let heights = all.map(\.box.height).sorted()
        let band = max(8, heights[heights.count / 2])

        func bandKeys(_ b: Box) -> ClosedRange<Int> {
            Int(floor(b.minY / band))...Int(floor(b.maxY / band))
        }

        for word in all {
            var best: (index: Int, score: Double)?
            var seen = Set<Int>()
            for key in bandKeys(word.box) {
                for index in bands[key] ?? [] where seen.insert(index).inserted {
                    let c = clusters[index]
                    // One reading per pass in each cluster.
                    if c.members.contains(where: { $0.pass == word.pass }) { continue }
                    let score = overlapScore(word.box, c.box)
                    if score >= matchIoU, score > (best?.score ?? 0) { best = (index, score) }
                }
            }
            if let best {
                clusters[best.index].members.append(word)
            } else {
                clusters.append(Cluster(members: [word], box: word.box))
                for key in bandKeys(word.box) { bands[key, default: []].append(clusters.count - 1) }
            }
        }

        return clusters.map { cluster in
            resolve(cluster.members, passCount: passCount)
        }
    }

    /// IoU, but also accepts a word that sits almost entirely inside the other (passes split words differently).
    static func overlapScore(_ a: Box, _ b: Box) -> Double {
        let inter = a.intersectionArea(b)
        guard inter > 0 else { return 0 }
        let containment = inter / min(a.width * a.height, b.width * b.height)
        return max(a.iou(b), containment >= 0.85 && a.verticalOverlap(b) > 0.6 ? 0.5 : 0)
    }

    static func resolve(_ members: [RawWord], passCount: Int, expected: FieldType? = nil) -> Word {
        var tally: [String: (count: Int, conf: Float)] = [:]
        for m in members {
            let t = tally[m.text] ?? (0, 0)
            tally[m.text] = (t.count + 1, max(t.conf, m.visionConfidence))
        }
        let ranked = tally.sorted { a, b in
            if a.value.count != b.value.count { return a.value.count > b.value.count }
            let pa = FieldType.plausibility(a.key, expected: expected), pb = FieldType.plausibility(b.key, expected: expected)
            if pa != pb { return pa > pb }
            if a.value.conf != b.value.conf { return a.value.conf > b.value.conf }
            return a.key < b.key
        }
        let winner = ranked[0]
        // Prefer the box from the highest-resolution pass: it is the tightest.
        let box = members.max(by: { $0.pass < $1.pass })?.box ?? members[0].box
        let agreement = Double(winner.value.count) / Double(max(passCount, 1))
        return Word(text: winner.key, box: box, confidence: agreement, alternatives: ranked.dropFirst().map(\.key))
    }
}
