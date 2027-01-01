# App Store privacy label: answers and reasoning (draft for the owner)

> **Draft**, 2026-12-10 (release plan item 1.11); point 2 re-checked 2026-12-11 (provider cover previews off by default, the reader kept off the network). The answer is unchanged. The facts are in the appendix of `docs/store/PRIVACY_POLICY.md`. The owner answers the questionnaire in App Store Connect (App Privacy); this file says what to answer and why.

## Recommended answer

**"Do you or your third-party partners collect data from this app?" → No. Label: "Data Not Collected".**

## Apple's definition, and why it gives "No"

Source: Apple, *App privacy details on the App Store*, <https://developer.apple.com/app-store/app-privacy-details/> (read 2026-12-10; the page shows no last-updated date).

- "'Collect' refers to transmitting data off the device in a way that allows you and/or your third-party partners to access it for a period longer than what is necessary to service the transmitted request in real time."
- "Data that is processed only on device is not 'collected' and does not need to be disclosed in your answers."
- Data sent on a request and "not retained", or "sent to your servers then immediately discarded after servicing the request", need not be disclosed.

Applied to Colophon:

1. **The user's own server is not "you" or a "third-party partner".** All library traffic goes to the address of the Calibre-Web-Automated, Calibre-Web-NextGen or Calibre-Web server the user typed, run by the user or someone they chose. The developer has no access to it and no agreement with whoever runs it. Apple's page does **not** address a server the user operates; this reading follows from the definition ("allows you and/or your third-party partners to access it") and is the same one `docs/DISTRIBUTION.md` used for the privacy manifests. **[OWNER: confirm you are comfortable with this reading.]** If Apple asks, the one-line explanation is: "The app is a client for a server the user hosts; it sends data only to the address the user enters and has no backend of its own."
2. **Third-party image hosts** (cover previews from metadata-provider results; a cover URL the user types): by default the app requests such an image only when the user taps Load Preview on it (or types an address and loads it); only with Settings → Privacy → Load Cover Previews from Providers turned on do previews load by themselves. The request is an ordinary image request (IP address, image URL, no cookies or credentials) to a host named in the result. The developer has no partnership with those hosts, receives nothing, and the request is only to fetch the image. This is not collection by the developer or a partner. (It is disclosed in the privacy policy anyway, because it reveals to that host which book was looked up.) Links tapped inside a book open in Safari or Mail, like any link the user follows; the reader itself loads nothing from the web.
3. **On-device processing** (Auto-Tag with Apple's on-device model, Spotlight, the widget, barcode scanning, the camera) is "processed only on device".
4. **No SDKs that collect.** No analytics, advertising, attribution or crash-reporting code; every linked package checked (policy appendix). MetricKit reports stay on the device.
5. **Diagnostics the user exports.** The export is a file the user reviews and shares with whomever they choose (for example by e-mail to support). The app transmits nothing itself. Apple's page does not address user-initiated diagnostics exports. If the owner keeps diagnostics files received by e-mail, see "If support starts keeping diagnostics" below.

## Data types, one by one

For each category on Apple's list, why it is not collected:

| Apple category (types) | In the app? | Collected? |
|---|---|---|
| Contact Info (name, e-mail, phone, address, other) | The server's user name; the e-reader e-mail address lives on the server | No: stored in the Keychain on the device and sent only to the user's server |
| Health & Fitness | No | No |
| Financial Info | No | No |
| Location (precise, coarse) | No location APIs | No |
| Sensitive Info | No | No |
| Contacts | No | No |
| User Content: Photos or Videos | Cover photos (camera or Photos picker) | No: uploaded to the user's server only |
| User Content: Other User Content | Book metadata edits, uploaded books, wishlist notes | No: user's server or the device only |
| User Content: Emails or Text Messages, Audio, Gameplay, Customer Support | No (support happens outside the app) | No |
| Browsing History | No | No |
| Search History ("Information about searches performed in the app") | Library search (local), metadata searches (sent to the user's server) | No: device and user's server only |
| Identifiers: User ID | The account's user name and Kobo token | No: Keychain, user's server only |
| Identifiers: Device ID | No identifierForVendor or advertising identifier is read | No |
| Purchases | No | No |
| Usage Data (product interaction, advertising data, other) | No analytics | No |
| Diagnostics: Crash Data, Performance Data, Other Diagnostic Data | MetricKit reports and logs, on the device | No: nothing is transmitted unless the user exports and shares the file themselves |
| Surroundings, Body | No | No |
| Other Data | No | No |

Tracking: **No.** No data is linked with third-party data for advertising or shared with data brokers; `NSPrivacyTracking` is false and no tracking domains are declared.

## If support starts keeping diagnostics

Apple's optional-disclosure rule (same page) lets data go undisclosed only when **all** of: not used for tracking; not used for advertising, marketing or "Other Purposes"; collected "only in infrequent cases that are not part of your app's primary functionality, and which are optional for the user"; and provided by the user in the app's interface with the user's name or account name "prominently displayed in the submission form" and the user affirmatively choosing to provide it each time. A diagnostics file shared by e-mail fails the last condition as written (the app's sheet shows no name), so this exemption does not clearly apply. As long as the app itself sends nothing, no disclosure is needed. **If a future version sends diagnostics to a server of the developer's (or the owner treats support e-mail as part of the app), declare "Crash Data" and "Other Diagnostic Data" as collected, not linked to the user, used for App Functionality.**

## What would change the answer

- A server, analytics, crash reporter, remote config or feature flags run by the developer.
- Fetching metadata or covers through a developer-run proxy (release plan item 2.2 considers Open Library and Google Books from the phone: direct calls from the device would not be collection by the developer; a proxy run by the developer would be).
- Any SDK whose privacy manifest declares collected data types. Re-check each dependency update (`docs/DISTRIBUTION.md` → Privacy manifests).

## Not confirmed

- Apple does not state how a server operated by the user is treated. The answer above follows the definition's wording, not an explicit example.
- The age of the Apple page could not be established (no date shown).
