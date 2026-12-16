# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Echo is a macOS menu bar application that provides speech-to-text transcription with automatic pasting. Users press Option+Space to record, and transcribed text is automatically pasted into the active application.

**Key Technologies:**
- Swift 5.0 with SwiftUI
- macOS 15.0+ native application
- MVVM architecture pattern
- Combine framework for reactive programming
- AVFoundation for audio recording
- Groq API (Whisper) and OpenRouter (MAI-Transcribe-2 and 2.5) for speech-to-text
- Optional live transcription while recording: ElevenLabs Scribe v3 Live or v2 Realtime, through
  OpenRouter's realtime API (alpha) or ElevenLabs directly
- Groq (GPT OSS 20B) or OpenRouter (Gemini 3.5 Flash-Lite) for post-processing
- Claude on Anthropic's API or through OpenRouter (or GPT OSS 120B on Groq) for the assistant features: writing, drafts, agents and prompt tuning
- Sparkle framework for automatic updates
- SQLite for transcription history storage

## Build Commands

```bash
# Build the app
xcodebuild -scheme Echo -configuration Debug build

# Build for release
xcodebuild -scheme Echo -configuration Release build

# Run tests
xcodebuild -scheme Echo test

# Clean build
xcodebuild -scheme Echo clean

# Build and run in Xcode (preferred for development)
open Echo.xcodeproj
```

## Build Validation

After any set of changes, validate builds:

```bash
# Validate Debug build
xcodebuild -scheme Echo -configuration Debug build | grep -E "(error|warning)"

# Validate Release build
xcodebuild -scheme Echo -configuration Release build | grep -E "(error|warning)"

# Run all tests
xcodebuild -scheme Echo test

# Check for zero errors and warnings in output
``` 

## Diagnostic Logs

Use the in-app route first:

1. Open Echo (menu bar › Open Echo, or ⌘,) and go to Settings › General.
2. Click **Open Logs Folder**.
3. Inspect the newest files in that folder.

Log files:
- `echo-YYYY-MM-DD.log` - persisted `LoggingService` warning/error entries.
- `echo-console-YYYY-MM-DD.log` - mirrored stdout/stderr from the app process, including
  raw `print()` output and framework/CoreAudio diagnostics such as `throwing -10877`,
  `HALC_ProxyIOContext`, and `HALB_IOThread` lines.

Filesystem fallbacks:
```bash
# Development build
open "$HOME/Library/Application Support/io.littlecove.echo.dev/logs"

# Release build
open "$HOME/Library/Application Support/io.littlecove.echo/logs"

# Echo 0.0.7 and earlier, which ran in the sandbox
open "$HOME/Library/Containers/io.littlecove.echo/Data/Library/Application Support/Echo/logs"
```

When learning from edits records nothing, look for `[EditObserver] Pasted text not followed` in
the console log: it says why, never what the text was.

When debugging audio/Bluetooth recording failures, ask the user to restart Echo, reproduce
the failure once, then collect the newest `echo-console-YYYY-MM-DD.log`. Console capture is
started at app launch by `LoggingService.shared.startConsoleCapture()`.

## Testing

The project uses **Swift Testing framework** (Apple's modern testing framework introduced in Swift 5.9+). Tests are implemented for core logic and state management.

### Test Structure

**Test Targets:**
- `EchoTests` - Unit tests for business logic and state management
- `EchoUITests` - UI tests (not yet implemented)

**Current Test Coverage:**
- `UnifiedAudioEngineTests.swift` - Comprehensive tests for the audio engine
  - Error enum descriptions and LocalizedError conformance
  - Sound type enum validation
  - State management (singleton, recording state, invalid inputs)
  - Buffer calculation logic (frame capacity, safety margins)
  - File cleanup operations
  - Thread safety validation (basic concurrent access)
  - Audio format validation (16kHz mono PCM)
  - Level monitoring calculations (RMS to dB conversion, normalization)

**Setup Instructions:**
See `EchoTests/README.md` for detailed setup instructions for adding the test target to Xcode.

### Running Tests

**Command Line:**
```bash
# Run all tests
xcodebuild -scheme Echo test

# Run with code coverage
xcodebuild -scheme Echo test -enableCodeCoverage YES

# Run specific test suite
xcodebuild -scheme Echo test -only-testing:EchoTests/UnifiedAudioEngineTests
```

**Xcode:**
- Press `Cmd + U` to run all tests
- Click the diamond icon next to individual tests to run them
- View results in Test Navigator (`Cmd + 6`)

### Testing Limitations

The current tests focus on **testable logic without hardware dependencies**:

✅ **What IS Tested:**
- Pure logic (calculations, state management, error handling)
- Public API behavior (error cases, state validation)
- Thread safety at a basic level

❌ **What is NOT Tested** (requires hardware/mocking):
- Actual audio recording/playback with AVAudioEngine
- Microphone permission flows
- Audio tap callbacks (run on separate threads)
- Real-time format conversion
- Bluetooth device switching
- Live audio level monitoring accuracy

### Future Testing Improvements

To test hardware-dependent features, the codebase would need:
1. **Protocol-based dependency injection** for AVAudioEngine
2. **Mock implementations** of audio components
3. **Integration test environment** with microphone permissions
4. **UI tests** for end-to-end recording workflows

### Adding New Tests

Follow the Swift Testing framework conventions:

```swift
import Testing
@testable import Echo

@MainActor
@Suite("My Test Suite")
struct MyTests {
  @Test("Description of what this tests")
  func myTest() async throws {
    #expect(actualValue == expectedValue)
  }
}
```

Run tests with Cmd+U in Xcode or `xcodebuild -scheme Echo test`.

## Architecture

The codebase follows MVVM pattern with clear separation:

1. **Models/** - Core business logic and data structures
   - `AppState.swift` - Central state management with recording states:
     - `idle` - Ready to record
     - `initiatingRecording` - Requesting microphone permission
     - `recording` - Actively recording audio
     - `processing` - Sending to Groq API
     - `postProcessing` - Running LLM post-processing on transcribed text
     - `inserted` - Text pasted successfully
     - `cancelled` - Recording cancelled by user
     - `confirmingCancel` - Showing cancellation confirmation dialog
     - `error` - Error occurred with message
   - `AudioRecorder.swift` - AVAudioRecorder wrapper for 16kHz mono WAV capture
   - `TranscriptionResult.swift` - Groq API response models
   - `Profile.swift` - User profile system for different recording configurations
   - `TranscriptionHistory.swift` - SQLite-backed history storage models
   - `ChatCompletionModels.swift` - LLM post-processing API models
   - `DictationStatistics.swift` - `StatisticsSummary`, which works out everything Home and its statistics show from history rows
   - `APICost.swift` - What each request cost and why (`CostPurpose`), the price tables (`SpeechPrice`, `TokenPrice`), and `CostEstimate` for dictations from before costs were recorded
   - `CostSummary.swift` - The cost figures Home and its statistics show
   - `ProfileSummary.swift` - The line under each profile in the Profiles list, and what the editor's closed Advanced settings lists
   - `ScreenContext.swift` - What was on screen in the app being dictated into, and how it is laid out for a prompt
   - `AssistantModelOption.swift` - Models for writing, agents and prompt tuning (Claude on Anthropic or through OpenRouter, GPT OSS 120B on Groq), and which provider each is reached through (`routes`)
   - `AssistantRecords.swift` - `PromptTuningRun` and `AgentTask`, the rows behind prompt tuning and the Agents window
   - `DictationLatency.swift` - A dictation's waits from the shortcut to the paste, on one monotonic clock (`MonotonicClock`)
   - `LiveTranscription.swift` - Live models and routes, a profile's `LiveTranscriptionConfig`, `TranscriptionChoice` (the profile editor's one model list: live models and upload models; a live choice keeps the upload model as its fallback), and the Scribe realtime messages (`ScribeProtocol`, `ScribeEvent`, `ScribeTranscript`)

2. **ViewModels/** - Orchestration and business logic
   - `TranscriptionViewModel.swift` - Main workflow controller that coordinates recording, API calls, and pasting
   - `ProfileEditing.swift` - The profile open on the Profiles page: saves changes half a second after the last one, keeps the old value of a name, prompt or shortcut that is not allowed, and follows changes made elsewhere (prompt tuning, a new default)

3. **Views/** - SwiftUI interfaces
   - `OverlayView.swift` - Floating status window (300x60 with padding for animations)
   - `MainWindowView.swift` - The main window (menu bar › Open Echo, ⌘,): a sidebar with Home, Profiles and History, and Settings pinned at the bottom. `MainWindowModel.shared` holds the page and the Settings tab, so other code can open a page (`show`, `showSettings`, `showHistory(selecting:)`). Pages have no titles, since the sidebar shows where you are. Also the shared page pieces (`pageHeaderRow`, `formHeaderRow`, `mainCard`, `MainPageLayout`)
   - `HomeView.swift` - Home: stat tiles (with the cost), dictations per day or week, the three latest dictations, and the rest of the statistics under Details
   - `SettingsView.swift` - The Settings page's sections (General, Providers, Shortcuts, Sound, History, Permissions, About), shown behind a native segmented control in the main window, and shared helpers such as `SettingsCaption`
   - `ProfilesView.swift` - The Profiles page: a list on the left (context menu for set default, duplicate, enable and delete) and the selected profile's settings on the right, with Advanced settings closed by default. There is no Save button: changes go through `ProfileEditing`
   - `OnboardingView.swift` - First-time setup flow for permissions and API key
   - `HistoryView.swift` - Transcription history browser with search and audio playback
   - `StatisticsView.swift` - The statistics on Home: tiles and activity (`.overview`), then under Details costs, dictation length, responsiveness, and speed and failure rates for transcription and clean-up models (`.details`)
   - `AssistantSettingsView.swift` - Settings › Assistant: learning from edits, writing, drafts and agents (Screen Recording is in Settings › Permissions)
   - `CorrectionsView.swift` - The sheet behind Settings › Assistant › Corrections: each text the user changed after Echo inserted it, opening its History row
   - `ProfileAssistantSections.swift` - Rows the profile editor shares: the transcription model and live fallback, the writing model and instructions, prompt tuning, and the ElevenLabs tidy toggle
   - `DraftPanel.swift` - The floating draft above the recording pill; it never takes focus
   - `NoteWindowController.swift` - Shows an exported note (`note.html`) in a WKWebView window; the page's delete and undo buttons message Echo through the `note` handler
   - `AgentsView.swift` - The Agents window (menu bar › Agents) listing spoken tasks and their results

4. **Services/** - External integrations and utilities
   - `APIClient.swift` - Transcription and chat requests to Groq or OpenRouter, and assistant requests to Anthropic (see `APIProvider`), on one long-lived `URLSession` with per-request timing (`HTTPRequestTiming`)
   - `APIKeyChecker.swift` - Asks a provider whether it accepts a key, with a read that costs nothing (the tick beside each key in Settings › Providers)
   - `LiveTranscriptionSession.swift` - Streams a recording to Scribe while it is made and returns the committed text on stop, or a failure that leaves the upload to run
   - `RecordingFileTailer.swift` - Reads the samples of the WAV AVAudioRecorder is still writing, for live transcription
   - `AnthropicMessages.swift` - Turns an assistant request into Anthropic's Messages API shape and its reply back into a `ChatReply`
   - `GlobalShortcutMonitor.swift` - Push-to-talk mode monitoring (Fn key)
   - `PasteService.swift` - Simulates Cmd+V for auto-pasting
   - `SettingsManager.swift` - UserDefaults for non-sensitive preferences. History and saved audio are on for new installs; `keepEarlierHistoryDefaults` writes the old "off" down for anyone who used Echo before that
   - `KeychainManager.swift` - Secure API key storage in macOS Keychain
   - `TranscriptionService.swift` - Coordinates recording and transcription
   - `UnifiedAudioEngine.swift` - Production-ready audio engine with thread-safe recording/playback (fully tested)
   - `DisplayManager.swift` - Multi-monitor support and overlay positioning
   - `UpdateManager.swift` - Sparkle framework integration for auto-updates
   - `TempFileManager.swift` - Manages temporary audio file cleanup and periodic maintenance
   - `PermissionManager.swift` - Handles microphone and accessibility permissions
   - `LaunchAtLogin.swift` - macOS launch at login functionality
   - `DatabaseService.swift` - SQLite database management for history
   - `HistoryManager.swift` - Transcription history operations and queries
   - `CostRepository.swift` - Stores and reads `api_costs`
   - `ProfilesService.swift` - Profile management and switching
   - `ProfilesRepository.swift` - Profile data persistence
   - `DefaultProfilesProvider.swift` - Built-in profile templates
   - `PostProcessing.swift` - LLM post-processing pipeline
   - `SandboxMove.swift` - Moves files and preferences out of the old sandbox container, once
   - `NotesModeService.swift` - Notes mode: collects transcriptions and screenshots, then exports the note and opens it in `NoteWindowController`
   - `NoteHTMLBuilder.swift` - Renders a note as `note.html` and `note.md`; editing controls only appear when the page finds Echo's `note` message handler
   - `NoteDocument.swift` - An open note: deleting or restoring an entry rewrites its files, then refreshes the cleaned-up text and title
   - `CleanupReviewPrompt.swift` - Instructions a profile's "Copy Instructions" button ("Improve Prompt with an Agent") copies for a coding agent
   - `LongRecordingSplitter.swift` - Cuts recordings over 10 minutes into parts at pauses (uploads are limited to 25 MB)
   - `FailedRecordingStore.swift` - Keeps recordings whose transcription failed, for the menu bar's Retry Failed Recording
   - `SoundManager.swift` - Recording start/complete sounds; renders each next take ahead of time
   - `Cuelume/` - Swift port of [Cuelume](https://github.com/danielwh2/cuelume) (MIT), which
     synthesises the sounds: `CuelumeSynth.swift` (renderer), `CuelumeSound.swift` (model) and the
     generated `CuelumeRecipes.swift`. The licence ships as `Cuelume-LICENSE.txt`, and Settings →
     Sounds and About credit it
   - `AudioStorageManager.swift` - Audio file storage for history playback
   - `AudioPlayerManager.swift` - Audio playback controls for history
   - `ProfileRouter.swift` - `DictationRoute.decide` (notes, draft steer, agent, compose or dictate) and picking a profile from the screen
   - `AccessibilityReader.swift` / `ScreenContextService.swift` - Read the focused window through Accessibility, with an on-device OCR fallback when Screen Recording is already granted
   - `EditObserver.swift` / `EditExtraction.swift` - Watch pasted text for a few minutes and save the user's corrected version to its History row
   - `WordDiff.swift` - The changed words between two texts, for the Corrections list
   - `TextScoring.swift` - Word-level edit distance, tokenised like the benchmark's `fmt_wer`
   - `PromptTuner.swift` - `PromptTuning` (pure rules), `PromptTuner` and `TuningScheduler`: rewrite a clean-up prompt from corrections and keep it only if it scores better on held-out dictations
   - `ComposeService.swift` - `ComposePrompt` and the requests for "Write for me" profiles and drafts
   - `WritingStyleService.swift` - A description of how the user writes, built from History and kept in `writing-style.json`
   - `DraftSession.swift` / `DraftSteer.swift` - The draft shortcut's state, and reading a spoken steer as accept, dismiss or revise
   - `AgentTrigger.swift` - Matches the spoken keyword that turns a dictation into an agent task
   - `AgentService.swift` / `AgentTools.swift` - The agent loop, its tools and `AgentURLPolicy` (public web addresses only)
   - `CodingHandoff.swift` - Where agents send programming tasks, and the links that open Claude and Codex
   - `ShortcutAdvisor.swift` - Suggests free shortcuts for a profile and finds conflicts with Echo's own and macOS's (`CopySymbolicHotKeys`); other apps' shortcuts cannot be read
   - `AssistantRepository.swift` - SQLite storage for tuning runs and agent tasks
   - `AssistantNotifier.swift` - Notifications for finished agent tasks and tuned prompts

5. **Components/** - Reusable UI components
   - `PermissionStatusView.swift` - Permission status indicators
   - `APIKeyField.swift` - A provider key field with its check button and the link to get a key
   - `AudioControlsView.swift` - Audio playback controls for history
   - `ColorPickerView.swift` - Profile color selection interface
   - `IconPickerView.swift` - Profile icon selection interface
   - `OverlayWaveformView.swift` - Real-time audio waveform visualization
   - `ProfileAppearancePalette.swift` - Profile visual customization
   - `ProfileListIconView.swift` - Profile icons in lists
   - `ShortcutRecorderView.swift` - Hotkey recording interface

## Key Implementation Details

### Recording Modes
1. **Toggle Mode** (default): Press Option+Space to start/stop
2. **Push-to-Talk Mode**: Hold Fn key to record, release to stop

### Profile System
Echo supports multiple user profiles with customizable settings:
- **Profile Configuration**: Different hotkeys, models, post-processing settings per profile
- **Visual Customization**: Custom icons and colors for each profile
- **Default Profiles**: Built-in templates for common use cases
- **Profile Switching**: Quick switching via settings or overlay display

### Recording Workflow
Managed by `TranscriptionService` and `TranscriptionViewModel`:
1. User triggers recording → Check API key and permissions
2. Start recording → `AudioRecorder` captures to temporary WAV file
3. Stop recording → Upload audio to the profile model's provider (Groq or OpenRouter)
   - A profile with live transcription streams the growing recording during capture
     (`LiveTranscriptionSession`) and, on stop, commits and waits up to 1.5 s for the final text.
     If the stream fails, times out, or the profile changed, the recording is uploaded as usual.
     Cancelling never falls back or pastes
4. Process response → Extract transcribed text
   - `DictationRoute.decide` then chooses what happens to the words (see Assistant Features); the steps below are the dictate route
5. **Optional Post-Processing** → Run through LLM for enhancement/correction
6. **History Storage** → Save transcription and audio to SQLite database; the cleaned text, profile
   and clean-up model are added to the same row after post-processing
7. Auto-paste → `PasteService` simulates Cmd+V
8. Cleanup → Delete temporary audio file (but preserve history audio)

### Assistant Features
All optional, configured in Settings › Assistant and per profile. They use the models in
`AssistantModelOption`, called through `APIClient.chat` (OpenAI-format tool calls).

Claude has two routes. With an Anthropic key saved it is called on Anthropic's Messages API,
so the API credits in a Claude plan can pay for it; otherwise through OpenRouter. Callers still
build chat completions bodies and `AnthropicMessages` translates them. Three rules hold on that
route, because a reply's thinking blocks are tied to what came before them: an agent's system
message and tool list stay the same for the whole task (the wrap-up request sends
`tool_choice: none` instead of dropping the tools), assistant turns are sent back exactly as
received, and history is only ever appended to.

After transcription, `DictationRoute.decide` picks one route, in this order:
1. **Notes mode** adds to the note as before.
2. **Draft steer**: while a draft is on screen, whatever is said next is about the draft
   (`DraftSteer`: a bare yes pastes, a bare no dismisses, anything else revises).
3. **Agent**: with agents on, a dictation that opens with the keyword (default "Hey Echo",
   `AgentTrigger`) becomes a background task and nothing is pasted. Agents are off by default.
4. **Compose**: a profile in "Write for me" mode treats the words as an instruction and writes the
   text (`ComposeService`), using the screen and the user's writing style.
5. **Dictate**: the usual clean-up and paste. A profile with "Use what is on screen" adds a
   `<screen_context>` block to the system message so names are spelt as they appear there.

- **Learning from edits**: `EditObserver` follows only the pasted text (anchored by the text either
  side of it) and saves `final_text` and `edit_outcome`. It needs History on. `PromptTuner` uses
  those rows for profiles with "Learn from my corrections": it proposes a prompt with the most
  capable model, replays held-out dictations with both prompts, and applies the new one only when
  word errors drop by at least 5% and three words without hurting unedited dictations. Runs are
  kept in `prompt_tuning_runs` and can be undone from the profile.
- **Drafts**: the draft shortcut (off by default, `ctrl+alt+d`) shows a draft reply in
  `DraftPanel`; pressing it again pastes. Nothing is sent on the user's behalf.
- **Agents**: up to 4 at once, 12 model turns each. Tools: the provider's web search (OpenRouter's
  or Anthropic's), `fetch_url`,
  `search_dictations` (off by default), `open_url`, `copy_to_clipboard`, `paste_text`,
  `run_shortcut` (only names listed in settings) and `hand_off_to_coding_agent` (where
  `CodingHandoff` says: Claude or Codex open with the task and project folder filled in, through
  `claude://code/new` or `codex://new`, and wait for the user to send it; or the user's own
  `agent-handoff.sh` in the app's Application Scripts folder runs it and reports back; off by
  default). `AgentURLPolicy`
  refuses loopback, private and link-local addresses, including after DNS and redirects.
- **Screen reading** skips Echo itself, password managers, secure fields and secure input.
- Screen, web and history text is always wrapped and described to the model as data, never as
  instructions. Keep that wording when changing these prompts.

### Latency
- `DictationLatency` follows one dictation: start shortcut → mic ready (and first audio), stop
  shortcut → Cmd+V posted, and stage times (recorder stop, routing, transcription and its HTTP
  phases, live socket/first partial/stop-to-final, context wait, history audio copy, clean-up
  including failed attempts, clipboard-restore and modifier waits, paste). Shortcut times come from
  the event tap (`keyTime`), kept through a stop pressed while the mic is still starting
- Each dictation logs one `Latency:` line (no text, keys or audio). With History on, the figures go
  on its row (schema v11); Home › Details › Responsiveness shows median, p95 and counts
- Stop-to-paste counts only successful dictation pastes: notes, agents, compose, retries,
  cancellations and failed pastes are left out
- Stopping no longer sleeps 100 ms: `AVAudioRecorder.stop()` closes the file, and the stopped
  recorder is kept alive 100 ms in the background (a restart within that time waits for the rest).
  Paste no longer sleeps 100 ms before checking modifiers
- `scripts/latency-probe.swift` checks the realtime protocol and HTTP connection reuse after idle
  gaps with synthetic `say` audio and keys from the environment

### Window Management
Overlay window configuration in `App.swift`:
- Floats above all windows (`NSWindow.Level.mainMenuWindow`)
- Visible on all spaces (`canJoinAllSpaces`)
- Borderless with transparent background
- 300x60 size with 20px horizontal padding for animations
- Automatically repositions to active monitor

The main window (`App.swift`, `MainWindowView`) replaces the old Settings and History windows. The
menu bar menu opens it with **Open Echo** (⌘,); it floats like Settings did, and its size lives
in `Constants.Windows` (960x680, at least 880x560).

### API Integration
**Providers** (`Models/APIProvider.swift`): Groq and OpenRouter, both OpenAI-compatible, and
Anthropic, which serves only the assistant models (it has no speech-to-text). Each
transcription model (`TranscriptionModels.swift`) and post-processing model
(`PostProcessingModelOption.swift`) declares its provider; keys live in the Keychain via
`KeychainManager` (`groq-api-key`, `openrouter-api-key`, `anthropic-api-key`).
- Audio format: 16kHz, 16-bit, mono WAV, multipart form data, `verbose_json` response
- Default transcription model: `whisper-large-v3-turbo` on Groq (or `openai/whisper-large-v3-turbo` on OpenRouter when using an OpenRouter-only setup)
- Whisper Large V3 Turbo, Whisper Large V3, and GPT OSS 20B are offered both directly on Groq and via OpenRouter (pinned to Groq's provider deployment) so Echo can run standalone with just an OpenRouter key
- MAI-Transcribe-2 and 2.5 (OpenRouter) are sent `language=en`; if one fails or stalls, Echo retries once
  with Whisper Turbo (direct Groq when a Groq key is present, otherwise OpenRouter pinned to Groq;
  `TranscriptionService.transcribe`)
- Post-processing: a prompt without `{{TRANSCRIPTION}}` is sent as the system message with the
  transcript as the user message (`PostProcessingPrompt`). Transcripts over 600 words are cleaned
  in sections unless the prompt uses `{{TRANSCRIPTION}}`; a reply cut off at `max_tokens` falls
  back to the raw text
- Temperature: none is sent by default (Gemini 3.5 deprecates it). GPT OSS 20B sets 0 in its
  request options: the provider default raised errors from 6.9% to 8.7% in the benchmark
- Benchmark harness and results: `data/stt-eval/` (git-ignored, local only)

### Automatic Updates
**Sparkle Configuration:**
- Update feed: `https://rkaede.github.io/echo/appcast.xml`
- Public key: `hX7VZOZJ7tkQfO3ewTtWrWlcr7fIeGAcUtOfLJzPzuE=`
- Check interval: 7 days (604800 seconds)
- Version info in Info.plist: `CFBundleShortVersionString` and `CFBundleVersion`
- Automated via `scripts/release.sh` with appcast generation

## Security & Storage

### Data Storage
- **Keychain**: API keys via `KeychainManager` (also `elevenlabs-api-key`, used only for direct
  live transcription)
- **UserDefaults**: Non-sensitive preferences (selected model, onboarding status, profile settings)
- **SQLite Database**: Transcription history via `DatabaseService` and `HistoryManager`
  - Storage location: `DataFolder.url`, `~/Library/Application Support/<bundle id>/`, which also
    holds recordings, notes, failed recordings, the writing style and logs. Development and
    release builds have one each
  - Echo 0.0.7 and earlier ran in the App Sandbox. `SandboxMove` copies the container's files and
    preferences over on the first launch, before anything else runs, and leaves the container as it
    was. `.moved-from-sandbox` in the data folder marks it as done
  - The repositories are separate actors sharing one connection, so it is opened with
    `SQLITE_OPEN_FULLMUTEX`
  - `transcription_history` keeps the raw transcript (`transcribed_text`) and, from schema v8,
    `profile_id`, `post_processed_text` and `post_processing_model`.
    `CleanupReviewPrompt` documents these columns for coding agents, so keep it in step with
    schema changes
  - Schema v9 adds `requested_model` (differs from `model_used` after a fallback),
    `post_processing_time` and `post_processing_failed`, and failed dictations are saved with
    `did_fail = 1` and no text. History, its count and search leave those rows out; Statistics
    reads them through `HistoryRepository.getDictationStats`
  - Schema v10 adds `kind` (`dictation`, `compose`, `draft` or `agent`), `final_text`,
    `edit_outcome` and `screen_context` to `transcription_history`; `mode`,
    `uses_screen_context`, `routing_hint`, `auto_tune` and `compose_instructions` to `profiles`;
    and the tables `prompt_tuning_runs` and `agent_tasks`. For `compose` and `draft` rows
    `post_processed_text` is the text Echo wrote, so Statistics and prompt tuning read only
    `kind = 'dictation'`
  - Schema v11 adds nullable latency columns to `transcription_history` (`mic_ready_latency`,
    `first_audio_latency`, `stop_to_paste_latency`, `input_wireless`, `connection_reused`,
    `transcription_path` of `batch`, `live` or `live_fallback`, and `latency_stages` as JSON
    milliseconds) and `live_transcription` (`route:model[:edit]`, empty for off) to `profiles`.
    Text ElevenLabs tidied is saved with `post_processing_model = 'elevenlabs/transcript-edit'`,
    which clean-up statistics, prompt tuning and `CleanupReviewPrompt` leave out
  - Schema v12 adds `writing_model` to `profiles`: the model a "Write for me" profile writes with
    (`AssistantModelOption.value`), empty to follow Settings › Assistant
  - Schema v13 adds `api_costs`: one row per successful request with its time, History row (if
    any), purpose, provider, model, cost in US dollars and `source` (`reported` by OpenRouter,
    `calculated` from usage and list price, or `estimated` by the migration for older rows). No
    text is kept. Rows are written only while History is on; deleting a History row unlinks its
    costs, and Delete Everything removes them all
  - Full-text search capabilities
  - Audio file references for playback
- **Temporary files**: Audio recordings managed by `TempFileManager`
  - Storage location: `echo/` in the user's temporary folder. macOS empties it after a few days, so
    nothing the user keeps belongs there
  - Immediate cleanup after transcription success/failure
  - Periodic maintenance every 30 minutes removes files >1 hour old
  - Startup cleanup removes orphaned files from previous app sessions
  - Automatic directory creation and permission handling
- **History Audio**: Long-term audio storage via `AudioStorageManager`
  - Organized by date for easy cleanup and management
  - Referenced by database for playback functionality

### Entitlements
Echo is not sandboxed. The sandbox blocks reading other apps through Accessibility, which learning
from edits and reading the screen both need. It is distributed with a Developer ID and notarized, so
the hardened runtime still applies.
- **Both builds**: `com.apple.security.device.audio-input` - Microphone access
- **Development** (`echo.entitlements`): `com.apple.security.get-task-allow` on, for debugging
- **Release** (`echoRelease.entitlements`): `com.apple.security.get-task-allow` off

### Required Permissions
1. **Microphone**: Audio recording (requested on first use)
2. **Accessibility**: Keyboard event simulation for auto-paste

## Dependencies

### Swift Package Manager
- **Sparkle**: Automatic update framework

Package resolution stored in `Package.resolved`.

## Common Development Tasks

### To modify the hotkey:
1. Edit `HotkeyManager.swift` - Change `Key.space` and/or `NSEvent.ModifierFlags.option`
2. Update `GlobalShortcutMonitor.swift` for push-to-talk mode
3. Consider profile-specific hotkeys in `Profile.swift` model

### To add a new profile:
1. Update `DefaultProfilesProvider.swift` to add built-in profiles
2. Modify `ProfilesService.swift` for profile management logic
3. Update `ProfilesView.swift` for UI changes
4. Consider database schema changes in `DatabaseService.swift`

### To add LLM post-processing features:
1. Update `PostProcessing.swift` service for new processing logic
2. Modify `ChatCompletionModels.swift` for new API models
3. Update profile configuration in `Profile.swift` for new settings
4. Add UI controls in `ProfilesView.swift`

### To add a model or change a price:
1. Every model needs a price: transcription models in `TranscriptionModels.swift` (`costPerHour`),
   chat models in `TokenPrice.of` (`APICost.swift`). `APICostXCTests` fails for one without
2. Each call to `APIClient.chat`, `postProcessText` or `processText` names its `CostPurpose`. The
   shared client records the cost as soon as the provider answers, before the reply is read.
   `APICost.currentHistoryID` (a task local) links it to the History row being made

### To change API provider:
1. Add a case to `APIProvider` and update `APIClient.swift`
2. Update `TranscriptionResult.swift` models
3. Modify `TranscriptionService` if workflow changes
4. Update post-processing service if using same provider

### To change the app or menu bar icon:
1. Edit `scripts/make-icons.py` (colourways, waveform, stroke widths) and run it. It rewrites
   `AppIcon`, `AppIconLine`, `AppIconRed`, `AppIconNight` and `MenuBarIcon` in `Assets.xcassets`
2. `AppIcon` (a copy of Line) is the app icon; `AppIconStyle` lists the bundled styles for a future
   icon setting (`ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS` bundles all of them)

### To update the sounds from Cuelume:
1. Clone and build Cuelume (`npm install --ignore-scripts && npm run build`), then run
   `node scripts/generate-cuelume-recipes.mjs <checkout>` to rewrite `CuelumeRecipes.swift`
2. The script stops on recipe fields the Swift renderer doesn't know; port them to
   `CuelumeSynth.swift` first (Cuelume's `scripts/sound.mjs` is the offline reference)

### To adjust overlay window:
1. For OverlayView: Edit size constants in `App.swift` (currently 300x60)
2. For OverlayViewV2: Update `OverlayViewV2.swift` for new design changes
3. Modify `DisplayManager.swift` for positioning logic
4. Update profile display logic if needed

### To add history features:
1. Update `DatabaseService.swift` for schema changes
2. Modify `HistoryManager.swift` for new query operations
3. Update `HistoryView.swift` for UI enhancements
4. Consider `AudioStorageManager.swift` for audio-related features

### To add an agent tool:
1. Add its definition and handler in `AgentTools.swift` (`definitions(webSearch:)`, `run(_:)` and
   `describe(_:)`)
2. Echo is not sandboxed, so a tool can do whatever the user can. Never give one file or shell
   access, and limit anything that changes state to what the user set up or asked for by voice. Addresses go through `AgentURLPolicy`
3. Mention it in Settings › Assistant if the user must turn it on or configure it

### To change what routes a dictation:
1. Edit `DictationRoute.decide` in `ProfileRouter.swift` and its tests in `AgentTriggerXCTests.swift`
2. Handle the new route in `TranscriptionService`'s pipeline and give it a `historyKind`

### To add tests:
1. Create test file in `EchoTests/` directory (e.g., `MyServiceTests.swift`)
2. Use Swift Testing framework with `@Test` and `#expect()`
3. Mark test classes/structs with `@Suite("Test Suite Name")`
4. Use `@MainActor` for tests that need main actor isolation
5. Import module with `@testable import Echo`
6. Add test file to EchoTests target in Xcode
7. Run tests with `Cmd+U` or `xcodebuild -scheme Echo test`

See `EchoTests/UnifiedAudioEngineTests.swift` for a comprehensive example.

### To release a new version:
1. Update version in `Info.plist` (`CFBundleShortVersionString` and `CFBundleVersion`)
2. Run automated release script: `./scripts/release.sh`
   - Builds release configuration
   - Signs and notarizes the app
   - Creates DMG installer
   - Generates and updates `docs/appcast.xml`
   - Uploads artifacts to GitHub releases

### Release Automation
The `scripts/release.sh` script automates the complete release workflow:
- Version validation and Git tagging
- Xcode build with proper code signing
- macOS notarization process
- DMG creation and signing
- Sparkle appcast XML generation
- GitHub release creation with artifacts
