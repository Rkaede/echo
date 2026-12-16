<p align="center">
  <img src="echo/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="112" alt="Echo app icon" />
</p>

<h1 align="center">Echo</h1>

<p align="center">
  Fast, native voice-to-text for macOS.
</p>

<p align="center">
  <a href="https://github.com/Rkaede/echo/releases/latest/download/Echo.dmg"><strong>Download for macOS 15+</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/Rkaede/echo/releases">Releases</a>
  &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Changelog</a>
</p>

---

Tap `Fn` to dictate hands-free, or hold `Fn` for push-to-talk. Echo transcribes your speech with MAI-Transcribe-2 or Whisper through OpenRouter or Groq, optionally cleans it up with an LLM, and types it straight into your active app.

- **Native macOS menu bar app** built in Swift and SwiftUI — no Electron, no webviews
- **Bring your own API key** — no subscriptions, paywalls, tracking, or upsells
- **Open source** under the MIT License

## Features

### Dictation & Overlay
- **Minimal floating overlay** at the bottom of your active display — stays visible across Spaces and over full-screen apps, with a live audio waveform and active microphone indicator.
- **Tap or hold `Fn`** to switch seamlessly between hands-free toggle recording and push-to-talk, or start directly with a profile shortcut.
- **No phantom text** — silent or accidental recordings are dropped automatically so stock phrases like *"Thank you."* aren't typed.
- **Clipboard restoration** — restores your previous clipboard contents after inserting text (configurable in Settings).

### Profiles & LLM Clean-Up
- **Custom profiles** with their own transcription model, optional LLM clean-up model and prompt, icon, colour, and shortcut. Switch profiles mid-recording with arrow keys.
- **Safe clean-up by default** — prompts are sent as system instructions with your transcript as a separate user message, fixing punctuation, filler words, and misheard names without answering questions or following instructions you dictate.
- **Improve Prompt with an Agent** — click **Copy Instructions** in any profile's post-processing settings to copy a ready-to-paste prompt for Claude Code, Codex, or another coding agent. The agent inspects that profile's local history and suggests an improved clean-up prompt tailored to the names and terms you use.

### Assistant
Optional, and set up in **Settings › Assistant**. These use Claude through your OpenRouter key, or GPT OSS 120B with only a Groq key. Add an Anthropic API key in **Settings › Providers** and they call Claude on Anthropic directly, so the API credits in a Claude Max, Ultra or Team plan can pay for them.
- **Write for me**: set a profile's mode to *Write for me* and say what you want written (*"tell her Thursday works but push it to three"*). Echo reads the window you are in and writes the reply in your style, with names spelt the way they appear on screen.
- **Learns from your edits**: after inserting text, Echo watches it for a few minutes and saves your corrected version. With **Learn from my corrections** on, a profile rewrites its own clean-up prompt about once a day and keeps the new prompt only if it makes fewer errors on dictations it was not written from. One click undoes it.
- **Drafts**: press `⌃⌥D` in a conversation and Echo drafts your reply before you speak. Press it again to insert it, say a change (*"warmer"*, *"say no instead"*), or press `Esc`. Nothing is ever sent for you.
- **Agents**: start a dictation with a keyword (*"Hey Echo, find the cheapest direct flight to Lisbon next Friday"*) and the rest runs as a background task with web search instead of being typed. Echo notifies you with the answer, and **Agents** in the menu bar lists every task.
- **Screen-aware clean-up and profiles**: a profile can show the clean-up model the window you are dictating into, and `Fn` can pick the profile from the app you are in.

### Notes Mode
- Toggle Notes Mode (`⌃⌥N` or from the menu bar) to dictate a sequence of notes instead of typing each entry into your app.
- **Automatic screenshots & screen drawing** — each recording captures a screenshot when you stop. Drag anywhere on screen while recording to draw annotations; the screenshot automatically crops to the area you marked.
- **Ready-to-share exports** — stopping opens the note in an Echo window: a clean, light/dark-aware HTML page (and a Markdown copy) with three views: the full note with screenshots, the plain transcript, and an AI-cleaned version. Copy directly via **Copy HTML** (rich text with embedded screenshots for Gmail, Slack, or Teams), **Copy Markdown**, or **Copy Path**.
- **Delete entries**: hover an entry and click the bin to remove it. The saved files, the cleaned-up version and the title update to match, and **Undo** (`⌘Z`) brings it back while the window is open.

### Long Dictations & Reliability
- **Long recordings** — dictations over 10 minutes are split automatically at quiet pauses to stay under the 25 MB upload limit, and long transcripts are cleaned up section by section.
- **Retry Failed Recording** — if a transcription fails due to a network or API error, Echo keeps the last three recordings locally so you can retry from the menu bar without losing what you said.
- **Audio controls** — set a preferred and fallback microphone, tune how long the audio engine stays warm between recordings, and get automatic updates via Sparkle.

### History & Synthesized Sounds
- **Local history** — SQLite history with full-text search, a switch between cleaned and raw transcripts, per-dictation metadata including cost, and optional saved audio playback.
- **Synthesized cues** — twelve recording cues across four styles (*Default*, *Mechanical*, *Bubble*, *Press*) synthesized natively with [Cuelume](https://github.com/danielwh2/cuelume).

## Getting Started

### Requirements
- **macOS 15.0** or later
- An **OpenRouter API key** ([openrouter.ai/keys](https://openrouter.ai/keys)) — one key covers both transcription and clean-up
- *Optional:* a **Groq API key** ([console.groq.com/keys](https://console.groq.com/keys)) to run Whisper and GPT OSS 20B directly on Groq (~100–300 ms faster per dictation)

### Setup
1. Download [`Echo.dmg`](https://github.com/Rkaede/echo/releases/latest/download/Echo.dmg) (or choose a version from the [releases page](https://github.com/Rkaede/echo/releases)) and drag **Echo** to your **Applications** folder.
2. Open Echo and walk through setup: paste your OpenRouter API key and pick the **Accurate** or **Fast** preset.
3. Grant **Microphone** and **Accessibility** permissions when prompted. *(Screen Recording is optional and only requested when you use Notes Mode.)*
4. Try a test dictation right in setup, then press `Fn` in any app.

To add a Groq API key later, open **Settings › Providers**.

## Models & Costs

OpenRouter and Groq are pay-as-you-go services. For most people, everyday dictation costs roughly **$1–$2/month**.

### Setup Presets

Both presets run through OpenRouter out of the box and can be customized per profile on the **Profiles** page.

| Preset | Transcription | Clean-Up | Languages | Error Rate | Typical Wait | Est. Cost |
| --- | --- | --- | --- | --- | --- | --- |
| **Accurate** *(recommended)* | MAI-Transcribe-2 | Gemini 3.5 Flash-Lite | English | 4.63% | ~1.5–1.8 s | ~13¢ / hour |
| **Fast** | Whisper Large V3 Turbo | GPT OSS 20B | Multilingual | 6.95% | ~1.3–1.6 s | ~4¢ / hour |

*Error rates, wait times, and costs are measured on the final text via OpenRouter. Calling Groq directly with a Groq key trims roughly 100–300 ms from Whisper and GPT OSS 20B requests.*

### Available Models

**Transcription**

| Model | Provider | Languages | Cost | Notes |
| --- | --- | --- | --- | --- |
| **MAI-Transcribe-2** | OpenRouter | English | ~$0.10 / hr | Cleanest punctuation and lowest error rate; automatically falls back to Whisper Turbo if slow or unavailable |
| **MAI-Transcribe-2.5** | OpenRouter | English | ~$0.10 / hr | Newer version at the same speed; better with names and technical terms, slightly more dropped words in Echo's benchmark |
| **Whisper Large V3 Turbo** | OpenRouter or Groq | Multilingual | $0.04 / hr | Fast, low-cost multilingual transcription |
| **Whisper Large V3** | OpenRouter or Groq | Multilingual | $0.111 / hr | Higher-accuracy multilingual transcription and translation |

**Clean-Up**

| Model | Provider | Notes |
| --- | --- | --- |
| **Gemini 3.5 Flash-Lite** | OpenRouter | Most accurate with names and technical terms (~0.65 s) |
| **GPT OSS 20B** | Groq or OpenRouter | Fastest clean-up (~0.4 s direct on Groq) |

*Note: Groq bills a 10-second minimum duration per transcription request.*

## Shortcuts

| Action | Shortcut | Details |
| --- | --- | --- |
| Hands-free recording | Tap `Fn` | Release within 300 ms to keep recording; press `Fn` again to stop |
| Push-to-talk | Hold `Fn` | Hold for 300 ms or longer; release to stop |
| Cancel recording | `Esc` | Cancels immediately in push-to-talk; press twice to confirm in hands-free mode |
| Start/stop a profile | Custom *(default: `⌥Space` for General Dictation)* | Configurable per profile in **Settings › Shortcuts** |
| Switch profile while recording | `←` / `→` | Configurable in **Settings › Shortcuts**; skips profiles without an API key |
| Toggle Notes Mode | `⌃⌥N` | Configurable in **Settings › Shortcuts** |
| Draft a reply | `⌃⌥D` | Off until you turn on Draft replies in **Settings › Assistant**; press again to insert it, `Esc` to dismiss |
| Run a task with an agent | Say *"Hey Echo, …"* | Off until you turn on Run spoken tasks in **Settings › Assistant**; the keyword can be changed |

> [!TIP]
> If pressing `Fn` opens the macOS Emoji picker or system dictation, adjust what the Globe (`Fn`) key does in **System Settings › Keyboard**.

## Privacy

> [!IMPORTANT]
> Echo sends your audio to a cloud provider for transcription, and sends the transcript too when LLM clean-up is enabled. If you need fully offline transcription, consider a local alternative such as Superwhisper.

- **OpenRouter**: Echo sends audio and transcripts to OpenRouter, which routes requests to the selected model's host (Whisper and GPT OSS 20B through OpenRouter are routed to Groq). Review [OpenRouter's Privacy Policy](https://openrouter.ai/privacy).
- **Groq**: Audio and transcripts are sent directly to Groq. Review [Groq's Privacy Policy](https://groq.com/privacy-policy) and this [community post](https://community.groq.com/help-center-14/how-does-groq-handle-my-data-190) regarding data retention.
- **Anthropic**: Only with an Anthropic key saved, and only for the Assistant features. What those features send (see below) then goes directly to Anthropic instead of through OpenRouter. No audio is sent to Anthropic. Review [Anthropic's Privacy Policy](https://www.anthropic.com/legal/privacy).

**What Echo does locally:**
- Stores your OpenRouter, Groq and Anthropic API keys in the **macOS Keychain** (never in plain text).
- Writes temporary WAV recordings to your temporary folder and deletes them after processing. If transcription fails, Echo keeps up to the three most recent failed recordings so you can retry them from the menu bar.
- Saves **History** by default: raw and cleaned transcripts go into a local SQLite database, and recordings are kept beside it. What each request cost is stored there too, without its text. Turn either off, or delete what is stored, in Settings › History. If you used Echo before History was on by default, your setting stays as it was. Using **Copy Instructions** gives the coding agent you paste it into the path to that local database.
- Keeps all of this in `~/Library/Application Support/io.littlecove.echo`. Echo 0.0.7 and earlier kept it in a sandbox container, which Echo copies from the first time it opens and leaves as it was. Echo no longer runs in the App Sandbox, because the sandbox stops an app reading the text field you dictated into.
- Uses **Accessibility** for global shortcuts and simulating `⌘V` to insert text into the active app, and **Screen Recording** for Notes Mode screenshots.

**What the Assistant features add:**
- **Reading the screen.** Write for me profiles, drafts, agents, *Use what is on screen* and *Pick the profile from the screen* read text from the window you are in through Accessibility and send it to the model with your request. Nothing is read unless one of these is on. Password fields, password managers and anything typed under secure input are skipped. If you allow Screen Recording, windows that expose no text are read from a capture on your Mac; the image is not kept or uploaded.
- **Learning from edits.** With History on, Echo reads the text field your dictation went into for up to three minutes and stores your corrected text locally. See what it has kept in Settings › Assistant › Corrections. *Write in my style* and prompt tuning send recent History text to the model.
- **Agents.** An agent reads public web pages, and a page can contain text written to mislead a model. Echo tells the agent to treat page, screen and history text as information only, blocks addresses on your Mac and local network, and limits what an agent can change: it can open a link, copy or insert text, run the Shortcuts you list, and call a hand-off script you install. Searching your dictations is off by default. These limits lower the risk; they do not remove it, so leave agents off if the windows you work in hold text you would not want sent anywhere.

## Troubleshooting

- **No transcription or API error:** Confirm your API key for the active profile's provider (OpenRouter or Groq) is saved in **Settings › Providers**.
- **Text not appearing, or `Fn` shortcut not working:** Verify **Accessibility** is enabled in **Settings › Permissions**, and check **System Settings › Keyboard** for conflicting Globe (`Fn`) actions.
- **Overlay not visible:** The overlay appears at the bottom center of the active display. Focus any app window and press the recording shortcut again.
- **Still stuck?** Open **Settings › General › Open Logs Folder** to inspect diagnostic logs (including console and CoreAudio output) and include them when filing an issue.

## Building from Source

Requires **macOS 15.0+** and **Xcode**.

```bash
git clone https://github.com/Rkaede/echo.git
cd echo
open Echo.xcodeproj
```

Or build and test from the command line:

```bash
xcodebuild -scheme Echo -configuration Debug build
xcodebuild -scheme Echo test
```

## Acknowledgments

- Recording sound effects are synthesized using a Swift port of [Cuelume](https://github.com/danielwh2/cuelume) by Daniel Belyi (MIT License).
- Automatic updates are powered by [Sparkle](https://sparkle-project.org/).

## Contributing

Issues and pull requests are welcome. When reporting a bug, please include your macOS version, Echo version, reproduction steps, and relevant logs from **Settings › General › Open Logs Folder**.

## License

[MIT](LICENSE)
