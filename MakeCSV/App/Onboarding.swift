import MaclovingOnboarding
import SwiftUI

@OnboardingBuilder
func onboardingPages() -> [OnboardingPage] {
    OnboardingPage.welcome(
        title: "Welcome to MakeCSV",
        message: "MakeCSV reads tables, forms, lists and receipts in your screenshots and saves them as CSV or Excel files.",
        items: [
            OnboardingItem(symbol: "lock.shield", title: "Stays on this Mac", detail: "Recognition runs on Apple silicon. Nothing is uploaded."),
            OnboardingItem(symbol: "square.stack.3d.up", title: "Hundreds at once", detail: "Drop a folder of screenshots; similar ones merge into one file."),
        ]
    )
    OnboardingPage.features(
        title: "Check before you save",
        symbol: OnboardingSymbol("checklist"),
        items: [
            OnboardingItem(symbol: "list.bullet.rectangle", title: "Choose the columns", detail: "Keep, rename or drop each field. MakeCSV remembers your choice."),
            OnboardingItem(symbol: "exclamationmark.triangle", title: "Uncertain cells are marked", detail: "Each one shows the matching part of the screenshot."),
            OnboardingItem(symbol: "ellipsis.rectangle", title: "Cut-off values are marked", detail: "Text that ends in “…” on screen is filled in from another screenshot when one shows it."),
        ]
    )
    OnboardingPage.done(
        title: "Ready",
        message: "Drop screenshots on the window, or use Combine and Split for CSV files you already have.",
        finishTitle: "Start"
    )
}
