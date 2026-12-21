import Foundation
import Testing
@testable import UtterCore

@Test func oldSettingsBlobKeepsDefaultsForMissingKeys() {
    let old = Data(#"{"triggerSide":"left","minHoldMs":250,"limits":{"chatTokensPerDay":123}}"#.utf8)
    let settings = Settings.decode(old)
    #expect(settings.triggerSide == .left)
    #expect(settings.minHoldMs == 250)
    #expect(settings.limits.chatTokensPerDay == 123)
    #expect(settings.limits.chatTokensPerMinute == 8_000)
    #expect(settings.pressEnterEnabled)
    #expect(settings.pasteLastChord == .pasteLastDefault)
    #expect(Settings.decode(Data("garbage".utf8)) == Settings())
    #expect(Settings.decode(Settings().encoded()) == Settings())
}

@Test func oneBadStoredFieldKeepsTheOthers() {
    let settings = Settings.decode(Data(#"{"minHoldMs":"x","triggerSide":"left","whisperModel":"renamed"}"#.utf8))
    #expect(settings.triggerSide == .left)
    #expect(settings.minHoldMs == 200)
    #expect(settings.whisperModel == .turbo)
}

@Test func legacyFreePlanFieldsMigrateOnceAndKeepCustomBudgets() {
    let old = Data("""
        {"limits":{"whisperRequestsPerMinute":20,"whisperRequestsPerDay":2000,
          "whisperAudioSecondsPerHour":7200,"whisperAudioSecondsPerDay":28800,
          "chatRequestsPerMinute":30,"chatRequestsPerDay":1000,"leanBelowRequests":100},
         "notetaker":{"transcriptMode":"afterMeeting"}}
        """.utf8)
    let migrated = Settings.decode(old)
    #expect(migrated.limits == .freePlan)
    #expect(migrated.notetaker.preferOnDevice && migrated.notetaker.transcriptMode == .afterMeeting)

    var custom = Settings.decode(Data(#"{"limits":{"chatRequestsPerDay":345,"leanBelowRequests":100}}"#.utf8))
    #expect(custom.limits.chatRequestsPerDay == 345 && custom.limits.leanBelowRequests == 10)
    custom.limits.whisperRequestsPerDay = 2_000
    custom.limits.chatRequestsPerMinute = 30
    custom.limits.leanBelowRequests = 100
    custom.notetaker.preferOnDevice = false
    #expect(Settings.decode(custom.encoded()) == custom)
}

@Test func gestureConfigClampsMinimumHold() {
    var settings = Settings()
    settings.minHoldMs = 50
    #expect(settings.gestureConfig.minHold == 0.15)
    settings.minHoldMs = 900
    #expect(settings.gestureConfig.minHold == 0.3)
    settings.pasteLastEnabled = false
    #expect(settings.gestureConfig.pasteLast == nil)
}

@Test func everyLLMStyleHasAPromptFile() {
    for style in AppStyle.allCases {
        #expect((style.promptFile == nil) == (style == .raw))
    }
}
