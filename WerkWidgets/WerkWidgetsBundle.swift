import WidgetKit
import SwiftUI

/// Widget extension entry point. Currently hosts only the rest-timer Live Activity.
@main
struct WerkWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RestLiveActivity()
    }
}
