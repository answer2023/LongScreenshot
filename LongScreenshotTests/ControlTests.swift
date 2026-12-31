import Testing
@testable import LongScreenshot

private func policy(needsForeground: Bool = false, recorded: String = "27.0", current: String = "27.0") -> ControlPolicy {
    ControlPolicy(needsForeground: needsForeground, recordedOSVersion: recorded, currentOSVersion: current)
}

private let background = ControlPolicy.Environment()

struct ControlPolicyTests {
    @Test func firstTapPresentsInBackground() {
        var p = policy()
        #expect(p.tap(.idle, background) == .present(.background))
    }

    @Test func pickerStartFailureFallsBackAndIsRemembered() {
        var p = policy()
        p.presented(.background)
        let retry = p.pickerFailed()
        #expect(retry)
        #expect(p.needsForeground)
        #expect(p.tap(.idle, background) == .present(.foreground))
    }

    @Test func foregroundFailureDoesNotRetry() {
        var p = policy()
        p.presented(.foreground)
        let retry = p.pickerFailed()
        #expect(!retry)
        #expect(!p.needsForeground)
    }

    @Test func secondTapWithoutAnyCallbackFallsBack() {
        var p = policy()
        p.presented(.background)
        #expect(p.tap(.choosing, background) == .abandonAndPresentInForeground)
        #expect(p.needsForeground)
        #expect(p.pending == nil)
    }

    @Test func secondTapOnAForegroundPickerRecordsNothing() {
        var p = policy()
        p.presented(.foreground)
        #expect(p.tap(.choosing, background) == .abandonAndPresentInForeground)
        #expect(!p.needsForeground)
    }

    @Test func tapWhileStillPreparingIsIgnored() {
        var p = policy()
        #expect(p.tap(.choosing, background) == .ignore)
    }

    @Test func cancellationIsNotAFailure() {
        var p = policy()
        p.presented(.background)
        p.resolved()
        #expect(!p.needsForeground)
        #expect(p.tap(.idle, background) == .present(.background))
    }

    @Test func systemUpdateForgetsTheRecord() {
        #expect(policy(needsForeground: true).needsForeground)
        let updated = policy(needsForeground: true, recorded: "27.0", current: "27.1")
        #expect(!updated.needsForeground)
        #expect(updated.osVersion == "27.1")
    }

    @Test func tapWhileCapturingStops() {
        var p = policy(needsForeground: true)
        #expect(p.tap(.capturing, .init(needsPermission: true, hasSavedFilter: true)) == .stopAndSave)
    }

    @Test func tapWhileBusyDoesNothing() {
        var p = policy()
        #expect(p.tap(.busy, background) == .ignore)
    }

    @Test func missingPermissionComesToForeground() {
        var p = policy()
        #expect(p.tap(.idle, .init(needsPermission: true, hasSavedFilter: true)) == .requestPermissionsInForeground)
    }

    @Test func savedFilterIsTriedFirstThenFallsBackToThePicker() {
        var p = policy()
        let environment = ControlPolicy.Environment(hasSavedFilter: true)
        #expect(p.tap(.idle, environment) == .reuseFilter)
        #expect(p.presentation(environment) == .background)
        #expect(!p.needsForeground)
        #expect(policy(needsForeground: true).presentation(environment) == .foreground)
    }

    @Test func withoutForegroundPermissionStaysInBackground() {
        var p = policy(needsForeground: true)
        #expect(p.tap(.idle, .init(canContinueInForeground: false)) == .present(.background))
    }
}
