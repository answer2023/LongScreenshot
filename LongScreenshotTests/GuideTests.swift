import Testing
@testable import LongScreenshot

@MainActor
struct ControlInstallCheckerTests {
    private struct Failure: Error {}

    @Test func unsupportedNeverQueries() async {
        let checker = ControlInstallChecker(isSupported: false) {
            Issue.record("不该查询")
            return []
        }
        await checker.refresh()
        #expect(checker.state == .unsupported)
    }

    @Test(arguments: [
        ([ControlInstallChecker.kind], ControlInstallChecker.State.added),
        (["other", ControlInstallChecker.kind], .added),
        (["other"], .missing),
        ([], .missing),
    ])
    func stateFollowsInstalledKinds(kinds: [String], expected: ControlInstallChecker.State) async {
        let checker = ControlInstallChecker(isSupported: true) { kinds }
        #expect(checker.state == .unknown)
        await checker.refresh()
        #expect(checker.state == expected)
    }

    @Test func failureIsUnknown() async {
        let checker = ControlInstallChecker(isSupported: true) { throw Failure() }
        await checker.refresh()
        #expect(checker.state == .unknown)
    }
}

@MainActor
struct GuideFlowTests {
    @Test func autoAdvancesOnlyOnce() {
        var flow = GuideFlow()
        flow.controlAdded()
        #expect(flow.page == 1)
        flow.page = 0
        flow.controlAdded()
        #expect(flow.page == 0)
    }

    @Test func doesNotAdvanceFromLaterPages() {
        var flow = GuideFlow(page: 2)
        flow.controlAdded()
        #expect(flow.page == 2)
        #expect(flow.isLast)
        flow.next()
        #expect(flow.page == 2)
    }

    @Test func autoPresentsOnlyOnFirstIdleLaunch() {
        #expect(GuideFlow.shouldAutoPresent(seen: false, isAvailable: true, isIdle: true))
        #expect(!GuideFlow.shouldAutoPresent(seen: true, isAvailable: true, isIdle: true))
        #expect(!GuideFlow.shouldAutoPresent(seen: false, isAvailable: false, isIdle: true))
        #expect(!GuideFlow.shouldAutoPresent(seen: false, isAvailable: true, isIdle: false))
    }

    /// 首页动画借用引导的分镜，两边改动后不能对不上。
    @Test func heroBeatsPointAtRealFramesInOrder() {
        for beat in ControlHero.beats {
            #expect(GuideScene(index: beat.scene, idle: 2).frames.indices.contains(beat.frame))
        }
        let steps = ControlHero.beats.map(\.step)
        #expect(steps == steps.sorted())
        #expect(Set(steps) == Set(ControlHero.steps(idle: 2).indices))
    }

    @Test func videoHeroCoversEveryStepInOrder() {
        let steps = VideoImportSection.beats.map(\.step)
        #expect(steps == steps.sorted())
        #expect(Set(steps) == Set(VideoImportSection.steps.indices))
    }

    /// 不自动停时，任何地方都不能再说停住几秒会保存。
    @Test func manualStopNeverPromisesAutoSave() {
        let never = ScrollCaptureController.neverStops
        let scene = GuideScene(index: 2, idle: never)
        #expect(scene.stopsManually)
        for text in [scene.title, scene.detail, scene.spoken] + ControlHero.steps(idle: never) {
            #expect(!text.contains("停住"))
            #expect(!text.contains("0 秒"))
        }
        #expect(!GuideScene(index: 2, idle: 2).stopsManually)
    }

    @Test(arguments: [(nil, 2), (0, 0), (3, 3), (5, 5), (7, 2), (-1, 2)] as [(Int?, Int)])
    func savedIdleFallsBackToDefault(saved: Int?, expected: Int) {
        #expect(ScrollCaptureController.idle(saved: saved) == expected)
    }

    @Test func everySceneHasStillFramesAndSpokenText() {
        for index in Array(0..<GuideFlow.pageCount) + [GuideScene.switchApp] {
            let scene = GuideScene(index: index, idle: 5)
            #expect(scene.frames.contains { $0.isKey })
            for frame in scene.frames { #expect(scene.spoken.contains(frame.caption)) }
        }
    }
}
