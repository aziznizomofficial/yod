import AppIntents
import SwiftUI
import WidgetKit

@main
struct YodWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        StudyWidget()
        StudyControl()
        NewNoteControl()
    }
}

struct StudyControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "StudyControl") {
            ControlWidgetButton(action: StudyIntent()) { Label("Study", systemImage: "rectangle.on.rectangle.angled") }
        }
        .displayName("Study")
        .description("Opens the next card.")
    }
}

struct NewNoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NewNoteControl") {
            ControlWidgetButton(action: NewNoteIntent()) { Label("New note", systemImage: "plus") }
        }
        .displayName("New note")
        .description("Opens an empty note.")
    }
}
