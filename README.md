# Jeeves

A productivity-focused todos app for mobile, web, and desktop.

## Architecture

- **Frontend:** Flutter (mobile + web + desktop)
- **Backend:** FastAPI (Python, async)
- **Sync:** the minimal sync server — a content-blind, append-only op log per Workspace, replicated device to device (ADR-0026)
- **Database:** PostgreSQL

## Mono-repo layout

```
jeeves/
├── app/          # Flutter app (mobile + web + desktop)
├── backend/      # FastAPI service
├── infra/        # Docker Compose, deployment configs
├── .github/
│   └── workflows/
└── README.md
```

## Getting started

See each subdirectory for setup instructions:

- [`app/README.md`](app/README.md) — Flutter app
- [`backend/README.md`](backend/README.md) — FastAPI backend
- [`infra/README.md`](infra/README.md) — Local dev infrastructure

## Running on a Mac

You need macOS 12.0 or later and Xcode. From the repository root:

```sh
make setup
make macos-release
```

`make macos-release` uses the live server, so it signs in to your real account.
`make macos` is the debug build and expects a server on `localhost` (`make
backend`). It opens "Jeeves dev", with its own data and sign-in, and can stay
open beside the real app.

The app works offline, without an account. To sync, create an account or sign in
with email and password; an account made with a Solana wallet cannot sign in on
a Mac. After a rebuild, macOS asks for your login password to let Jeeves read
its saved items: choose "Always Allow".

### Install Jeeves on a Mac

Download the newest development build from
<https://github.com/TMaYaD/Jeeves-dev-builds/releases/latest> (macOS 12.0 or
later, Intel or Apple silicon). It is the real app, with your real data, not the
"Jeeves dev" debug app above.

1. Unzip the file and move Jeeves to Applications **before** opening it.
2. The app is not signed with an Apple certificate, so macOS blocks the first
   opening. Up to macOS 14, right-click the app and choose Open. From macOS 15,
   try to open it, then choose System Settings → Privacy & Security → Open
   Anyway.
3. To update, quit Jeeves and replace the app in Applications. If macOS then asks
   for your login password, choose "Always Allow".

Or build it yourself. After `make setup`:

```sh
cd app && flutter build macos --release
```

Copy `app/build/macos/Build/Products/Release/Jeeves.app` to Applications. It runs
there, or on another Mac, without Flutter or Xcode; approve the first opening of
a copy that was downloaded or sent by AirDrop as above. To sign and notarise it,
see [`docs/RELEASES.md`](docs/RELEASES.md#mac-app-a-distributable-build).

To share text, links and images into Jeeves from other apps, switch it on in the Share menu:
open Jeeves once, then choose Share → Edit Extensions, or System Settings → General → Login
Items & Extensions → Sharing (on macOS 12, System Preferences → Extensions → Share Menu).

On any main list screen, ⌘K or `/` opens Search and ⌘N opens Capture, and the menu bar lists both (Edit → Search, File → New Capture).

## Running on Windows

You need:

- 64-bit Windows 10, version 1903 or later;
- Visual Studio 2022 with the "Desktop development with C++" workload **and** its
  "C++ ATL" component;
- Git for Windows and GNU Make;
- Developer Mode switched on, which Flutter needs to build plugins.

From Git Bash, at the repository root, run **one** of:

```sh
make windows-release
make windows
```

`make windows-release` uses the live server, so it signs in to your real account.
`make windows` is the debug build and expects a server on `localhost` (`make
backend`). Both share one data folder and one saved sign-in, so do not switch
between them. Only one copy of Jeeves runs at a time.

The first build needs the internet. Jeeves then works offline, without an
account, and keeps its data in `%APPDATA%\loonyb.in\Jeeves`. To sync, create an
account or sign in with email and password; an account made with a Solana wallet
cannot sign in on Windows. Reminders appear as Windows notifications. Import and
export are not supported on Windows yet. Jeeves cannot show your calendar on
Windows ([why](https://github.com/TMaYaD/Jeeves/issues/1497)).

## Running on Linux

You need these packages. On Ubuntu 24.04 (other distributions name them
differently):

```sh
sudo apt-get install git make clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev
```

To sign in you also need a keyring that serves the Secret Service, such as GNOME
Keyring or KWallet.

You also need Flutter, in the version `app/.fvmrc` names. From the repository
root:

```sh
make linux
```

The first build needs the internet. Jeeves then works offline, without an
account, and keeps its data in `~/.local/share/loonyb.in.jeeves`. To sync, create
an account or sign in with email and password; an account made with a Solana
wallet cannot sign in on Linux. Reminders appear as desktop notifications while
Jeeves is running. Import and export are not supported on Linux yet.

Tokens and keys are kept in your keyring. Once it is unlocked, any program you run
can read them. A keyring with a blank password, common with automatic login, is
stored unencrypted, and Jeeves cannot detect that.

`make linux` talks to a server on this machine and shares its data and keyring
with `make linux-release`, which talks to the live one. Do not run `make linux` on
a machine signed in to a real account.

Only one copy runs at a time: close Jeeves before `make linux`, or the open
window comes forward and the command ends.

## Testing Builds on Android

Every PR against `master` that touches `app/` automatically produces a profile APK of the dev flavor, uploaded to Firebase App Distribution. The GitHub check **PR APK Build** on the PR reflects build success or failure.

That APK is shrunk by the code shrinker, with the same keep rules as the release build, so a fault the shrinker causes shows up in the build you install and not only in the one that ships.

### QA tester group

The `qa` tester group currently includes:

- `apps@loonyb.in`

To add a new tester, add their email to the `qa` group in the Firebase App Distribution console.

### First-time setup

When added to the `qa` group, Firebase sends an invitation email to the tester's address. Open that email **on the Android device** and follow the link — it installs the Firebase App Tester app and accepts the invitation in one step. Do not install App Tester from the Play Store directly; the invitation link is required to associate the device with the tester account.

### Finding a build for a PR

Open the Firebase App Tester app. Each build is labeled with the PR number, title, branch, and short commit SHA. Find the entry matching the PR number you want and tap **Download**. Subsequent pushes to the same PR produce a new build that appears at the top of the list.

Re-pushes to the same PR cancel any in-progress build and produce a fresh one.

## Legacy

The `master` branch contains the legacy Pylons prototype and is archived in place.
