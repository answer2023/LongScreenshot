import Foundation

struct CaptureSegment: Equatable, Sendable {
    let url: URL
    let width: Int
    let height: Int
    /// 自动存进相册后的编号，删除原图时用。
    var assetID: String?
}

/// 采集途中给用户看的进度。
struct CaptureProgress: Equatable, Sendable {
    /// 已经接了多少屏的十倍，1.5 屏是 15。
    var tenths = 0
    /// 正对不上，需要滑慢点或往回滑。
    var isLost = false
}

struct CaptureStats: Sendable {
    var frameWidth = 0
    var frameHeight = 0
    var processed = 0
    var matched = 0
    var lost = 0
    /// 最近一段从首帧的第几行开始写。
    var top = 0
    var header = 0
    var footer = 0
    /// 开头换成了灵动岛展开之前的画面。
    var replacedTop = false
}

/// 滚动长截图的核心：逐帧输入，边匹配边写 PNG。不依赖任何采集框架。非线程安全，在单一串行队列里用。
final class ScrollCaptureSession {
    enum Status: Equatable { case unchanged, tracked, lost, full }

    /// 新露出的行达到可见高度的这个比例才写一次，接缝和舍入误差都少。
    private let commitFraction = 0.25
    /// 丢失状态下新画面自己滚过这么多（占可见高度），认为换了页面。
    private let switchFraction = 0.30
    /// 一段至少要滚动这么多屏才保留。
    private let keepScreens = 0.5
    private let staticFraction = 0.002
    /// 失配时画面变化超过这个比例才算“还在动”，转圈、闪烁之类的小动画不算。
    private let movingFraction = 0.08
    /// 一直对不上、新画面也没有在滚动，最多等这么久就自动结束。
    private let maxLostDuration = 10.0
    /// 固定栏认出来之前最多暂存几帧。
    private let maxHeld = 4
    /// 一帧之内最多滑过这么多（占屏高）；跟丢后每多一帧放宽一份。
    private let maxStep = 0.5
    /// 栏还不知道时，上下这两块不作匹配证据。
    private let unknownTop = 0.13
    private let unknownBottom = 0.12

    /// 一个连续页面的跟踪状态。
    private final class Track {
        var key: ReferenceSignature
        var keyPosition = 0.0
        var lastSignature: FrameSignature
        var lastPosition = 0.0
        let last: NV12Buffer
        /// 首帧像素，第一次写出后释放。
        var first: NV12Buffer?
        var firstTime: TimeInterval
        /// 开头被展开的灵动岛挡住，又没有没挡住的画面可换。
        var isTopCovered = false
        /// 固定栏还没认出来、又不得不换关键帧时，暂存换下来的帧，写出时按顺序补上。
        var held: [(buffer: NV12Buffer, position: Double)] = []
        var maxPosition = 0.0
        var moveAnchor = 0.0
        var velocity = 0.0
        var rebased = false
        var bars = BarEstimator()
        var output: SegmentOutput?
        /// 已输出到的绝对行（不含）。
        var frontier = 0

        init(_ frame: NV12Frame, _ signature: FrameSignature, time: TimeInterval) {
            firstTime = time
            key = ReferenceSignature(signature)
            lastSignature = signature
            last = NV12Buffer(frame)
            first = NV12Buffer(frame)
        }

        var width: Int { last.width }
        var height: Int { last.height }
        var visibleEnd: Int { height - bars.footer - 2 }
        /// 除了最后一屏，都接到这里为止：悬浮按钮的阴影会淡淡地伸到底栏上面，接进去每条缝都有一道印。
        /// 顶栏底栏很厚、中间剩得不多时少让一些，免得接不上。
        var seamEnd: Int {
            guard bars.footer > 0 else { return visibleEnd }
            return visibleEnd - min(Int(Double(height) * 0.02), max(0, visibleEnd - bars.header) / 8)
        }
        var visibleHeight: Int { max(1, visibleEnd - bars.header) }

        /// 首帧还没写出时，把起点挪到这一帧。
        func rebase(_ frame: NV12Frame, _ signature: FrameSignature, time: TimeInterval) {
            first?.copy(frame)
            firstTime = time
            held = []
            key = ReferenceSignature(signature)
            keyPosition = 0
            lastSignature = signature
            lastPosition = 0
            maxPosition = 0
            moveAnchor = 0
            velocity = 0
        }
    }

    static let forgottenAfter: TimeInterval = 600

    private let directory: URL
    private let maxRows: Int
    private let matcher = ScrollMatcher()
    private var current: Track?
    /// 丢失期间看到的新画面，可能是换了页面。
    private var candidate: Track?
    private var stills = StillFrames()
    /// 保留下来的某一段，开头被展开的灵动岛挡住了。
    private(set) var isTopCovered = false
    private var segments: [CaptureSegment] = []
    private var segmentCounter = 0
    private var isFinished = false
    private(set) var reachedLimit = false
    /// 保留下来的某一段之后跟丢了、另起了一段：中间可能漏了内容。
    private(set) var hasGap = false
    private var lostAfterKept = false
    private(set) var lastMovementTime: TimeInterval?
    private var firstFrameTime: TimeInterval?
    /// 连续失配的帧数。
    private var lostFrames = 0
    /// 连续失配开始（或新画面最近一次滚动）的时间。
    private var lostSince: TimeInterval?
    private(set) var stats = CaptureStats()

    /// 给定画面宽高，状态栏占几行。
    private let statusBarRows: (Int, Int) -> Int
    /// 在第一张的最上面留一次状态栏。
    private let keepsStatusBar: Bool

    init(directory: URL, maxRows: Int = 60_000, keepsStatusBar: Bool = false,
         statusBarRows: @escaping (Int, Int) -> Int = { StatusBarHeight.rows(width: $0, height: $1) }) {
        self.directory = directory
        self.statusBarRows = statusBarRows
        self.keepsStatusBar = keepsStatusBar
        self.maxRows = maxRows
    }

    /// 已经滚够半屏（或已有完成的段），并且 idle 秒没有移动。idle 是 nil 表示由用户自己停，
    /// 只在很久没动时兜底，免得忘了停、一直录下去。
    func shouldAutoStop(now: TimeInterval, idle: TimeInterval? = 3) -> Bool {
        guard let idle else {
            // 没滚够半屏也算，不然误点之后会一直录。
            return (lastMovementTime ?? firstFrameTime).map { now - $0 >= Self.forgottenAfter } ?? false
        }
        let still = lastMovementTime.map { now - $0 >= idle } ?? false
        let stuck = lostSince.map { now - $0 >= maxLostDuration } ?? false
        guard still || stuck else { return false }
        if !segments.isEmpty { return true }
        guard let current else { return false }
        return current.maxPosition >= Double(current.height) * keepScreens
    }

    @discardableResult
    func process(_ frame: NV12Frame, time: TimeInterval) throws -> Status {
        if isFinished || reachedLimit { return .full }
        // 太小的画面算不出行特征。
        guard frame.width >= FrameSignature.columns, frame.height >= FrameSignature.columns else { return .unchanged }
        if firstFrameTime == nil { firstFrameTime = time }
        stats.processed += 1
        stats.frameWidth = frame.width
        stats.frameHeight = frame.height
        let signature = FrameSignature(frame)

        if let track = current, track.width != frame.width || track.height != frame.height {
            current = nil
            candidate = nil
            lostSince = nil
            lostFrames = 0
            try close(track)
        }
        // 画面不变时系统不送新帧：上一张其实一直停到了现在。
        if candidate == nil, let track = current, track.output == nil, track.lastPosition == 0 {
            track.firstTime = time
            stills.stayed(until: time)
        }
        guard let track = current else {
            current = Track(frame, signature, time: time)
            stills.add(frame, signature, time: time)
            return .tracked
        }

        let recent = candidate ?? track
        if signature.changedFraction(from: recent.lastSignature) < staticFraction {
            // 顶部回弹停稳后，以停稳的位置为起点。
            if candidate == nil, track.output == nil, track.rebased, track.lastPosition > 0,
               track.lastPosition < Double(track.height) * 0.2 {
                track.rebase(frame, signature, time: time)
                stills.pageMoved()
                track.rebased = false
            }
            if candidate == nil, track.output == nil, track.lastPosition == 0 {
                stills.add(frame, signature, time: time)
            }
            return .unchanged
        }

        var offset = match(track, signature, lostFrames: lostFrames)
        if offset == nil, track.lastPosition != track.keyPosition {
            // 和关键帧对不上：先保住上一帧的内容，改用它当关键帧再试。
            // 栏还没认出来时不写，免得把状态栏、底栏接进长图，先暂存。
            if track.output != nil || track.bars.isKnown || track.held.count >= maxHeld {
                try commit(track, track.last.frame, at: track.lastPosition)
            } else {
                track.held.append((NV12Buffer(track.last.frame), track.lastPosition))
            }
            track.key = ReferenceSignature(track.lastSignature)
            track.keyPosition = track.lastPosition
            offset = match(track, signature, lostFrames: lostFrames)
        }
        var status = Status.tracked
        if let offset {
            candidate = nil
            lostSince = nil
            lostFrames = 0
            stats.matched += 1
            try accept(track, frame, signature, offset: offset, time: time, commits: true)
        } else {
            stats.lost += 1
            try handleLost(track, frame, signature, time: time)
            lostFrames = candidate == nil ? 0 : lostFrames + 1
            if candidate != nil { status = .lost }
        }
        stats.header = current?.bars.header ?? 0
        stats.footer = current?.bars.footer ?? 0
        return reachedLimit ? .full : status
    }

    /// 收尾，返回所有有效段。可重复调用。
    @discardableResult
    func finish() throws -> [CaptureSegment] {
        if !isFinished {
            isFinished = true
            candidate = nil
            if let track = current {
                current = nil
                try close(track)
            }
        }
        return segments
    }

    var progress: CaptureProgress {
        guard let current else { return CaptureProgress() }
        let done = segments.reduce(0) { $0 + $1.height }
        let rows = Double(done) + current.maxPosition + Double(current.height)
        return CaptureProgress(tenths: Int(rows / Double(current.height) * 10), isLost: lostFrames >= 3)
    }

    /// 已经写完的段（出错时用来保住前面的成果）。
    var completedSegments: [CaptureSegment] { segments }

    /// lostFrames：这条轨道已经连续失配几帧。
    private func match(_ track: Track, _ signature: FrameSignature, lostFrames: Int) -> Double? {
        let height = Double(track.height)
        let top = track.bars.isKnown ? max(track.bars.header, Int(height * 0.04)) : Int(height * unknownTop)
        let bottom = track.bars.isKnown ? max(track.bars.footer + 2, Int(height * 0.03)) : Int(height * unknownBottom)
        let predicted = track.lastPosition - track.keyPosition + track.velocity
        let last = Int((track.lastPosition - track.keyPosition).rounded())
        let reach = Int(height * maxStep) * (1 + lostFrames)
        return matcher.match(reference: track.key, current: signature,
                             predicted: Int(predicted.rounded()),
                             reachable: last - reach...last + reach, isLost: lostFrames > 0,
                             excludeTop: top, excludeBottom: bottom)?.offset
    }

    private func accept(_ track: Track, _ frame: NV12Frame, _ signature: FrameSignature,
                        offset: Double, time: TimeInterval, commits: Bool) throws {
        let position = track.keyPosition + offset
        if abs(position - track.moveAnchor) >= 4 {
            track.moveAnchor = position
            lastMovementTime = time
        }
        track.velocity = position - track.lastPosition
        track.lastPosition = position
        track.lastSignature = signature
        track.last.copy(frame)
        track.maxPosition = max(track.maxPosition, position)
        track.bars.add(reference: track.key, current: signature, offset: Int(offset.rounded()))

        if track.output == nil {
            if track.keyPosition == 0, abs(offset) < 0.25 {
                // 还没开始滚：首帧换成最新画面（系统浮层消失后的样子）。
                track.rebase(frame, signature, time: time)
                if track === current { stills.add(frame, signature, time: time) }
                return
            }
            if position < -2 {
                // 先往回滑到了更高处：起点上移。
                track.rebase(frame, signature, time: time)
                if track === current {
                    stills.pageMoved()
                    stills.add(frame, signature, time: time)
                }
                track.rebased = true
                return
            }
        }
        // 栏没认出来前推迟第一次写出；关键帧保持不动，内容不会丢。
        guard commits, track.output != nil || track.bars.isKnown else { return }
        let fresh = Int(position.rounded()) + track.seamEnd
            - (track.output == nil ? track.seamEnd : track.frontier)
        if Double(fresh) >= Double(track.visibleHeight) * commitFraction {
            try commit(track, frame, at: position)
            track.key = ReferenceSignature(signature)
            track.keyPosition = position
        }
    }

    private func handleLost(_ track: Track, _ frame: NV12Frame, _ signature: FrameSignature,
                            time: TimeInterval) throws {
        let previous = (candidate ?? track).lastSignature
        if signature.changedFraction(from: previous) > movingFraction { lastMovementTime = time }
        if lostSince == nil { lostSince = time }
        // 几乎没滚过：直接从新画面重新开始，没有内容可丢。
        if track.output == nil, track.maxPosition < Double(track.height) * 0.02 {
            current = Track(frame, signature, time: time)
            stills.add(frame, signature, time: time)
            candidate = nil
            lostSince = nil
            return
        }
        guard let next = candidate, next.width == frame.width, next.height == frame.height,
              let offset = match(next, signature, lostFrames: 0) else {
            candidate = Track(frame, signature, time: time)
            return
        }
        let anchor = next.moveAnchor
        try accept(next, frame, signature, offset: offset, time: time, commits: false)
        if next.moveAnchor != anchor { lostSince = time }
        if next.maxPosition > Double(next.visibleHeight) * switchFraction {
            let kept = segments.count
            current = next
            candidate = nil
            lostSince = nil
            try close(track)
            if segments.count > kept { lostAfterKept = true }
            // 栏没认出来就先不写，之后在 accept 里补。
            if next.bars.isKnown {
                try commit(next, frame, at: next.lastPosition)
                next.key = ReferenceSignature(signature)
                next.keyPosition = next.lastPosition
            }
        }
    }

    /// 把 frame 里 frontier 以下的可见行写出去。isLast 时一直写到底栏上沿。
    private func commit(_ track: Track, _ frame: NV12Frame, at position: Double, isLast: Bool = false) throws {
        let header = track.bars.header, end = track.seamEnd
        guard end > header else { return }
        let output: SegmentOutput
        if let existing = track.output {
            output = existing
        } else {
            guard let first = track.first else { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            segmentCounter += 1
            let url = directory.appendingPathComponent("segment-" + String(segmentCounter) + ".png")
            output = try SegmentOutput(url: url, width: frame.width,
                                       holdback: track.height / 4, maxRows: maxRows)
            track.output = output
            // 标题栏、标签栏只在开头留一次，和正文取自同一帧，所以一定接得上。
            // 状态栏默认不要；要的话也只给第一张。
            let isKept = keepsStatusBar && segments.isEmpty
            stats.top = isKept ? 0 : min(header, max(0, statusBarRows(track.width, track.height)))
            let (opening, isCovered) = stills.clean(first, time: track.firstTime)
            if opening !== first { stats.replacedTop = true }
            track.isTopCovered = isCovered
            // opening.frame 只是指针，写完才能放掉它背后的画面。
            try withExtendedLifetime(opening) { try output.append(opening.frame, rows: stats.top..<end) }
            stills.removeAll()
            track.frontier = end
            track.first = nil
        }
        func append(_ frame: NV12Frame, at position: Double, to end: Int) throws {
            let row = Int(position.rounded())
            let start = max(header, track.frontier - row)
            if end > start {
                try output.append(frame, rows: start..<end)
                track.frontier = row + end
            }
        }
        for held in track.held { try append(held.buffer.frame, at: held.position, to: end) }
        track.held = []
        try append(frame, at: position, to: isLast ? track.visibleEnd : end)
        if output.reachedLimit { reachedLimit = true }
    }

    private func close(_ track: Track) throws {
        let keep = track.maxPosition >= Double(track.height) * keepScreens
        if keep { try commit(track, track.last.frame, at: track.lastPosition, isLast: true) }
        guard let output = track.output else { return }
        track.output = nil
        guard keep else {
            output.discard()
            return
        }
        output.trimBlankTail(limit: track.frontier - (Int(track.lastPosition.rounded()) + track.visibleEnd))
        try output.finish()
        if track.isTopCovered { isTopCovered = true }
        segments.append(CaptureSegment(url: output.url, width: track.width, height: output.rows))
        if lostAfterKept { hasGap = true }
    }
}
