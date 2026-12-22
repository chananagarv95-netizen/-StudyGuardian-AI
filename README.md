<div align="center">

<img src="docs/img/hero.svg" alt="StudyGuardian AI: a child phone with app-usage bars and a parent phone with a study-score ring and bell, linked through a Firebase cloud, with a donut chart, growing bars and a pulsing privacy-first shield" width="100%">

<h3>A gentle way for families to balance screen time and study time</h3>

<b>v0.5.0, in development</b> &middot; Flutter &middot; Firebase &middot; Android

</div>

<div align="center">

| 👨‍👩‍👧 For parents (Parent app) | 🎒 For students (Child app) |
|:--|:--|
| A dashboard of today's screen time, app usage and study analytics | Runs a monitoring service and schedules periodic background sync (15-minute minimum) |
| An AI Study Coach and daily/weekly/monthly reports with PDF and CSV export | A simple home screen with battery, network, storage and sync status |
| In-app alerts and a notification history | Settings are read-only, so nothing needs to be managed on the child's phone |
| PIN and biometric lock on the parent app | Parents are told if a required permission is revoked |

</div>

[![Flutter](https://img.shields.io/badge/Flutter-3.22+-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-3.4+-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![Firebase](https://img.shields.io/badge/Firebase-Firestore%20%7C%20Auth%20%7C%20FCM-FFCA28?logo=firebase&logoColor=black)](https://firebase.google.com)
[![Platform](https://img.shields.io/badge/Platform-Android-3DDC84?logo=android&logoColor=white)](https://developer.android.com)

> [!IMPORTANT]
> **Status: v0.5.0, in development.** The parent → pairing → child sync → dashboard → unpair flow worked on an Android emulator; the apps have not been released to an app store. Push delivery, production report schedules, QR scanning, biometrics and Google sign-in remain unverified. See [`BIOPSY_REPORT.md`](BIOPSY_REPORT.md) for the checks and known limits.

> [!NOTE]
> **A privacy-first parental monitoring system** that helps families balance screen time, track study habits, and promote healthy digital wellness — powered by Flutter and Firebase.

> **At a glance**
>
> | | |
> |---|---|
> | **What it is** | Two Android apps (one for parents, one for the student) that share a Firebase backend (Google's cloud database and login service). |
> | **Who it is for** | Families who want to balance screen time and study time, openly and with the child's knowledge. |
> | **What you need** | Flutter 3.22+, a Firebase project, and two Android phones. Full list in [Prerequisites](#-prerequisites). |

---

## 📖 Table of Contents

<details open>
<summary>Jump to a section</summary>

- [Overview](#overview)
- [Features](#-features)
- [Architecture](#-architecture)
- [Tech Stack](#-tech-stack)
- [Project Structure](#-project-structure)
- [Prerequisites](#-prerequisites)
- [Installation](#-installation)
- [Firebase Setup](#-firebase-setup)
- [Firestore Schema](#-firestore-schema)
- [Android Permissions](#-android-permissions)
- [Testing](#-testing)
- [Deployment](#-deployment)
- [Privacy & Ethics](#-privacy--ethics)
- [Troubleshooting](#-troubleshooting)
- [License](#-license)

</details>

---

## Overview

StudyGuardian AI is a **dual-app system** consisting of:

| App | Purpose | Installed On |
|-----|---------|-------------|
| **Parent App** | Dashboard for monitoring, reports, and notifications | Parent's phone |
| **Child App** | Background data collection and study tracking | Child's phone |

Both apps connect to a shared **Firebase backend** for real-time data synchronization. The child app runs background services to collect usage data, while the parent app provides an intuitive dashboard for monitoring and insights.

To pair, the parent opens **Pair Device** to show a six-character family code and QR code. On the child phone, tap **Set up with family code**; the app signs in anonymously, then the child enters the code (or scans the QR code) and joins the family. Codes are looked up in `pairing_codes/{code}`. Grant Usage Access on the child phone to start monitoring. QR scanning has not yet been verified on a real device.

---

## ✨ Features

| Area | What you get |
|------|--------------|
| **📊 Dashboard** | • Live child device status and today's usage and study summaries<br>• Battery and last-sync status |
| **📱 App Usage Monitoring** | • Per-app usage and category views<br>• A 7-day app-detail chart from synced data |
| **📖 Study Analytics** | • Study, focus and distraction scores<br>• Week and month views from synced data |
| **🔔 Notifications** | • In-app pairing alert verified on the emulator<br>• Code for threshold-crossing distraction and low-battery alerts<br>• Read/unread history; push delivery not yet verified |
| **📋 Reports** | • Daily, weekly and monthly report builder tested on seeded data<br>• Report views with PDF and CSV export controls; production schedules not yet verified |
| **📱 Device Information** | • Device model, Android version, and platform details<br>• Network connectivity type (WiFi, Mobile Data, Offline)<br>• Screen on/off state tracking<br>• Storage and memory usage overview<br>• Last seen timestamp with relative time display |
| **🔄 Background Sync** | • Foreground monitoring service on the child device (with notification)<br>• WorkManager-based periodic sync (minimum 15 minutes in the background)<br>• Parent can select Live sync mode while the child app is open; background WorkManager still has a 15-minute minimum |

---

## 🏗 Architecture

StudyGuardian AI follows **MVVM + Clean Architecture** principles with clear separation of concerns:

<p align="center"><img src="docs/img/architecture.svg" alt="StudyGuardian AI architecture: Presentation (Pages, Widgets, Riverpod providers), Domain (entities, abstract repos, use cases), Data (DTOs, repo implementations, Firebase and Hive data sources) and Core (theme, utils, constants, error types)" width="90%"></p>

For a detailed architecture breakdown, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## 🛠 Tech Stack

| Category | Technology | Version | Purpose |
|----------|-----------|---------|---------|
| **Framework** | Flutter | 3.22+ | Cross-platform UI toolkit |
| **Language** | Dart | 3.4+ | Application programming language |
| **State Management** | Riverpod | 2.5+ | Reactive state management |
| **Backend** | Firebase Firestore | Latest | Real-time NoSQL cloud database |
| **Authentication** | Firebase Auth | Latest | User authentication & identity |
| **Push Notifications** | Firebase Cloud Messaging | Latest | Remote push notifications |
| **Local Storage** | Hive | 2.2+ | Lightweight local key-value store |
| **Dependency Injection** | Riverpod | 2.5+ | Compile-safe DI via providers |
| **Background Tasks** | WorkManager (Android) | 2.9+ | Periodic background sync |
| **Foreground Service** | flutter_foreground_task | 6.1+ | Persistent child monitoring service |
| **Charts** | fl_chart | 0.66+ | Beautiful interactive charts |
| **Date/Time** | intl | 0.19+ | Internationalization & formatting |
| **Permissions** | permission_handler | 11.3+ | Runtime permission management |
| **Connectivity** | connectivity_plus | 5.0+ | Network state monitoring |
| **Device Info** | device_info_plus | 10.1+ | Hardware & OS information |
| **Battery** | battery_plus | 5.0+ | Battery level & state monitoring |
| **Build System** | Gradle (Kotlin DSL) | 8.2+ | Android build configuration |

---

## 📁 Project Structure

<details>
<summary>Folder tree (click to open)</summary>

```text
study_guardian_ai/
├── README.md                          # This file
├── firebase.json                      # Rules, indexes, functions, emulators
├── .firebaserc                        # Default Firebase project
├── firebase/
│   ├── firestore.rules                # Firestore security rules
│   ├── firestore.indexes.json         # Composite index definitions
│   ├── functions/                     # Cloud Functions and report tests
│   └── test/                          # Firestore rules tests
├── packages/
│   ├── shared/                        # Shared models and services
│   ├── parent_app/                    # Parent Android app
│   └── child_app/                     # Child Android app
└── docs/                              # Architecture and images
```

</details>

---

## 📋 Prerequisites

Before you begin, ensure you have the following installed:

| Requirement | Minimum Version | Check Command |
|-------------|----------------|---------------|
| Flutter SDK | 3.22.0 | `flutter --version` |
| Dart SDK | 3.4.0 | `dart --version` |
| Android Studio | 2023.1+ | — |
| Android SDK | API 34 (Android 14) | SDK Manager |
| Java JDK | 21 for local emulators | `java -version` |
| Node.js | 22 for Cloud Functions | `node --version` |
| Firebase CLI | 14 for local emulator checks | `firebase --version` |
| Git | 2.0+ | `git --version` |

### Install Firebase CLI

The Firebase CLI talks to your Firebase project and runs the local emulators. It needs Node.js.

```bash
# Install Firebase CLI
npm install -g firebase-tools@14

# Log in to Firebase
firebase login
```

Check it worked: `firebase --version` prints a version.

---

## 🚀 Installation

### Step 1 · Clone the Repository

Downloads the code and moves into the folder.

```bash
git clone https://github.com/your-username/study_guardian_ai.git
cd study_guardian_ai
```

### Step 2 · Install Dependencies

Fetches the Dart/Flutter packages for the shared library and both apps.

```bash
(cd packages/shared && flutter pub get)
(cd packages/parent_app && flutter pub get)
(cd packages/child_app && flutter pub get)
```

### Step 3 · Configure Firebase

Follow the detailed [Firebase Setup Guide](#-firebase-setup) below.

### Step 4 · Build APKs

Makes installable Android app files (APKs) for both apps.

```bash
(cd packages/parent_app && flutter build apk --release)
(cd packages/child_app && flutter build apk --release)
```

### Step 5 · Install on Devices

Installs each app on a connected Android phone.

```bash
# Install Parent App on parent's phone
(cd packages/parent_app && flutter install)

# Install Child App on child's phone
(cd packages/child_app && flutter install)
```

> [!IMPORTANT]
> The child app and parent app should be installed on **separate devices**. The child app requires specific Android permissions that must be granted manually after installation.

---

## 🔥 Firebase Setup

### Step 1: Create a Firebase Project

The project is the cloud space that holds both apps' data. The repo-root `firebase.json` points to the rules, indexes, functions and emulator configuration; repo-root `.firebaserc` selects the default project. It currently selects `studyguardian-ai-e52e5`; change it to your own project ID if using another project.

1. Go to [Firebase Console](https://console.firebase.google.com)
2. Click **"Add project"**
3. Choose a project name and note its project ID
4. Choose whether to enable Google Analytics
5. Click **"Create project"**

### Step 2: Register Android Apps

Register both apps and their debug variants in the same Firebase project:

| App | Package Name |
|-----|-------------|
| Parent App | `com.studyguardian.parent`, `com.studyguardian.parent.debug` |
| Child App | `com.studyguardian.child`, `com.studyguardian.child.debug` |

1. Click **"Add app" → Android** for each of the four package names.
2. After registering all four, download an updated `google-services.json` containing the release and debug clients.
3. Place it in each app's `android/app/` directory: `packages/parent_app/android/app/` and `packages/child_app/android/app/`.

The checked-in child `google-services.json` is a placeholder and must be replaced before using a real Firebase project.

### Step 3: Enable Authentication

1. Go to **Authentication → Sign-in method**
2. Enable **Email/Password** for parents and **Anonymous** for the child's family-code setup
3. (Optional) Enable **Google Sign-In**; it also needs SHA-1/OAuth configuration and has not been verified on a real device

### Step 4: Create Firestore Database

1. Go to **Firestore Database → Create database**
2. Select **Production mode**
3. Choose your preferred region (e.g., `us-central1`)
4. Deploy the repo's rules and indexes in the next step

### Step 5: Deploy Security Rules & Indexes

Rules decide who may read or write data; indexes make queries fast.

```bash
# From the repo root, using the project selected in .firebaserc
firebase deploy --only firestore:rules,firestore:indexes
```

### Step 6: Cloud Functions are optional (free plan works without them)

**Free (Spark) plan — the default.** Nothing to deploy beyond Step 5:
- The child app raises its own alerts (new device paired, battery below 15% and unplugged, distraction score above 70). The rules accept only the fixed wording and only when the uploaded data shows the condition.
- The parent app checks for new alerts about every 15 minutes in the background and shows them as phone notifications.
- The parent app builds daily, weekly and monthly reports on the phone when the Reports screen opens.

**Moving to Blaze later** gives instant push alerts and overnight reports. No app update or data migration is needed: the functions write the same alert ids and report ids, so nothing is delivered twice.
1. Upgrade the project to Blaze in the Firebase console and set a budget alert.
2. Deploy from the repo root: `firebase deploy --only functions` (they run in `asia-south1`, next to the database).
3. Check the logs: `firebase functions:log`.

Production push delivery and the scheduled report job have not been verified yet.

### Step 7: Check Firebase Configuration

Check that each app's `android/app/google-services.json` contains the correct Firebase project ID and both of its package names. The apps use these native Android files at startup.

---

## 📊 Firestore Schema

The apps use these top-level Firestore collections. See `firebase/firestore.rules` for access rules and the shared models for field definitions.

| Collection | What it stores |
|------------|----------------|
| `users/{userId}` | Parent and child profiles, including `role` |
| `families/{familyId}` | `name`, `pairingCode`, `primaryParentId`, `parentIds` and `childIds` |
| `pairing_codes/{code}` | A code-to-`familyId` lookup for joining a family |
| `devices/{deviceId}` | A paired child's device and its sync mode |
| `device_status/{deviceId}` | Latest battery, network and device status |
| `daily_usage/{deviceId}_{date}` | Daily totals, hourly breakdown and an `apps` array |
| `study_analytics/{deviceId}_{date}` | Daily study metrics for a device |
| `reports/{reportId}` | Daily, weekly and monthly reports written by Cloud Functions (on the free plan the parent app builds them on the phone instead) |
| `notifications/{notificationId}` | In-app alerts with a `read` field |

---

## 🔐 Android Permissions

### Child App Permissions

| Permission | Purpose | Type |
|------------|---------|------|
| `INTERNET` | Firebase sync & data upload | Normal (auto-granted) |
| `ACCESS_NETWORK_STATE` | Detect connectivity changes | Normal (auto-granted) |
| `RECEIVE_BOOT_COMPLETED` | Restart services after reboot | Normal (auto-granted) |
| `FOREGROUND_SERVICE` | Run persistent monitoring service | Normal (auto-granted) |
| `FOREGROUND_SERVICE_SPECIAL_USE` | Foreground monitoring service type | Normal (auto-granted) |
| `POST_NOTIFICATIONS` | Show foreground service notification | Runtime (Android 13+) |
| `PACKAGE_USAGE_STATS` | Access UsageStats API for app usage data | Special (Settings redirect) |
| `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | Prevent service from being killed | Special (Settings redirect) |
| `WAKE_LOCK` | Keep CPU awake during sync operations | Normal (auto-granted) |
| `CAMERA` | Scan the parent's pairing QR code | Runtime |

### Parent App Permissions

| Permission | Purpose | Type |
|------------|---------|------|
| `INTERNET` | Firebase data retrieval | Normal (auto-granted) |
| `POST_NOTIFICATIONS` | Show alert notifications from child device | Runtime (Android 13+) |
| `USE_BIOMETRIC` | Unlock the parent app when enabled | Normal (auto-granted) |

> [!IMPORTANT]
> The `PACKAGE_USAGE_STATS` permission requires the user to manually enable it in **Settings → Apps → Special access → Usage access**. The child app provides an in-app guide to walk users through this process.

---

## 🧪 Testing

### Re-run the checks

From the repo root, use the commands in [`BIOPSY_REPORT.md`](BIOPSY_REPORT.md):

```bash
# Java 21 (Android Studio's JBR); firebase-tools 15 needs Java 25, so pin 14
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
npx firebase-tools@14 emulators:exec --only firestore \
  "npm --prefix firebase/test test && npm --prefix firebase/functions test"
(cd packages/shared && flutter test); (cd packages/parent_app && flutter test)
# Apps against local emulators:
npx firebase-tools@14 emulators:start --only auth,firestore,functions
flutter run --dart-define=USE_FIREBASE_EMULATOR=true   # in each app folder
```

Run the final `flutter run` command from `packages/parent_app` and `packages/child_app` in separate terminals while the emulators are running. On the Android emulator, the apps use `10.0.2.2` as the host; debug builds allow cleartext HTTP only to emulator hosts (`10.0.2.2`, `localhost`, `127.0.0.1`). Release builds do not include that exception.

The report verified the rules and report tests, shared and parent Flutter tests, and the parent-to-child flow on an Android emulator. Release APKs were built but not launched; run release builds on a phone before shipping.

---

## 🚢 Deployment

### Building Release APKs

```bash
(cd packages/parent_app && flutter build apk --release --target-platform android-arm64)
(cd packages/child_app && flutter build apk --release --target-platform android-arm64)
```

The APKs will be generated at:
- `packages/parent_app/build/app/outputs/flutter-apk/app-release.apk`
- `packages/child_app/build/app/outputs/flutter-apk/app-release.apk`

### Building App Bundles (for Play Store)

```bash
(cd packages/parent_app && flutter build appbundle --release)
(cd packages/child_app && flutter build appbundle --release)
```

### Sideloading APKs

> [!WARNING]
> Sideloading means installing an app outside the Play Store. It needs "Install unknown apps" turned on, which you should turn off again afterwards.

1. **Enable "Install from Unknown Sources"** on the target Android device:
   - Go to **Settings → Security → Unknown Sources** (or **Settings → Apps → Special access → Install unknown apps**)
   - Enable for your file manager or browser

2. **Transfer the APK** to the device via:
   - USB cable
   - Google Drive
   - ADB: `adb install app-release.apk`

3. **Open the APK** on the device and follow the installation prompts

4. **Grant Required Permissions** after installation (especially for the child app — see [Android Permissions](#-android-permissions))

### Release Signing

Both apps already read release signing from their own gitignored `android/key.properties`. Keep each upload keystore **outside the repo** and point to it with an absolute path. For example, create `packages/parent_app/android/key.properties` and `packages/child_app/android/key.properties` with the appropriate values:

```properties
storeFile=/absolute/path/to/upload-keystore.jks
storePassword=your-store-password
keyAlias=your-upload-key-alias
keyPassword=your-key-password
```

When `key.properties` is absent, a release APK falls back to the debug key so it can build locally. That APK is not signed for distribution. Release APKs built with the maintainer's upload keys have not yet been launched on a phone; test one before shipping.

---

## 🔒 Privacy & Ethics

StudyGuardian AI is designed with a **privacy-first philosophy**:

### Data Collection Principles

- **Minimal Data Collection:** App usage summaries and device status are collected — no message content, browsing history, or personal communications are accessed
- **On-Device Processing:** Usage categorization and study detection happen locally on the child's device before syncing summaries
- **Firebase Storage:** Synced data is stored in your configured Firebase project; push notifications use Firebase Cloud Messaging
- **Family-Scoped Access:** Only authenticated family members can access monitoring data

### Transparency

- **Visible Monitoring:** The child app displays a persistent notification indicating that monitoring is active — there is no hidden surveillance
- **Child Awareness:** The child app shows its study time, device status and sync status
- **Open Source:** The complete source code is available for inspection

### Ethical Use Guidelines

> [!TIP]
> **Do**
> - ✅ **DO** use to encourage healthy screen time habits
> - ✅ **DO** use to celebrate study achievements together
> - ✅ **DO** discuss monitoring openly with your children
> - ✅ **DO** use insights to have constructive conversations

> [!CAUTION]
> **Don't**
> - ❌ **DON'T** use as a covert surveillance tool
> - ❌ **DON'T** use to punish based on usage data
> - ❌ **DON'T** collect data without the child's knowledge

---

## 🔧 Troubleshooting

### Common Issues

Click a problem to see its cause and fix.

<details>
<summary><b>Child app stops collecting data in the background</b></summary>

**Cause:** Android battery optimization is killing the foreground service.

**Solution:**
1. Go to **Settings → Battery → Battery Optimization**
2. Find **StudyGuardian Child** and select **"Don't optimize"**
3. On some OEMs (Xiaomi, Huawei, Samsung), additional steps may be needed:
   - Xiaomi: **Settings → Battery → App battery saver → StudyGuardian → No restrictions**
   - Huawei: **Settings → Battery → Launch → StudyGuardian → Manage manually → Enable all**
   - Samsung: **Settings → Battery → Background usage limits → Never sleeping apps → Add StudyGuardian**

</details>

<details>
<summary><b>Usage data is not showing on the parent dashboard</b></summary>

**Cause:** UsageStats permission not granted on the child device.

**Solution:**
1. On the child device, go to **Settings → Apps → Special access → Usage access**
2. Find **StudyGuardian Child** and enable it
3. Restart the child app

</details>

<details>
<summary><b>Firebase connection errors</b></summary>

**Cause:** Incorrect `google-services.json` or missing Firebase configuration.

**Solution:**
1. Verify each app's `android/app/google-services.json` has the correct project ID and its release and debug package names; replace the child placeholder
2. Ensure Firestore is enabled, with Anonymous and Email/Password sign-in enabled in Auth
3. Check that rules and indexes are deployed from the repo root: `firebase deploy --only firestore:rules,firestore:indexes`

</details>

<details>
<summary><b>Build fails with "Execution failed for task ':app:processDebugGoogleServices'"</b></summary>

**Cause:** Missing or malformed `google-services.json`.

**Solution:**
1. Download a fresh `google-services.json` from Firebase Console
2. Place it in the correct `android/app/` directory
3. Run `flutter clean && flutter pub get`

</details>

<details>
<summary><b>Notifications not received on parent device</b></summary>

**Cause:** FCM token not registered or notification permissions not granted.

**Solution:**
1. Ensure **POST_NOTIFICATIONS** permission is granted on Android 13+
2. Check that the device has Google Play Services installed
3. Verify FCM is enabled in the Firebase Console
4. Check Firestore for the notification document and Cloud Functions logs; push delivery has not yet been verified on a real device

</details>

<details>
<summary><b>Gradle build errors after updating Flutter</b></summary>

**Cause:** Gradle/AGP version incompatibility.

**Solution:**
```bash
cd android
./gradlew clean
cd ..
flutter clean
flutter pub get
flutter build apk
```

</details>

---

## 📄 License

<details>
<summary>MIT License (click to open)</summary>

```
MIT License

Copyright (c) 2025 StudyGuardian AI

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

</details>
