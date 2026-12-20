import WidgetKit
import SwiftUI

@main
struct SubVoiceWidgetBundle: WidgetBundle {
    var body: some Widget {
        SubVoiceLiveActivityWidget()
        if #available(iOS 18.0, *) {
            SubVoiceStartControlWidget()
            SubVoicePauseControlWidget()
            SubVoiceStopControlWidget()
        }
    }
}
