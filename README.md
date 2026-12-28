# Alreems Teacher – Android (Flutter WebView + Native Agora Screen Share)

A lightweight Android wrapper around `https://teachers.reems.co.in` that enables **full-device screen sharing** (Samsung Notes, OneNote, PDF readers, etc.) on Android phones and tablets (especially Samsung Galaxy Tabs) using **Android MediaProjection** and **Agora Native Android SDK (`io.agora.rtc:full-sdk:4.5.0`)**.

---

## Architecture & Phase 1 Investigation Findings

### Zero Backend Changes Required
Investigation of `alreems-backend` confirmed:
- `POST /api/agora/teacher/token` (protected by `middlewares.TeacherAuthMiddleware()`) already accepts `{ channelName, userRole, uid, expirationTimeInSeconds }` and returns `{ token, appId, channel, uid, expiresAt }`.
- `rtctokenbuilder.BuildTokenWithUid` generates a `RolePublisher` token for the **exact `uid` and `channelName`** requested (valid 1 hour).
- `GET /api/agora/app-id` returns the Agora App ID.

### Dual-UID Strategy (Same Classroom Channel)
| Participant | Runtime | Agora UID Range | Responsibility |
|---|---|---|---|
| **Teacher Camera/Mic** | WebView (`agora-rtc-sdk-ng`) | `0 .. 999,999` (existing) | Camera, microphone, classroom UI, chat, whiteboard |
| **Teacher Shared Screen** | Native Kotlin (`io.agora.rtc:full-sdk:4.5.0`) | `2,000,000,000 + (sessionId % 100,000,000) * 10 + (teacherId % 10)` | Full-device MediaProjection video only (`audio` disabled to avoid mic conflict) |

### Student Portal Behavior
- Previously, `alreems-frontend-main/src/components/AgoraVideoSession.jsx` rendered only a single `teacherUser`.
- Updated to distinguish `teacher_screen` (via `teacher_screen_share` stream message and `uid >= 2_000_000_000`) from `teacher` camera, automatically displaying the shared screen with a **Shared Screen / Instructor Camera** toggle.

### Bridge Architecture
```
Next.js Teacher Portal (window.AlreemsNative)
    │  JavaScriptChannel ("AlreemsBridge") — trusted origins only
    ▼
Flutter (WebViewBridgeService + NativeScreenShareService)
    │  MethodChannel / EventChannel
    ▼
Kotlin (MainActivity.kt + ScreenCaptureService.kt)
    │  MediaProjection API + Foreground Service (mediaProjection)
    ▼
Agora Native Android RTC SDK v4.5.0
```

---

## MacBook Development Setup

### 1. Install Flutter
```bash
brew install --cask flutter
flutter doctor
```

### 2. Configure Android SDK & Java 17
Java 17 and `android-commandlinetools` are available via Homebrew on macOS:
```bash
export JAVA_HOME=$(/usr/libexec/java_home -v 17)
export ANDROID_HOME="$HOME/Library/Android/sdk"
mkdir -p "$ANDROID_HOME"

sdkmanager "platform-tools" "platforms;android-35" "build-tools;35.0.0"
flutter config --android-sdk "$ANDROID_HOME"
flutter doctor --android-licenses
```

### 3. Connect an Android Device / Samsung Galaxy Tab via ADB
1. Enable **Developer Options** and **USB Debugging** on the tablet.
2. Connect via USB and verify:
```bash
adb devices
```

---

## Building the APK

```bash
cd alreems-teacher-android
flutter pub get
```

### Debug APK
```bash
flutter build apk --debug
```
Output: `build/app/outputs/flutter-apk/app-debug.apk`

### Signed Release APK
1. Generate a persistent signing keystore (**keep this file safe — required for all future app updates!**):
```bash
keytool -genkey -v -keystore ~/keys/alreems-teacher-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 -alias alreems-teacher
```
2. Copy `android/key.properties.example` to `android/key.properties` and fill in your passwords and absolute path to the `.jks` file.
   - **Never commit `key.properties` or `.jks` to Git** (already listed in `.gitignore`).
3. Build the release APK:
```bash
flutter build apk --release
```
Output: `build/app/outputs/flutter-apk/app-release.apk`

Optional staging URL override:
```bash
flutter build apk --release --dart-define=TEACHER_PORTAL_URL=https://teachers.reems.co.in
```

---

## Installing & Updating on Teachers' Tablets

### Install via ADB
```bash
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

### Direct Install (No Play Store)
1. Transfer `app-release.apk` to the teacher's tablet.
2. Tap the APK and allow **Install unknown apps** for the file manager/browser.
3. For **future updates**, bump `version:` in `pubspec.yaml` (e.g., `1.0.1+2`), build with the **same `applicationId` (`com.alreems.teacher`) and the same `.jks` keystore**, and install over the existing app without uninstalling.

---

## Key Project Files

- `lib/config/app_config.dart` — Trusted URL/origin allowlist & channel names.
- `lib/models/screen_share_models.dart` — Typed request/status/event models.
- `lib/services/native_screen_share_service.dart` — Flutter `MethodChannel` / `EventChannel`.
- `lib/services/webview_bridge_service.dart` — Origin-validated `window.AlreemsNative` bridge.
- `lib/screens/webview_screen.dart` — WebView wrapper, file picker, offline retry, back nav.
- `android/app/src/main/kotlin/com/alreems/teacher/ScreenCaptureService.kt` — `mediaProjection` foreground service with ongoing notification and Stop Sharing action.
- `android/app/src/main/kotlin/com/alreems/teacher/MainActivity.kt` — MediaProjection consent dialog + Agora v4 screen publishing lifecycle.

---

## Known Limitations & Testing Notes
- Android requires explicit user consent via the system **MediaProjection** dialog on **every** new screen-sharing session; this cannot and should not be bypassed.
- `flutter` SDK was not installed in the authoring environment where these files were generated, so run `flutter pub get && flutter analyze && flutter build apk --debug` on a Mac with Flutter installed and verify on a physical Samsung Galaxy Tab before distributing.
- If a session lasts longer than 1 hour, implement token renewal via `onTokenPrivilegeWillExpire` -> `window.AlreemsNative` -> `agoraTokenService.generateToken(channel, 'publisher', screenUid)` -> `engine.renewToken(newToken)`.
