# Corrugation Flutter client

The new UI, for Android and the web so far; iOS, macOS, and Windows are planned. It browses,
searches, edits, and takes photos natively. **Settings** has your own settings and the progress of the
server's AI jobs. API keys and what only admins can change open the existing site: in a webview on
phones, as a page on the web.

From 1000 pixels wide, details show beside the list. Everything works from the keyboard, with the
existing site's keys: arrows and Enter to get around, `/` to search, and `?` or Ctrl/⌘+K for all the
rest and to jump to an item. A key is defined once, as a `Command` in `home_page.dart`.

With a mouse, drag an item onto another, or onto a name in the path above the list, to move it there.
Drop photos on an item or its details to add them, or elsewhere to start a new item with them.

On Android it also has **Find**, a camera view that names labelled boxes and rings the ones holding
the item you search for, however deeply nested. An item's **Find with camera** starts it there.

```bash
flutter run                  # on a connected phone
flutter test && flutter analyze
(cd android && ./gradlew :app:testDebugUnitTest)
flutter build apk --release  # signed with the debug key for now
```

First run asks for the server address. If the printed labels use another address (say the app talks
to the LAN IP), enter that one too: QR codes for any other site are ignored.

**Print labels**, in the menu, makes sheets of QR labels for new boxes or for what is in a container.
The server draws them (`backend/labels`), so the existing site's Labels page prints the same.

On Android, settings also take a Wi-Fi name and the server's address there, used only on that Wi-Fi
and while the server answers at it. Android ties reading the name to precise location permission.
The name is no proof of the network: with a plain-http address, one faking it could steal the
sign-in token.

## Web

The backend serves it at `/app/`, beside the existing site and sharing its sign-in. Build it after
the existing frontend, whose build empties `dist`:

```bash
flutter build web --release --base-href /app/ --no-web-resources-cdn
rm -rf ../dist/app && cp -R build/web ../dist/app
```

The Docker image includes it; keep `FLUTTER_VERSION` in the [Dockerfile](../Dockerfile) in step with the
Flutter you develop with. `flutter run -d chrome` can't reach a server, as the API
is same-origin only.

## How Find works

- Labels are QR links, `?l=<reference number>` or `?r=<record ID>`, as printed by `scripts/labels`.
- `label_tracker.dart` smooths QR positions between decodes. It is a 2D overlay, not world-anchored
  AR: a label must be readable by the camera to be marked.
- `LabelCamera.kt` decodes 12 MP frames with ZXing-C++. ML Kit was tried first: on a wall of about
  30 one-inch labels it read 3, ZXing 27.
- When looking for one item that has photos, dashed circles mark up to three places that look like it
  (`LookAlike.kt`). They are guesses: tried on 29 items in clear bags and on shelves, they included
  the right place for 20, and showed something for about half of those that weren't there. Containers are
  found by QR only, as they tend to look the same.
- What is small or far away barely shows in a look at the whole view, but usually as one of its best
  guesses, so Find looks closer at those, wherever they are, and at each quarter for more guesses.
  Colours that set the item apart suggest a place too, as the model all but ignores colour.
  When that only just misses, it focuses there and looks closer still. A lantern about 1/14 as wide
  as the view, put in 27 places on a Christmas tree, was found in all of them within ten looks; by
  looks at the whole view alone, in none.
- That runs DINOv2 (Apache 2.0) on the phone, 0.3 to 0.8 s a look on a Pixel 10 Pro. The build
  downloads the model, checked by hash.
- What is out of focus is hard to recognise, and the camera prefers what is behind something small.
  Tap to focus on something for 10 seconds, and have Find look there.
- Hold on something to see the items that look like it: a snapshot of what is around the finger goes
  to the server's search by photo. Zoom in on small things first, so that they fill it.
- To work from further away, pinch to zoom or print bigger QR codes.

## Sign-in

Sign-in opens in the phone's default browser, so passkeys work. The provider (Authentik) must allow
this redirect URI on the Corrugation client, alongside the site's own:

    space.notmy.corrugation:/callback

Without it, use "Sign in without the browser", where passkeys don't work. On the web, sign-in is the
existing site's own.

## Notes

- Links work as on the site: `?r=`, `?l=`, `?i=`, plus `?q=` for a search and `?like=<ID>` for
  similar items. `place.dart` reads the first three. `?photo=` only works until the page reloads.
- Saving uploads photos first and deletes removed ones last, so a failure part-way loses nothing and
  can be retried.
- `platform_io.dart` and `platform_web.dart` hold everything that differs in a browser.
- `permission_handler` stays on 12.x: 13 needs Android SDK 37.
- On plain-http servers the site's own camera and OIDC login don't work (browser secure-context
  rules); Find does.
