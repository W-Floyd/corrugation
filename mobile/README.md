# Corrugation mobile client

Flutter app (Android for now): the Corrugation site in a webview, plus **Find**, a camera view that
names labelled boxes and rings the ones holding the item you search for, however deeply nested.

```bash
flutter run                  # on a connected phone
flutter test && flutter analyze
flutter build apk --release  # signed with the debug key for now
```

First run asks for the server address. If the printed labels use another address (say the app talks
to the LAN IP), enter that one too: QR codes for any other site are ignored.

## How Find works

- Labels are QR links, `?l=<reference number>` or `?r=<record ID>`, as printed by `scripts/labels`.
- `label_tracker.dart` smooths QR positions between decodes. It is a 2D overlay, not world-anchored
  AR: a label must be readable by the camera to be marked.
- `LabelCamera.kt` decodes 12 MP frames with ZXing-C++. ML Kit was tried first: on a wall of about
  30 one-inch labels it read 3, ZXing 27.
- To work from further away, pinch to zoom or print bigger QR codes.
- It borrows the site's login token from the webview, so sign in there first.

## Sign-in

Sign-in opens in the phone's default browser, so passkeys work. The provider (Authentik) must allow
this redirect URI on the Corrugation client, alongside the site's own:

    space.notmy.corrugation:/callback

Without it, use "Sign in here" to log in inside the app, where passkeys don't work.

## Notes

- `permission_handler` stays on 12.x: 13 needs Android SDK 37.
- On plain-http servers the site's own camera and OIDC login don't work (browser secure-context
  rules); Find does.
