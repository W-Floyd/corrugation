# Corrugation Flutter client

The new UI, for Android and the web, beside the existing site. API keys and what only admins can
change still open that site.

## Build

```bash
flutter run                  # on a connected phone
flutter test && flutter analyze
(cd android && ./gradlew :app:testDebugUnitTest)
flutter build apk --release  # signed with the debug key for now
```

The backend serves the web build at `/app/`, sharing the existing site's sign-in. Build it after the
existing frontend, whose build empties `dist`:

```bash
flutter build web --release --base-href /app/ --no-web-resources-cdn
rm -rf ../dist/app && cp -R build/web ../dist/app
```

- After adding a plugin, `rm -rf .dart_tool/flutter_build` first, or the web build may leave it out
  without a word.
- The Docker image includes the web build. Keep `FLUTTER_VERSION` in the [Dockerfile](../Dockerfile)
  the same as the Flutter you develop with.
- `flutter run -d chrome` can't reach a server, as the API is same-origin only.

## Use

- **Server address** (Android): asked for on first run. If the printed labels use another address,
  enter that too: QR codes for any other site are ignored.
- **Home Wi-Fi** (Android): settings take a Wi-Fi name and the server's address there, used only on
  that Wi-Fi and while the server answers. Android needs precise location permission to read the
  name. The name is no proof of the network: with a plain-http address, one faking it could steal
  the sign-in token.
- **Find** (Android): a camera view that names labelled boxes and rings the ones holding the item you
  search for, however deeply nested.
  - Tap to focus there for 10 seconds, and have Find look there.
  - Hold on something to search for items that look like it. Zoom in on small things first.
  - To read labels from further away, pinch to zoom or print bigger QR codes.
- **Find in browsers** (experimental, over https): turn it on in settings, per device. It reads labels
  and searches for what you hold on, but doesn't point out look-alikes. The line at the bottom shows
  what the camera gives and how fast it is read.
- **Scan label**, wherever Find is offered: tap a label in view to move an item to that box, from the
  Move page, or to give an item the number of a label just stuck on it, from its form.
- **Print labels**: QR labels for new boxes, or for what is in a container. The server draws them
  (`backend/labels`), so the existing site prints the same.
- **Webcam** (desktop browsers, over https): takes photos wherever a phone would use its camera. Rotate
  them before use.
- **Keyboard**: arrows and Enter to get around, `/` to search, `?` or Ctrl/⌘+K for the rest.
- **Mouse**: drag an item onto another, or onto a name in the path above the list, to move it there.
  Drop photos on an item to add them, or elsewhere to start a new item.

## Sign-in

On Android, sign-in opens in the default browser, so passkeys work. The provider (Authentik) must
allow this redirect URI on the Corrugation client, alongside the site's own:

    space.notmy.corrugation:/callback

Without it, use "Sign in without the browser", where passkeys don't work.

## How Find works

- Labels are QR links, `?l=<reference number>` or `?r=<record ID>`. `LabelCamera.kt` decodes 12 MP
  frames with ZXing-C++: on a wall of about 30 one-inch labels it read 27, ML Kit 3.
- `label_tracker.dart` smooths positions between decodes. It is a 2D overlay, not world-anchored AR:
  a label must be readable by the camera to be marked.
- For an item with photos, dashed circles mark up to three places that look like it
  (`LookAlike.kt`). They are guesses: of 29 items in clear bags and on shelves, they included the
  right place for 20, and showed something for about half of those that weren't there. Containers are
  found by QR only, as they tend to look the same.
- Small or far items barely show in a look at the whole view, so Find looks closer at its best
  guesses, at each quarter, and where colours match, as the model all but ignores colour. After a
  near miss it focuses there and looks closer still. A lantern 1/14 as wide as the view was found in
  all 27 places tried within ten looks; by looking at the whole view alone, in none.
- In browsers `label_camera_web.dart` stands in for `LabelCamera.kt`, with `web/label_reader.js`
  decoding in workers. `web/zxing/` is [zxing-wasm](https://github.com/Sec-ant/zxing-wasm) 3.1.9:
  `dist/iife/reader/index.js` as `reader.js`, and `dist/reader/zxing_reader.wasm`.
- The model is DINOv2 (Apache 2.0), run on the phone at 0.3 to 0.8 s a look on a Pixel 10 Pro. The
  build downloads it and checks its hash.

## Notes

- Links work as on the site: `?r=`, `?l=`, `?i=`, plus `?q=` for a search and `?like=<ID>` for
  similar items. `?photo=` only works until the page reloads.
- Saving uploads photos first and deletes removed ones last, so a failure part-way loses nothing and
  can be retried.
- A key is defined once, as a `Command` in `home_page.dart`. `platform_io.dart` and
  `platform_web.dart` hold everything that differs in a browser.
- `permission_handler` stays on 12.x, as 13 needs Android SDK 37; `desktop_drop` on 0.8.x, as 0.9
  needs a newer Flutter.
- On plain-http servers the site's own camera and OIDC login don't work (browser secure-context
  rules); Find does on Android.
