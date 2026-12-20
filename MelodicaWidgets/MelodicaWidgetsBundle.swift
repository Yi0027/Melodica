// MelodicaWidgetsBundle.swift
// Widget extension entry point bundling Home Screen widgets and the Now Playing Live Activity.

import WidgetKit
import SwiftUI

/// Main widget bundle registering Melodica's Home Screen widgets and Live Activity configuration.
@main
struct MelodicaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MelodicaWidgets()
        MelodicaWidgetsLiveActivity()
    }
}
