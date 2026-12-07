# Antwort an App Review (Guideline 2.1, Dezember 2026)

Den Text zwischen den Linien kopieren und in App Store Connect einfügen unter
**Version 1.0 → App-Prüfungsinformationen → Notizen**. Apple erlaubt dort höchstens 4000 Zeichen.
Das Video kommt im selben Abschnitt unter **Anhang**.

Vor dem Einfügen prüfen:

- Punkt 6 stimmt nur, wenn im Katalog **keine importierten Daten und Fotos aus der Quelle** mehr stehen. Sonst nicht einreichen.
- Punkt 5: Den Satz zu China nur stehen lassen, wenn China unter „Preise und Verfügbarkeit“ wirklich abgewählt ist.

---

Thank you for the review. Below is the requested information. A screen recording made on an iPhone running iOS 27 is attached in the App Review attachment field.

1. SCREEN RECORDING
The attached recording starts with launching the app and shows the typical flow: first-launch introduction, scanning a wine label with the camera, saving the bottle, the cellar list, the wine detail page, placing the bottle in the rack, the wine advisor (food pairing), and Settings.
The app has no account registration, no login and no paid content (no In-App Purchases, no subscriptions). There is no user-to-user content: users cannot post, comment, message or see other users' profiles. See point 4 for the optional catalog suggestions.

2. PURPOSE AND AUDIENCE
Wyychaellerli is a private wine cellar manager for adults (18+) who keep wine at home. It solves a simple problem: people forget which bottles they own, where they are stored and which one fits tonight's dinner. Users photograph a label, the app fills in name, producer, vintage, grapes and region, and keeps track of stock and shelf position. The wine advisor suggests up to three bottles from the user's own cellar for a dish. A household can share one cellar through iCloud sharing.

3. HOW TO USE THE MAIN FEATURES
No login or demo account is needed. The app uses the iCloud account already signed in on the device.
- Add a wine: tap the scan button in the tab bar, take a photo of the front label of any wine bottle (a photo from the library also works), check the fields, tap Save. Without a bottle at hand, use "Add wine" and type a name manually.
- Stock: swipe right on a wine in the list to drink one bottle.
- Rack: open the Rack tab, tap a free slot to place a bottle.
- Wine advisor: open the Advisor tab, type a dish (e.g. "Raclette" or "roast lamb"), tap the button.
- Sharing: in Settings, invite a second person to the cellar (needs a second Apple Account).
- Party mode: toolbar button in the cellar, guests vote for a bottle.
No sample files are required.

4. EXTERNAL SERVICES
- Apple iCloud / CloudKit: private database for the user's cellar and iCloud sharing.
- CloudKit public database: a read-only wine catalog used to suggest details after a scan. Contributing is optional and off by default (Settings, "Suggest new wines"). Suggestions are reviewed by the developer before they appear in the catalog and are shown without any user name.
- Apple Vision (on device): text recognition on labels.
- Apple Foundation Models: on-device model first, then Apple Private Cloud Compute.
- Optional: OpenAI, Google Gemini or Anthropic, only if the user enters their own API key in Settings. No keys are bundled with the app; without a key the app works fully with Apple's models or a rule-based fallback.
- Apple MapKit: map of the wine's region on the detail page.
- Open Food Facts (open database, ODbL): if the catalog doesn't know a scanned barcode, only the barcode number is sent to its public API to suggest a product name. Can be switched off in Settings; source and license are shown there.
- Siri / App Intents: ask the advisor by voice.
No analytics, no advertising, no tracking, no payment processors, no third-party login.

5. REGIONAL DIFFERENCES
The app works the same in all regions where it is offered. The only difference: Apple Intelligence features depend on device, language and region availability. Where they are not available, the app falls back to the user's own API key or to rule-based label recognition, so all features remain usable. The app is not offered in mainland China.

6. REGULATED INDUSTRY / THIRD-PARTY MATERIAL
The app does not sell alcohol, does not link to shops and has no payment features. It is rated 18+ because it deals with wine. The catalog contains only factual wine data (name, producer, vintage, grapes, region) and bottle photos taken by the developer or by users who chose to contribute. No protected third-party material is included.

---
