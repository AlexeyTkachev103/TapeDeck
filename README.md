# TapeDeck

TapeDeck is a minimalist player for your own audio files. Both apps organize tapes, show recently played tracks, and track listening time from completed sessions.

| App | Runs on | Stores your library and listening history |
| --- | --- | --- |
| [Web](#web) ([`apps/web/`](apps/web/)) | Dart (Shelf) and Flutter Web | On your server |
| [iOS](#ios) ([`apps/ios/`](apps/ios/)) | Flutter and Xcode | On your iPhone |

The apps run independently and do not sync. Both ship with two short, synthesized examples in [`tapes/examples/`](tapes/examples/): **Soft Chimes** and **Pulse Loop**. They appear in the web library and can be added on iOS with **Try sample tapes**.

Install [Flutter](https://docs.flutter.dev/get-started/install) to build either app. CI uses Flutter 3.44.8 with Dart 3.12.2. Run the commands below from the repository root unless noted otherwise.

## Web

### Run locally

The web app is single-user. From the repository root, build the Flutter client and fetch the Dart server dependencies:

```sh
cd apps/web/client
flutter pub get --enforce-lockfile
flutter build web --no-web-resources-cdn --no-pub
cd ..
dart pub get --enforce-lockfile
```

Now in `apps/web/`, create a login on first setup. Enter and confirm your password at the hidden prompts.

```sh
dart run bin/server.dart --set-login your-username
```

Start the server and open <http://localhost:8777> to sign in:

```sh
dart run bin/server.dart
```

The Dart server serves the API and the Flutter build in `apps/web/client/build/web/`. Rebuild the client after editing Flutter code. Set `PORT` to use a different port, and use `--lan` only on a trusted network.

### Manage tapes and quotes

- **Settings → Your media:** Use **Add audio files** for one or more files, or **Add folder** to import audio from a folder and its subfolders. Choose one **Tape theme** for the batch or leave it blank to group the tapes under **Other**. Folder imports preserve the directory structure; tape titles default to the full filename without its extension.
- Uploads copy the files to the server and leave the originals untouched. Each file can be up to 512 MiB. Imports skip unsupported files and never overwrite existing paths. MP3, M4A, and WAV offer the broadest playback support.
- The trash button permanently deletes personal audio from the server's media folder without confirmation. For bundled examples, it removes them from the web library and Recents without deleting the shared sample files.
- **Settings → Listening total:** Edit your accumulated listening time.
- **Settings → Completion quotes:** Edit quotes individually or use **Import JSON** and **Export JSON**. Import a JSON array such as `[{"text":"A quote","author":"Optional name"}]`. Click **Save quotes** to apply changes (up to 2 MiB of saved JSON). Save an empty list to turn off completion quotes.

### Storage and hosting

By default, tapes are stored in `apps/web/media/`. You can also place files there manually, optionally under `<category>/<creator>/`. The server stores login credentials, listening history, quotes, and preferences in `apps/web/data/`. Both directories are ignored by Git.

Set `TAPEDECK_MEDIA_DIR` and `TAPEDECK_DATA_DIR` to store runtime files outside the checkout. Use the same data directory when setting the login and starting the server. After changing the login, restart the server to invalidate existing sessions.

For remote access, run one server instance as an unprivileged user, keep it bound to loopback, and put it behind an HTTPS reverse proxy. Keep the data directory private. Enable `TAPEDECK_TRUST_PROXY=1` only when a trusted local proxy sets the forwarded IP and scheme headers. For example, with Caddy:

```caddyfile
tapedeck.example.com {
    reverse_proxy 127.0.0.1:8777
}
```

### Web API

Authenticate with the browser session cookie or HTTP Basic auth over HTTPS. The API allows cross-origin clients to send Basic auth.

| Route | Method | Behavior |
| --- | --- | --- |
| `/api/login` | POST | Set the session cookie with `{ "user": "…", "password": "…" }` |
| `/api/logout` | POST | Clear the session cookie |
| `/api/state` | GET / POST | Read or partially update `totalSeconds` and `recents` |
| `/api/credit` | POST | Add `{ "seconds": N }` to the total; a negative value corrects the total |
| `/api/score` | POST | Set `{ "totalSeconds": N }` only if greater than the current total |
| `/api/media` | GET | List personal audio paths |
| `/api/media/<relative-path>` | PUT | Upload `application/octet-stream`; optional `?category=…` sets the tape theme. Returns `409` if the path is taken |
| `/api/media/<relative-path>` | DELETE | Permanently delete personal audio |
| `/api/samples` | GET | List available bundled samples |
| `/api/samples/<filename>` | DELETE | Remove a sample from the web library without deleting the source file |
| `/api/quotes` | GET / POST | List completion quotes or replace them with `{ "quotes": [{ "text": "…", "author": "…" }] }` |
| `/api/preferences` | GET / POST | Read preferences; set the app `theme` or edit a tape with `path`, `title`, and `category` |
| `/media/<relative-path>`, `/samples/<filename>` | GET / HEAD | Serve audio with Range support |

### Test the web app

After fetching dependencies as above, run from the repository root:

```sh
cd apps/web
dart analyze bin lib test
dart test
cd client
flutter analyze --no-pub
flutter test --no-pub
```

## iOS

TapeDeck for iOS works offline, with no web server or login. It starts with an empty library and zero listening time. Tap **Try sample tapes** to add the bundled examples without duplicates.

Open **Settings** from the library to switch light/dark mode or edit your listening total. Under **Your media**, choose **Add audio files** or **Add folder** to import through iOS Files. Choose one tape theme for the batch or leave it blank for **Other**. Folder imports preserve subfolders; the app copies audio into its documents directory and keeps the originals untouched. Use the edit or trash button to manage tapes and examples. Under **Completion quotes**, import or export the same JSON format as Web, and tap **Save quotes** to apply the draft.

### Develop and test

From the repository root:

```sh
cd apps/ios
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
```

### Build for iOS

On macOS with Xcode installed, run from `apps/ios/` after fetching dependencies:

```sh
flutter build ios --release --no-codesign --no-pub
```

The version and base build number are defined by `version:` in `apps/ios/pubspec.yaml`. Settings shows the version and build number from the installed bundle. GitHub Actions adds the workflow run number to the base build number and publishes unsigned builds as `TapeDeck-ios-<version>+<build>-unsigned.ipa`.

An unsigned IPA is not directly installable. For a signed build, configure your Apple signing team and a unique bundle ID in Xcode instead of `com.example.tapedeck`. Run `flutter build ipa --release --build-name <version> --build-number <build>` with the same version metadata and choose a build number higher than any already uploaded for that version. Do not commit credentials or provisioning profiles.

## Contributing

Run the checks for the app you changed. GitHub Actions checks Web and iOS separately. Don't commit private recordings, listening history, login files, Apple signing material, or real deployment details.

## License

TapeDeck is licensed under the [MIT License](LICENSE).
