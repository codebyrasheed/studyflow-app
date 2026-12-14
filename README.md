# StudyFlow

### A simpler way to manage student life

[![Download StudyFlow for Android](https://img.shields.io/badge/Download-Android%20APK-6C4FF7?logo=android&logoColor=white)](https://drive.google.com/uc?export=download&id=1E1hx_joR4vhZZa6_jlYtd1raKGyTCmgh)
**[Download the latest APK](https://drive.google.com/uc?export=download&id=1E1hx_joR4vhZZa6_jlYtd1raKGyTCmgh)** · Hosted on Google Drive

StudyFlow is an Android student productivity and academic management app built with Flutter. It brings academic planning, attendance, habits, class schedules, and focus tools together in one student-focused workspace.

[![Flutter](https://img.shields.io/badge/Flutter-3.44.8-02569B?logo=flutter&logoColor=white)](https://flutter.dev/)
[![Dart](https://img.shields.io/badge/Dart-3.x-0175C2?logo=dart&logoColor=white)](https://dart.dev/)
[![Platform](https://img.shields.io/badge/Platform-Android-3DDC84?logo=android&logoColor=white)](#)

## Contents

- [Overview](#overview)
- [Features](#features)
- [Technology stack](#technology-stack)
- [Architecture and project structure](#architecture-and-project-structure)
- [Development setup](#development-setup)
- [Build an APK](#build-an-apk)
- [Developer](#developer)
- [License](#license)

## Overview

StudyFlow brings common student responsibilities into one app: review upcoming work, track attendance and habits, manage recurring classes, and focus with a timer. App data and preferences are stored locally on the device; the implemented features do not require an account.

## Features

### Core academic management

- **Dashboard:** Shows a time-based greeting and summaries such as today's classes, habit progress, and upcoming academic work. Profile details and a profile image can also be set in the app.
- **Assignments:** Create, edit, complete, and delete assignment entries with subject, due date, priority, and completion state. The form also supports optional time range and faculty details.
- **Exams:** Track exam entries with subject, date, time, and classroom details, and review pending or completed work.
- **Calendar:** Browse assignment and exam dates in a monthly calendar with distinct event markers. Selecting a date displays its related entries.
- **Attendance Tracker:** Record attendance by date and review history, percentage summaries, and a heatmap. Attendance statuses include Present, Self Leave, and Holiday; the displayed thresholds can be configured.

### Productivity management

- **Habit Tracker:** Create, edit, delete, and reorder habits; set schedules and daily targets; track binary, count-based, or time-based progress; and review history and streak information. Optional habit reminders are available.
- **Classes Manager:** Manage recurring class schedules with weekdays, times, date ranges, and priority. Scheduled classes can appear on the dashboard.
- **Pomodoro Timer:** Configure focus and short-break durations and cycle count, run or pause sessions, enable optional sounds and completion notifications, and view daily focus and cycle summaries.
- **Quick Links:** Save and organize frequently used web links and open them with an external handler.
- **Tools Hub:** Provides access to Classes Manager, Habit Tracker, Quick Links, and the Pomodoro Timer.

### Application features

- **Notifications:** Local scheduled reminders cover supported assignment, exam, habit, and attendance categories; Pomodoro sessions can also notify on completion. An in-app notification center and notification settings are provided. Scheduling uses device notification and alarm capabilities.
- **Settings:** Includes theme selection, profile details, haptic feedback, assignment swipe actions, and notification preferences.
- **Light and dark mode:** Choose either theme; the selected mode is saved locally.
- **Local storage:** App records and settings are persisted on-device.
- **UI interactions:** The app uses its existing animated navigation transitions, interactive controls, and responsive layouts.

## Technology stack

| Technology or package | Current use |
| --- | --- |
| **Flutter** | Application UI and Android app framework. |
| **Dart** | Application logic, models, screens, and services. |
| **`shared_preferences`** | Local preferences and JSON-encoded app data, including assignments, habits, attendance, schedules, profile, and settings. |
| **`table_calendar`** | Monthly calendar interface. |
| **`flutter_local_notifications`** and **`timezone`** | Local notification scheduling and timezone-aware scheduled dates. |
| **`file_picker`** | Selecting a custom Pomodoro sound file. |
| **`path_provider`** | Resolving application filesystem directories for app file operations. |
| **`permission_handler`** | Opening app settings for notification-permission guidance. |
| **`audioplayers`** | Playing optional Pomodoro sounds. |
| **`url_launcher`** | Opening saved Quick Links in an external app. |
| **`intl`** | Formatting dates and times. |

The dependency list in [`pubspec.yaml`](pubspec.yaml) is the source of truth for package versions and declared packages.

## Architecture and project structure

Most application features, shared models, state, screens, and reusable UI are implemented in `lib/main.dart`. The recurring class schedule model and date helpers are in `lib/class_schedule.dart`.

The root `Store` in `main.dart` extends Flutter's `ChangeNotifier`. It loads and persists application data through `SharedPreferences`, and notifies listening UI when state changes. The notification service uses `flutter_local_notifications` and `timezone` to schedule local notifications. Android-specific notification permissions, receivers, and build configuration are applied by the GitHub Actions workflow.

There is intentionally no checked-in `android/` directory. GitHub Actions generates the Android project from the Flutter source, then copies in the maintained native activity and applies the notification-related Android configuration.

```text
studyflow-app/
├── .github/
│   ├── android/
│   │   └── MainActivity.kt       # Maintained Flutter Android activity
│   └── workflows/
│       └── build.yml             # Generates Android project and builds APK
├── assets/
│   ├── fonts/                    # Bundled typefaces
│   ├── images/                   # App image assets
│   └── studyflow_icon.png        # Launcher icon source
├── lib/
│   ├── main.dart                 # App entry point, store, UI and app features
│   └── class_schedule.dart       # Recurring class schedule model and helpers
├── test/                         # Flutter tests
├── pubspec.yaml                  # Flutter package and asset declarations
└── pubspec.lock                  # Resolved package versions
```

## Development setup

For Flutter development, install:

- Flutter SDK (including Dart); the CI workflow currently uses Flutter stable `3.44.8`.
- Android Studio or another editor, plus Android SDK and Android platform/build tools.
- Java 17 for the Android build.
- An Android emulator or a device with USB debugging enabled to run the app.

Check the local toolchain and Android licenses:

```bash
flutter doctor -v
```

Install the project packages:

```bash
flutter pub get
```

The repository does not include generated Android Gradle files, so `flutter run` and local APK builds require generating and configuring the Android project first. The checked-in workflow is the authoritative reference for that setup. For a reproducible release APK without adding generated Android files to the repository, use [Build an APK with GitHub Actions](#with-github-actions).

## Build an APK

### With GitHub Actions

The [`Build APK` workflow](.github/workflows/build.yml) runs on pushes to `main` or `master`, and can also be started manually with `workflow_dispatch`.

To run it manually:

1. Open the [StudyFlow repository](https://github.com/codebyrasheed/studyflow-app) and select **Actions**.
2. Choose **Build APK**, select **Run workflow**, choose the branch, and start the run.
3. When the run completes successfully, download the **StudyFlow-APK** artifact from the run page.
4. Extract the downloaded ZIP to get `app-release.apk`.

The workflow checks out the project, installs Temurin Java 17 and Flutter stable `3.44.8`, and generates Android project files with `flutter create --platforms=android --project-name study_flow --org com.studyflow .`. It copies `.github/android/MainActivity.kt` into the generated project and configures notification permissions and receivers, HTTP/HTTPS query visibility, core library desugaring, and Android NDK `28.2.13676358`. It then runs `flutter pub get`, generates the launcher icon, analyzes `lib`, and builds the release APK.

The APK is generated at:

```text
build/app/outputs/flutter-apk/app-release.apk
```

GitHub Actions uploads that file as the **StudyFlow-APK** artifact. The repository intentionally does not retain the generated `android/` directory.

### Locally

A local release build must use the Android project generation and configuration steps in [`.github/workflows/build.yml`](.github/workflows/build.yml); running `flutter create` alone does not apply StudyFlow's notification configuration. After generating and configuring the project, run:

```bash
flutter pub get
flutter build apk --release
```

The resulting APK is at `build/app/outputs/flutter-apk/app-release.apk`.

## Developer

**Project:** StudyFlow  
**Developer:** Md Rasheed

StudyFlow was developed as a practical student organization app and a Flutter learning project.

## License

There is no `LICENSE` file in this repository, so a project license has not yet been specified. Please check with the developer before redistributing or reusing the project.
