import Foundation
import ActivityKit

@MainActor
public final class SubVoiceLiveActivityManager {
    public static let shared = SubVoiceLiveActivityManager()

    private var currentActivity: Activity<SubVoiceActivityAttributes>?

    private init() {
        currentActivity = Activity<SubVoiceActivityAttributes>.activities.first
    }

    public func startOrUpdate(state: SubVoiceActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if let existing = currentActivity ?? Activity<SubVoiceActivityAttributes>.activities.first {
            currentActivity = existing
            let content = ActivityContent(state: state, staleDate: nil)
            Task {
                await existing.update(content)
            }
            return
        }

        let attributes = SubVoiceActivityAttributes()
        let content = ActivityContent(state: state, staleDate: nil)
        do {
            currentActivity = try Activity<SubVoiceActivityAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
        } catch {
            // Non-fatal: Live Activities may be disabled in Settings or unsupported
        }
    }

    public func update(state: SubVoiceActivityAttributes.ContentState) {
        guard let existing = currentActivity ?? Activity<SubVoiceActivityAttributes>.activities.first else {
            return
        }
        currentActivity = existing
        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            await existing.update(content)
        }
    }

    public func end(finalState: SubVoiceActivityAttributes.ContentState? = nil) {
        let activities = Activity<SubVoiceActivityAttributes>.activities
        guard !activities.isEmpty else {
            currentActivity = nil
            return
        }
        let content = finalState.map { ActivityContent(state: $0, staleDate: nil) }
        for activity in activities {
            Task {
                await activity.end(content, dismissalPolicy: .immediate)
            }
        }
        currentActivity = nil
    }
}
