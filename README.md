# StudyFlow

### A Smarter, Simpler Way to Manage Student Life

StudyFlow is an Android student productivity and academic management app built with Flutter. It brings assignments, exams, attendance, habits, class schedules, focus tools, PDFs, and Excel spreadsheets into one student-focused workspace.

[![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white)](https://flutter.dev/)
[![Dart](https://img.shields.io/badge/Dart-3.x-0175C2?logo=dart&logoColor=white)](https://dart.dev/)
[![Platform](https://img.shields.io/badge/Platform-Android-3DDC84?logo=android&logoColor=white)](#)

> **Get the app:** [Download the prebuilt StudyFlow APK](https://drive.google.com/file/d/1Tm89-DluVdTbvUI-81h8GvwzibCng5u0/view?usp=drivesdk)

## Table of contents

- [Why StudyFlow?](#why-studyflow)
- [Features](#features)
  - [Dashboard](#dashboard)
  - [Assignments and exams](#assignments-and-exams)
  - [Calendar](#calendar)
  - [Attendance](#attendance)
  - [Habits](#habits)
  - [Tools Hub](#tools-hub)
  - [PDF Reader](#pdf-reader)
  - [Excel Reader](#excel-reader)
  - [Notifications](#notifications)
  - [Settings and profile](#settings-and-profile)
- [Technology stack](#technology-stack)
- [Application structure](#application-structure)
- [Installation and setup](#installation-and-setup)
- [Download and install the APK](#download-and-install-the-apk)
- [Build an APK locally](#build-an-apk-locally)
- [Build an APK with GitHub Actions](#build-an-apk-with-github-actions)
- [Why StudyFlow is useful](#why-studyflow-is-useful)
- [What makes StudyFlow different](#what-makes-studyflow-different)
- [Screenshots](#screenshots)
- [Future ideas](#future-ideas)
- [Developer](#developer)
- [License](#license)

## Why StudyFlow?

As a student, I found that keeping up with academic life often means juggling several disconnected apps. Assignments get tracked in one place, exam dates live somewhere else, attendance is hard to review, habits need another tracker, and study materials end up scattered across folders. A daily class schedule adds yet another thing to remember.

I built StudyFlow to bring these everyday responsibilities together in one app. My goal was to make it easier to see what needs attention, keep useful study tools close by, and build routines without having to switch between so many applications.

## Features

### Dashboard

The dashboard greets the student according to the time of day and can show a saved name and profile picture. It brings together daily habit progress, today's scheduled classes, upcoming academic work, and summary information so it is easy to see the shape of the day. Settings and the notification center are reachable from the app's navigation and dashboard interface.

The dashboard is a summary: assignments, habits, and class schedules are managed in their own screens, while the dashboard surfaces the information relevant to today.

### Assignments and exams

Create, edit, complete, and delete assignment and exam entries. Entries support a title, subject, due date, priority, and completion state. Exam entries can also store time and classroom details; assignment forms support optional time ranges and faculty information. Items are organized by type and subject and can be reviewed as pending or completed work.

Keeping deadlines and exam details together makes it easier to plan ahead and notice approaching work before it is due.

### Calendar

The calendar uses a monthly view to show assignment and exam dates with distinct event markers. Selecting a date reveals the related entries for that day, including their details and status. This gives students a calendar-based view of academic workload without maintaining a separate event list.

### Attendance

Record attendance against dates and review the resulting percentage and history. The screen includes a heatmap and progress summaries, with configurable green and yellow threshold values to make the visual status meaningful for the student's requirements. The implemented attendance statuses include **Present**, **Self Leave**, and **Holiday**.

Attendance percentages and visual progress help students understand their current record. StudyFlow does not decide whether a student's attendance meets a particular institution's policy; students should compare the displayed information with their own requirements.

### Habits

Create, edit, delete, and reorder habits; choose an icon, schedule, and tracking style; and mark progress each day. Habits can be binary, count-based, or time-based, with daily targets and optional reminders. A habit's detail view includes calendar/history and progress visualizations, including streak information where available.

Tracking a small daily action—such as reading or studying—can help students build a consistent routine alongside their coursework.

### Tools Hub

The Tools Hub provides quick access to several student utilities:

- **Pomodoro Timer:** Configure focus and short-break durations and cycles, run or pause a focus session, and optionally use sound and completion notifications. StudyFlow also records daily focus and cycle summaries.
- **Classes Manager:** Add and manage recurring class schedules with weekdays, start and end times, date range, and priority. The dashboard can show the classes scheduled for today.
- **Quick Links:** Save and organize web links for frequently used learning resources, then open them through the device's browser.
- **Habit Tracker:** Open the dedicated habit list and progress views from the hub.
- **Excel Reader:** Open the spreadsheet library and viewer described below.

### PDF Reader

The built-in PDF library can discover PDFs exposed through Android shared storage and folders the student has selected. Students can search the library, refresh it, sort by name, size, or modified date, favorite and rename documents, and review file information. PDF files can be opened offline once available on the device.

The reader supports in-document text search when the PDF includes a searchable text layer, page navigation, remembered reading position, vertical or horizontal reading direction, and continuous or paged scrolling. Reading preferences include light, sepia, blue, and dark backgrounds, brightness, and an option to keep the screen awake. Scanned PDFs without a text layer can still be read, but OCR search is not included.

On Android, StudyFlow registers to receive PDF files through the system's **Open with** and **Share** flows. The generated Android app handles PDF `VIEW` and `SEND` intents, including content and file URIs.

### Excel Reader

StudyFlow includes a read-only viewer for **`.xlsx`** workbooks. A student can pick a workbook, discover workbooks in Android shared storage or selected folders, search the library, revisit recent files, and switch between worksheets. The viewer provides a scrollable spreadsheet grid, cell selection and inspection, search, zoom, gridline and text-wrapping preferences, and a keep-screen-on option.

The GitHub Actions Android build registers `.xlsx` documents for Android's **Open with** flow, so a workbook shared by another app or selected in a file manager can be opened in StudyFlow when Android offers it as a compatible app. StudyFlow reads and displays workbook content; it does not edit or save spreadsheet changes. Legacy `.xls` files and `.csv` files are not supported by this reader.

### Notifications

StudyFlow uses local notifications for scheduled assignment and exam reminders, habit reminders, attendance reminders, and Pomodoro completion notifications. Students can enable or disable supported reminder categories and choose their reminder times in notification settings. Android may ask for notification permission, and scheduled reminders depend on the permission and alarm behavior available on the device.

The app also includes an in-app notification center for reviewing its notification items. Notifications are scheduled on the device; StudyFlow does not require a notification server.

### Settings and profile

Settings include light and dark themes, haptic feedback, assignment swipe actions, profile details (name, photo, date of birth, and email), and notification preferences. PDF and Excel reader preferences are available in their respective reader interfaces. These settings are stored locally.

## Technology stack

| Technology | How StudyFlow uses it |
| --- | --- |
| **Flutter** | Builds the app interface and Android application from the Flutter project. |
| **Dart** | Implements the app, its models, screens, state, and services. |
| **`shared_preferences`** | Stores app settings and compact local data as preferences and JSON, including assignments, habits, attendance, schedules, profile details, notification settings, and reader preferences. StudyFlow does not use SQLite. |
| **`table_calendar`** | Provides the calendar interface used to browse assignment and exam dates. |
| **`flutter_local_notifications`** and **`timezone`** | Schedule local reminders and completion notifications using local-time-aware scheduled dates. |
| **`pdfrx`** | Renders PDF documents and provides PDF viewer functionality such as page navigation and text search. |
| **`archive`** and **`xml`** | Read the ZIP package and XML parts that make up an `.xlsx` workbook. They support the Excel Reader's local parser. |
| **`file_picker`** | Provides document selection on platforms where the Excel Reader uses the system file picker. Android uses its document-provider integration for spreadsheet selection. |
| **`path_provider`** | Resolves app-specific filesystem directories used by local file operations. |
| **`permission_handler`** | Supports runtime permission checks and requests used by app features such as PDF storage access. |
| **`audioplayers`** | Plays optional Pomodoro sounds, including a selected custom sound. |
| **`wakelock_plus`** | Keeps the screen awake when the student enables this option in a reader or focus flow. |
| **`url_launcher`** | Opens saved Quick Links in an external handler such as a browser. |
| **`share_plus`** | Supports sharing content from the app, including PDF sharing through the platform integration. |
| **`intl`** | Formats dates, times, and other localized display values. |

## Application structure

The project keeps most general app features in `lib/main.dart`; shared models, state, screens, and reusable UI are defined there. The Excel Reader is separated into its own feature folders. The recurring class model lives in `lib/class_schedule.dart`.

```text
studyflow-app/
├── .github/
│   ├── android/
│   │   └── MainActivity.kt       # Android platform channels and document handling
│   └── workflows/
│       └── build.yml             # Generates Android project, builds and uploads APK
├── assets/
│   ├── fonts/                    # Bundled typefaces
│   └── images/                   # App icon and profile image asset
├── lib/
│   ├── main.dart                 # App entry point, store, most screens and features
│   ├── class_schedule.dart       # Recurring class schedule model and date helpers
│   └── features/
│       └── excel_reader/
│           ├── models/           # Workbook, worksheet, cell and folder data
│           ├── repositories/     # Excel persistence and feature coordination
│           ├── screens/          # Excel library and spreadsheet viewer
│           ├── services/         # File access, folder access and XLSX parsing
│           └── widgets/          # Spreadsheet grid, toolbar, tabs and cards
├── test/                         # Flutter tests for app and Excel/PDF behavior
├── pubspec.yaml                  # Dependencies, assets, fonts and app metadata
└── pubspec.lock                  # Resolved Dart package versions
```

The root `Store` in `main.dart` loads and saves the app's compact local data through `SharedPreferences` and notifies the interface when data changes. Most app screens and shared widgets are currently in that same file. The Excel Reader has its own models, repository, services, screens, and widgets. Its repository coordinates file discovery, parsing, recents, and reader preferences.

There is no checked-in `android/` directory. The Android build workflow generates it from Flutter, then applies the native activity and manifest setup kept in `.github/android/MainActivity.kt` and the workflow itself. That Kotlin activity bridges Android document and storage APIs to Flutter through platform channels. A local Android build needs equivalent generated Android setup; see [Build an APK locally](#build-an-apk-locally).

## Installation and setup

To run or build the project yourself, install:

- Git
- The Flutter SDK (which includes the Dart SDK)
- Android SDK and Android platform/build tools
- Android Studio or Visual Studio Code; Android Studio can install and manage the Android SDK

Check that Flutter can find the required tools and licenses:

```bash
flutter doctor -v
```

Clone the repository and enter the project directory:

```bash
git clone https://github.com/codebyrasheed/studyflow-app.git
cd studyflow-app
```

`git clone` downloads the source, and `cd` moves the terminal into the project folder. If you are using a fork, replace the repository URL with your fork's URL.

Install the Dart and Flutter packages declared by the project:

```bash
flutter pub get
```

Connect an Android device with USB debugging enabled or start an Android emulator. Then list devices Flutter can use:

```bash
flutter devices
```

Run the app in debug mode on the selected device:

```bash
flutter run
```

Because this repository generates Android scaffolding in CI instead of tracking an `android/` directory, a direct `flutter run` or APK build may first require the local Android project setup described in the next section. For a build without reproducing that setup locally, use [GitHub Actions](#build-an-apk-with-github-actions).

## Download and install the APK

### Download StudyFlow for Android

[**Download the StudyFlow APK from Google Drive**](https://drive.google.com/file/d/1Tm89-DluVdTbvUI-81h8GvwzibCng5u0/view?usp=drivesdk)

Replace `YOUR_GOOGLE_DRIVE_APK_DOWNLOAD_LINK` above with a Google Drive link to the APK and make sure its sharing permissions allow students to download it.

1. Open the Google Drive download link on an Android device (or download the APK and transfer it to the device).
2. Download the APK.
3. Open the downloaded APK from the notification, Downloads app, or file manager.
4. If Android asks, allow installation from that source in the device's settings, then return to the installer.
5. Install and launch StudyFlow.

StudyFlow is distributed here as an APK. Android may require permission to install apps from the browser or file manager used to open it. This is a prebuilt release, so installing it does not require Flutter, Android Studio, or VS Code.

## Build an APK locally

This repository does not include generated Android Gradle files. To build on your computer, create the Android platform project first, then add StudyFlow's Android activity and document filters. The CI workflow is the most reliable reference for the extra Android manifest, notification, NDK, and PDF/XLSX intent setup.

### Step 1: Clone the repository

```bash
git clone https://github.com/codebyrasheed/studyflow-app.git
cd studyflow-app
```

### Step 2: Generate the Android project

```bash
flutter create --platforms=android --project-name study_flow --org com.studyflow .
```

This creates Flutter's Android Gradle project in the repository. The GitHub Actions workflow runs this command with the same project name and organization.

Copy the native activity used by the workflow into the generated Kotlin source folder:

```bash
mkdir -p android/app/src/main/kotlin/com/studyflow/study_flow
cp .github/android/MainActivity.kt android/app/src/main/kotlin/com/studyflow/study_flow/MainActivity.kt
```

The workflow also edits `AndroidManifest.xml` and Gradle configuration to register PDF and XLSX open-with handling, notification receivers and permissions, web intents, and the required NDK/desugaring setup. For a feature-complete local build, follow the corresponding **Register StudyFlow PDF intent filters**, **Register StudyFlow XLSX open-with support**, **Repair and verify required Android NDK**, and **Configure Android for notifications** steps in [`.github/workflows/build.yml`](.github/workflows/build.yml). These steps are run automatically by GitHub Actions.

### Step 3: Install dependencies and check the environment

```bash
flutter pub get
flutter doctor -v
```

`flutter pub get` resolves the app's dependencies. `flutter doctor -v` reports missing Flutter or Android tools before the build.

### Step 4: Build a release APK

```bash
flutter build apk --release
```

Flutter compiles the release APK. The standard APK includes the supported Android ABIs in one package. Find it at:

```text
build/app/outputs/flutter-apk/app-release.apk
```

Copy that APK to an Android device and open it to install. If Android requests it, allow installation from the file manager or browser used to open the APK.

To build separate APKs for each supported CPU architecture instead:

```bash
flutter build apk --release --split-per-abi
```

This produces smaller, architecture-specific APKs rather than one APK containing every supported ABI. Install the APK that matches the target device's processor; the generated filenames include the ABI.

To install the build directly to a connected device with USB debugging enabled:

```bash
flutter install
```

## Build an APK with GitHub Actions

GitHub Actions is GitHub's hosted automation service. A **workflow** is a series of steps that run in a clean virtual environment. StudyFlow's existing workflow installs Java and Flutter, generates the Android project and app icon, applies StudyFlow's native Android integrations, analyzes the Dart code, builds a release APK, and uploads the APK as a downloadable artifact. You do not need to install Flutter or Android Studio on your own computer to use this route.

The workflow is [`.github/workflows/build.yml`](.github/workflows/build.yml) (**Build APK**). It runs automatically on pushes to `main` or `master`, and it supports manual runs through `workflow_dispatch`.

### Run it manually

1. Open the [StudyFlow GitHub repository](https://github.com/codebyrasheed/studyflow-app).
2. Select the **Actions** tab.
3. Choose **Build APK** from the workflows list.
4. Select **Run workflow**, choose the branch to build, and confirm with **Run workflow**.
5. Open the new workflow run and wait for all steps to finish successfully.
6. On the completed run page, find the **StudyFlow-APK** artifact and download it. GitHub downloads artifacts as a ZIP file.
7. Extract the ZIP to get `app-release.apk`.
8. Transfer the APK to an Android device and open it to install. Allow installation from that source if Android asks.

### What the workflow does

The workflow checks out the source, installs Temurin Java 17, and installs Flutter stable version `3.44.8` using `subosito/flutter-action`. It generates Android project files with `flutter create`, copies the checked-in `MainActivity.kt`, and patches the generated manifest to accept PDF `VIEW`/`SEND` intents and `.xlsx` `VIEW` intents. It also configures notification permissions/receivers, web URL visibility, core library desugaring, and Android NDK `28.2.13676358`.

After platform setup, the workflow gets dependencies, generates the launcher icon, runs `flutter analyze lib`, and builds with `flutter build apk --release`. It retries the build up to three times when the log reports a PDFium download failure. Finally, `actions/upload-artifact@v4` publishes `build/app/outputs/flutter-apk/app-release.apk` as **StudyFlow-APK**.

GitHub Actions artifacts are attached to workflow runs and may expire according to the repository's artifact retention settings. The Google Drive APK link above is a separate distribution link; it can remain stable as long as the Drive file is kept available and its sharing permissions are configured correctly.

## Why StudyFlow is useful for students

StudyFlow addresses a set of small but connected problems: assignment and exam dates can be missed when they live in different places; attendance is hard to assess without a record; study routines are difficult to sustain without tracking; PDFs become hard to find when scattered across folders; and daily classes are easy to forget when schedules are separate from tasks. Switching among multiple apps adds friction to all of this.

By bringing these functions into one student-focused app, StudyFlow gives students a shared place to review academic dates, record attendance, build habits, check classes, focus with a timer, and read course documents.

## What makes StudyFlow different

StudyFlow is organized around student routines: assignment and exam tracking, attendance, habits, class scheduling, and study materials sit alongside personal productivity tools. Its local-first design stores app data on the device and does not require account creation for the implemented features. It includes its own PDF reader and a read-only `.xlsx` viewer, plus theme, haptic, and reader preferences.

The trade-off is that this repository's implementation focuses on on-device data and tools; it does not provide account-based synchronization or collaboration. Students should keep their own backups of important information and documents.

## Screenshots

No app screenshots are currently included in the repository. Add genuine captures to `assets/screenshots/`, then replace the placeholders below with their paths:

| Screen | Screenshot |
| --- | --- |
| Dashboard | `assets/screenshots/dashboard.png` |
| Assignments and exams | `assets/screenshots/assignments.png` |
| Calendar | `assets/screenshots/calendar.png` |
| Attendance | `assets/screenshots/attendance.png` |
| Habit Tracker | `assets/screenshots/habits.png` |
| Tools Hub | `assets/screenshots/tools.png` |
| PDF Reader | `assets/screenshots/pdf-reader.png` |
| Excel Reader | `assets/screenshots/excel-reader.png` |

These are suggested future image paths, not files that exist today.

## Future ideas

Potential future directions could include account-based backup or synchronization, more export options for student records, and broader spreadsheet format support. These are ideas only; they are not implemented features in this version.

## Developer

**Project:** StudyFlow  
**Developer:** Md Rasheed

I developed StudyFlow as a practical response to the organization challenges students face, and as an opportunity to learn and apply Flutter development to a complete application.

## License

There is no `LICENSE` file in this repository, so a project license has not yet been specified. Please check with the developer before redistributing or reusing the project.
