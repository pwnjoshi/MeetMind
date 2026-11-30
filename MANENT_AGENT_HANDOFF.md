# Manent development and deployment handoff

This handoff records the work from the initial MeetMind launch crash through the current Manent build. It is dated 19 November 2026. Treat the worktree, CI results, installer output, and device behavior as authoritative when resuming.

## Current state

| Item | Value |
|---|---|
| Windows workspace | the local clone of this repository |
| Repository | https://github.com/pwnjoshi/MeetMind |
| Working branch | `main` (work is committed straight to main) |
| Pull request | https://github.com/pwnjoshi/MeetMind/pull/3, merged |
| Latest local application commit at this checkpoint | 3a5fd13, separate transcript and media pages in the meeting record |
| Latest downloaded IPA at this checkpoint | build/Manent-2cdf509.ipa, package validation passed |
| Matching GitHub run | https://github.com/pwnjoshi/MeetMind/actions/runs/44518653032, IPA published, XCTest in progress when checked. Inspect the run for its final outcome. |
| Latest user-confirmed install | build/Manent-9f5a62b.ipa, sideloaded from Windows. The user confirmed Manent opens. A USB launch also remained alive about a minute. |
| Test device | iPhone 15 |
| Installed app bundle identifier | `com.meetmind.app` plus the signing team suffix; read it from the device's installed app list |
| Xcode target, scheme, source bundle ID | MeetMind, MeetMind, com.meetmind.app |
| App display name | Manent |

The latest IPA is newer than the last confirmed installation. The source target and binary retain the historical MeetMind name. A common CFBundleVersion across artifacts means the version number alone cannot identify the installed commit.

The downloaded IPA for PR head `2cdf509` embeds merge checkout `d3b58b39db1f939031c3d3701afd52226c752223`. This matched the remote PR merge reference when checked. Installation of this particular IPA still needs confirmation.

Post-meeting changes through `3a5fd13` include persistent transcript and speaker corrections, editable meeting titles, separate transcript and media pages, a meeting-specific Vidur page with playable citations, attendance in shared minutes, and native sharing confirmation. Simulator fixtures now cover speaker review, draft minutes and finalized minutes. Check the resulting images and any crash reports before declaring those screens verified. The IPA for `2cdf509` predates the latest navigation and export changes.

Commit `3694c69` adds build provenance. The package-validated `build/Manent-3694c69.ipa` from run 44510210490 contains checkout commit `959bd3bb4db867d8915e24bae5b810df5ad2a42a`, verified against `refs/pull/3/merge`. GitHub reports the PR head as `3694c69`, while the IPA records the actual merged checkout. Compare the USB storage check against the IPA's `ManentBuildCommit` value after installation. That device check is still pending. Earlier builds may report no commit.

## Product decisions and design sources

- Manent is account-free and local-only. The profile is local. Use Continue and Not Now on Welcome. Apple and email sign-in, account deletion, and remote assignment approval in prototype examples conflict with that decision. Explicit share/export and system integrations are user-initiated. Downloads fetch model files. Meeting audio and transcripts stay on the iPhone.
- Use the user's screenshots where they specify a revised design. Use the Figma prototype for navigation and remaining screens. The native app should use stable iOS controls, accessibility, safe areas, and system navigation.
- [Figma design canvas](https://www.figma.com/design/Tar6q6zhuhMDIOBlSKzkdI/Manent?node-id=161-552) and [prototype starting point](https://www.figma.com/proto/Tar6q6zhuhMDIOBlSKzkdI/Manent?node-id=1797-12&page-id=161%3A552&starting-point-node-id=1797%3A12).
- [Prototype inventory](MANENT_PROTOTYPE_INVENTORY.md) contains frame IDs and the navigation contract. Use it to recover the exact frames. It is an inventory and interaction reference. Each screen still needs a runtime comparison and verification.
- The core path is onboarding to Meetings, then Quick Meet, Schedule, or Import from the plus menu. The profile button pushes Settings. Search is its own native tab. Recording × confirms deletion and Stop confirms saving. Finishing opens the canonical meeting record. That record handles transcription, speaker review, draft minutes, and finalization.

## What changed, in order

### 1. Launch recovery and local capture

- The original Sideloadly install ran once during onboarding, then returned to Home. The iPhone report showed a main-thread SwiftData SIGTRAP in ActionItemsViewModel.fetchActionItems during MainTabView construction. The report pointed to app code after iOS launched it. It supplied no proof that signing caused the initial crash.
- The launch repair and recording stabilization landed in PR 1. This included persistence and relaunch work, capture lifecycle and save recovery, account-free onboarding, persistent recording notes and photos, simulator diagnostics, and Reminders sync completion. The user confirmed that Build 2 opened after an in-place update.
- Project verification, native XCTest, simulator launch checks, and IPA validation became part of the release process. CI now publishes the IPA, symbol files, test diagnostics, and available simulator captures.

### 2. Offline engines and qualification

- OfflineEngineKit integrates pinned local inference dependencies. Saved audio uses multilingual Whisper/WhisperKit for recognition and FluidAudio for speaker diarization. Vidur uses local Qwen models via llama.cpp. Settings → Vidur exposes the compact 1.7B and 4B options. The compact model is the default in the checked source.
- Added on-device model management, verification and resumable downloads, memory checks, checkpoint recovery, token-bounded analysis chunks, source quotes with timestamps, and explicit review before accepting inferred action items. Discussion and unresolved points should stay in minutes. Suggested owners and due dates require review.
- Improved speaker stability and Hindi–English handling. Live captions use the available on-device recognizer and are provisional. The saved recording goes through a separate final transcription. Hindi + English uses Hindi as the multilingual decoder anchor, English uses English, and Automatic detection passes through without a forced language as of 7a5b90d.
- Final transcription and diarization can overlap when device conditions allow. Minutes generation uses checkpoints and bounded chunks. Earlier requests to process speaker/audio batches continuously during capture still need end-to-end implementation and measurement evidence. Existing overlap concerns the saved audio pipeline.

### 3. Native UI and the Manent prototype

- Added the Manent app name and icon, purple palette, local onboarding and animated illustrations, native Meetings and Actions tabs, empty and populated meeting states, dedicated Search, and settings as a pushed page. Settings includes an editable local profile/photo and model preferences.
- Added and refined the native create menu, meeting scheduling, title and agenda editing, import date and series selection, local series timeline, new occurrences and renaming, and discard protection for unsaved setup edits.
- Refined microphone checking, sample playback and route display. Refined dark full-screen recording, recording and pause states, waveform, transcript visibility, photo and note tools, timestamped bookmarks, finish confirmation and delete confirmation. Simulator fixtures cover several recording and microphone visual states.
- Updated Actions with assignment segments and review flows. Some prototype-only remote approval and delivery flows remain deliberately outside the current account-free implementation. Use the frame inventory and inspect the actual controls before claiming parity.

### 4. Canonical post-meeting record

- Retired the obsolete Summary/Transcript/Action Items cockpit from the normal recording and import routes. Reopening a saved unfinished meeting leads to the same meeting record. That record uses Minutes, Actions and Decisions, plus the separate Transcript and audio entry and a native options menu.
- Added speaker review and sample playback, speaker naming, attendance, follow-up scheduling, decision detail/editing, supporting transcript quotes and playback, editable minutes, and local export. Agenda and attendance persist and feed exports. Evidence on edited decisions was matched by saved wording at implementation time, so recheck preservation after editing.
- Draft minutes use a single document surface with agenda, present/absent participants, discussion, decisions and accepted action items. Finalize minutes marks the draft as finalized. The Meetings list distinguishes processing, speaker review, draft and final states.
- Transcript edits before minutes generation are passed into the local analysis engine. A transcript hash invalidates stale checkpoints after edits, and the reviewed transcript path skips repeating ASR and diarization. A native regression test passed in run 44489783502. This gives the user a correction path. Real Hinglish quality still requires measurement.
- Progress distinguishes model preparation, transcription, speaker detection, minutes generation and saving. Keep in Background queues on-device work. iOS decides when to run it. Queued meetings offer Process Now to take over in the foreground. Completion sends a local notification when permitted, and a tap should open the matching meeting. The notification delivery and route still need a real background test.

## Build the IPA on GitHub Actions

Windows is the editing, artifact download, signing and device-test host. The native compilation happens on GitHub's macOS runner using Xcode. The workflow is [.github/workflows/build_ios.yml](.github/workflows/build_ios.yml), displayed as **Build iOS App (.IPA)**.

1. In the workspace, inspect the branch, changes and commit. Run static verification before pushing.

   ```powershell
   Set-Location '<path to your clone>'
   git status -sb
   git log -5 --oneline
   git diff --check
   python -X utf8 Scripts/verify_project.py
   python -m unittest discover -s Scripts -p test_evaluate_offline.py
   ```

2. Commit intended source changes on `main` and push with `git push origin main`, which triggers the workflow. To rebuild without a new commit, use **Actions → Build iOS App (.IPA) → Run workflow**. Verify the run's source commit against `git rev-parse HEAD`. New runs on the same branch can cancel older runs, including simulator tests. Avoid unnecessary pushes while qualifying a build.
3. CI checks out the source on macos-latest, restores pinned runtime/Swift caches, prepares the llama runtime via Scripts/prepare_llama.sh, records the Xcode environment, and makes a public synthetic audio fixture. It runs `swift test --package-path OfflineEngineKit` before the device build.
4. The workflow runs the following native Release build with signing off.

   ```bash
   xcodebuild build -project MeetMind.xcodeproj -scheme MeetMind \
     -configuration Release -destination 'generic/platform=iOS' \
     -derivedDataPath ./build/DerivedData \
     CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO \
     CODE_SIGNING_ALLOWED=NO CODE_SIGN_STYLE=Manual
   ```

   The result is `build/DerivedData/Build/Products/Release-iphoneos/MeetMind.app`. The workflow validates the compiled Info.plist, copies the app beneath `Payload/`, and zips that directory as `MeetMind.ipa`. GitHub publishes it under **MeetMind-iOS-Unsigned-Requires-Resigning**. A Mac with Xcode can run the same steps locally using the workflow as the recipe. Windows does not run xcodebuild in this process.
5. CI also uploads release dSYMs, runs XCTest on an iPhone simulator, captures available smoke-test screenshots and launch logs, and uploads the test result bundle. The IPA is uploaded **before** those simulator checks. Verify the state of the actual steps even when the IPA already exists. Exit code 65 alone is generic. Inspect the first failing Xcode diagnostic or XCTest failure. Use the dSYM from the same binary when symbolizing a crash.
6. Download the artifact ZIP from the matching run's **Artifacts** section and extract `MeetMind.ipa`. Rename the extracted file locally by commit so it is easy to select the correct artifact, for example `build/Manent-0bb16db.ipa`.

   ```powershell
   Expand-Archive -LiteralPath 'build/MeetMind-iOS-Unsigned-Requires-Resigning.zip' -DestinationPath 'build/download-0bb16db'
   Copy-Item -LiteralPath 'build/download-0bb16db/MeetMind.ipa' -Destination 'build/Manent-0bb16db.ipa'
   python Scripts/validate_ipa.py build/Manent-0bb16db.ipa
   Get-FileHash -Algorithm SHA256 build/Manent-0bb16db.ipa
   ```

   For automated downloads in this workspace, prior agents used the GitHub REST run, jobs and artifacts endpoints with the existing Git credential helper. Use a configured GitHub CLI session or an authenticated browser when available. Never print credential-helper output or place a token in the guide. Save the IPA, ZIP, logs and screenshots under ignored build storage. Package validation checks declarations and embedded assets. It does not sign the app or prove install, launch, or UI behavior.

## Sign and install on the iPhone 15

1. Connect the iPhone by USB, unlock it, and ensure the paired Windows host can see it. Handle any device trust, Developer Mode, Apple ID verification or account prompts directly on the user side as required.
2. Open **Sideloadly** on Windows. Click the IPA icon, select the exact `build/Manent-<commit>.ipa`, and confirm the filename in the app. Select the iPhone shown with USB connectivity.
3. Reuse the same signing account and the same effective bundle identifier as the previous Manent install. An update under the existing identity preserves the app container. A changed identity can create a second app. Keep the existing app installed and avoid resetting it as a first troubleshooting step.
4. Click **Start**. Sideloadly signs/provisions the unsigned artifact and transfers it to the iPhone. Wait for **Done** or capture the exact error. Open **Manent** from the device home screen and verify that a screen unique to the updated commit is present. Successful signing does not prove that the app launched or that its store opened.
5. Windows UI automation repeatedly failed to focus or edit the modal filename field. If Sideloadly still shows an older filename, select the IPA manually. That handoff succeeded for earlier builds. USB alone cannot install the unsigned GitHub IPA without signing.

## Verify on the device

These commands assume the existing USB tooling in `build/device-tools`. The devices command can print identifying information. Share only the minimum outcome in external reports.

```powershell
& build/device-tools/Scripts/pymobiledevice3.exe usbmux list
& build/device-tools/Scripts/pymobiledevice3.exe developer dvt launch <installed bundle ID>
& build/device-tools/Scripts/pymobiledevice3.exe developer dvt process-id-for-bundle-id <installed bundle ID>
& build/device-tools/Scripts/python.exe Scripts/device_benchmark.py --storage-check --timeout 45
& build/device-tools/Scripts/python.exe Scripts/device_benchmark.py --pipeline-check --timeout 240
```

The storage check verifies the real store opens. The pipeline check uses the public synthetic clip bundled by CI and reports stages without reading private recordings. Earlier iPhone runs produced two transcript segments containing the expected words, ran speaker detection and analysis, and finished with zero tasks. This verified the pipeline wiring for the fixture. It did not establish speaker-label accuracy or action extraction quality. Real recordings should be reviewed on the phone without copying the audio or transcript off it.

If a USB launch fails, check the app bundle ID with the device's installed app list, confirm Sideloadly completion, and try opening the app on the device. The phone previously rejected a USB launch even though it could later open Manent. Look for a fresh report with `pymobiledevice3 crash ls` and compare the report timestamp and binary identity before diagnosing a new crash. An older crash report is evidence for that older run.

## Remaining work and acceptance checks

- Install and identify the latest commit on the iPhone. Record the exact IPA, run, signing result and phone behavior. Check the latest CI run to terminal state.
- Walk the Figma inventory against actual SwiftUI screens on simulator and on iPhone. Record the screen, variant, entry action, expected presentation, observed behavior, and missing work. Pay special attention to Minutes Studio/document format, series comparison, sharing variants, and prototype states requiring a local equivalent. The current Document format button opens existing export options.
- Test Quick Meet, microphone check, pause/resume, several distinct bookmarks, note/photo attachment, cancel/delete and save. Check the full-screen recording layout and scroll only the transcript. Test Schedule and Import with series and dates.
- Use a disposable synthetic meeting to check **Keep in Background**, queued vs active stage, **Process Now**, reopening during processing, persistence across launch, notification delivery and correct destination after tapping. Measure elapsed time by phase. Confirm setup/download behavior and recoverable interruptions.
- Use a known Hindi–English meeting clip with identifiable speaker turns and an explicit commitment. Check recognition, script choice, speaker over-splitting, task owner/date support, source quotes, transcript corrections, and final minutes. Validate Automatic detection separately from the default Hindi + English mode. Compare measurements on iPhone 15 before switching engines or models.
- Check Draft → Finalized, corrected transcript → regenerated minutes, decision editing and supporting audio, task review, follow-up scheduling, and export contents. Confirm notification and playback from completed meetings. Review remaining screens before claiming full parity or closing the user goal.

The complete goal remains open. Passing CI, a package check, and a synthetic run cover different parts of it. Use [the prototype inventory](MANENT_PROTOTYPE_INVENTORY.md), `git log --oneline --all`, and the current build artifacts to pick up the remaining work.
