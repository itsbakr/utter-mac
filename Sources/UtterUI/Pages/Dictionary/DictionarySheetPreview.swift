import SwiftUI
import UtterCore

/// The Dictionary's sheets on their own, for renders: a sheet cannot be drawn into an image while presented.
public enum DictionarySheetPreview {
    /// The add and edit sheet with `draft` filled in.
    @MainActor
    public static func editor(draft: DictionaryWordDraft, entries: [DictionaryEntry], now: Date) -> some View {
        DictionaryWordSheet(draft: draft, entries: entries, now: now, onSave: { _ in nil }, onDelete: draft.isNew ? nil : { _ in })
    }

    /// The import review sheet.
    @MainActor
    public static func importReview(_ review: DictionaryImportReview) -> some View {
        DictionaryImportSheet(review: review) { _, _ in }
    }
}
