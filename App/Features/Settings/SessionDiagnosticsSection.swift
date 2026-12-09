import CWAClient
import SwiftUI

/// The words for the sign-in diagnostics, kept pure so they are unit-tested.
enum SessionDiagnosticsText {
    /// "2 this minute · 28 today"
    static func remaining(_ budget: LoginBudget) -> String {
        "\(budget.remainingThisMinute) this minute · \(budget.remainingToday) today"
    }

    /// "None in the last 24 hours" / "1 in the last 24 hours".
    static func renewals(_ budget: LoginBudget) -> String {
        budget.silentToday == 0 ? "None in the last 24 hours" : "\(budget.silentToday) in the last 24 hours"
    }

    /// The footer: what renewal means, and the server setting to look at when it happens often.
    static func explanation(_ budget: LoginBudget?) -> String {
        var text = "When the server ends the session (for example, after the network changes), Colophon signs in again "
            + "once by itself with the saved password. Anything it was reading is read again; a change you were saving "
            + "is not sent twice: it is checked against the server and you are told if it didn’t arrive. "
            + "Colophon stays below the server’s limit of 3 sign-ins a minute and 40 a day."
        if let budget, budget.silentReloginsAreFrequent {
            text += " The session has ended \(budget.silentToday) times today. If this keeps happening, an admin can set "
                + "Admin → Edit Basic Configuration → Security → Session protection to “Basic”, which keeps the "
                + "session when the device’s network changes."
        }
        return text
    }
}

/// Settings → Sign-In: the login budget and how often the session was renewed.
struct SessionDiagnosticsSection: View {
    @Environment(AppModel.self) private var app
    @State private var budget: LoginBudget?

    var body: some View {
        Section {
            if let budget {
                LabeledContent("Sign-ins left", value: SessionDiagnosticsText.remaining(budget))
                    .accessibilityIdentifier("settings.loginBudget")
                LabeledContent("Renewed automatically", value: SessionDiagnosticsText.renewals(budget))
                    .accessibilityIdentifier("settings.sessionRenewals")
                if let next = budget.nextAllowed {
                    LabeledContent("Next sign-in allowed", value: next.formatted(date: .omitted, time: .shortened))
                }
            }
        } header: {
            Text("Sign-In")
        } footer: {
            Text(SessionDiagnosticsText.explanation(budget))
        }
        .task(id: app.syncActivity) {
            budget = await app.session?.client.session.loginBudget()
        }
    }
}
