# Changelog

## Unreleased

### New Features

- **Assistant settings.** A new Assistant section in Settings holds everything below. Each feature is optional. Writing, drafts and agents use Claude through your OpenRouter key, or GPT OSS 120B with only a Groq key.
- **Claude on an Anthropic key.** Add an Anthropic API key in Providers settings and the Assistant features call Claude on Anthropic directly instead of through OpenRouter, so the API credits in a Claude Max, Ultra or Team plan can pay for them. Speech-to-text and clean-up still use OpenRouter or Groq.
- **Write for me.** Set a profile's Mode to Write for me, then say what you want written: "tell her Thursday works but push it to three". Echo reads the window you are in and writes the reply, spelling names the way they appear on screen. Add instructions per profile, such as a sign-off. With Write in my style on, Echo first learns how you write from your History.
- **Echo learns from your edits.** After inserting text, Echo watches it for a few minutes and saves your corrected version in History, where you can see it beside the cleaned and raw text. Corrections in Assistant settings lists every change with the changed words marked. This needs History on. Password fields are never read.
- **Self-tuning clean-up prompts.** Turn on Learn from my corrections in a profile and, about once a day, Echo rewrites that profile's clean-up prompt from your edits, including the names and terms the transcript gets wrong. It replays recent dictations with both prompts and keeps the new one only if it makes fewer errors on dictations it was not written from. Tune Now runs it straight away and Undo puts the old prompt back.
- **A writing model per profile.** A Write for me profile can use its own model. Until you pick one it follows the model in Assistant settings.
- **Use what is on screen.** A profile can show the clean-up model the window you are dictating into, so names and technical terms come out spelt as they are there.
- **Pick the profile from the screen.** Give each profile a "Use when" line and fn chooses the profile from the app and window you are in.
- **Drafts.** Turn on Draft replies, then press ⌃⌥D in a conversation and Echo drafts your reply before you say anything. Press the shortcut again to insert it, say a change ("warmer", "say no instead"), or press Esc. Nothing is sent for you.
- **Agents.** Turn on Run spoken tasks, then start a dictation with the keyword: "Hey Echo, find the cheapest direct flight to Lisbon next Friday". The rest is run as a background task instead of being typed. The agent can search the web and read pages, sees the window you were in, and sends a notification when it is done. Agents in the menu bar lists running and finished tasks. You can change the keyword, let agents search your dictations, list Shortcuts they may run, and choose where coding tasks go: Claude or Codex open with the task typed in for your project folder, ready for you to send, or your own script can run it in the background.
- **Live transcription (trial).** A profile can transcribe while you speak with ElevenLabs Scribe v3 Live or Scribe v2 Realtime, through OpenRouter's realtime API (in alpha) or ElevenLabs directly with an ElevenLabs key. It is off by default. Your audio leaves your Mac during the recording, even if you then cancel. The recording is still kept and uploaded as usual if the live text does not arrive in time, and a cancelled recording never inserts anything. Directly on ElevenLabs you can also let it tidy the text in place of clean-up (experimental, 30% more).
- **MAI-Transcribe-2.5.** Microsoft's newer transcription model can be chosen per profile. It costs the same as MAI-Transcribe-2 and is as fast. In Echo's benchmark it spelt more names and technical terms correctly but dropped a few more words, so MAI-Transcribe-2 stays the recommended model.

### Improvements

- **Echo has left the App Sandbox,** which stopped it reading the text you corrected and the window you were in. The first time you open this version it copies your history, recordings, notes and settings to `~/Library/Application Support/io.littlecove.echo` and leaves the old copy where it was. macOS may ask for some permissions again.
- **History is on for new installs,** with recordings saved for playback. If you already use Echo, your settings stay as they were. Turn either off in History settings.
- **Profiles side by side.** Profiles are listed on the left with the selected one's settings on the right, like History. Changes save as you make them, so there is no Save button.
- **A simpler main window.** Settings uses standard macOS tabs, and pages no longer repeat the name shown in the sidebar.
- **Check an API key.** Each key in Providers settings has a small tick beside it that asks the provider whether the key works.
- **Screen Recording is in Permissions.** It has moved out of Assistant settings and sits with the other permissions, marked optional.
- **Costs.** Home shows what Echo has spent, and Details breaks it down by week, by use and by model. History shows the cost of each dictation. OpenRouter reports its charges; for the other providers Echo uses their list prices. Dictations you already have are estimated from their length.
- **Shortcut suggestions.** A profile without a shortcut offers a few free ones based on its name, or you can record your own. Echo tells you straight away when a shortcut is already used by Echo, and warns when macOS uses it too.
- **Responsiveness in Statistics.** Echo now times each dictation from the shortcut: how long until the mic is ready, and from stopping to the text appearing, including the stages the old figures missed (stopping the mic, picking the profile, failed clean-up and inserting the text). Statistics shows the typical and slow waits with how many dictations they are based on. Older dictations are not included.
- **Less fixed waiting.** Stopping a recording and inserting text each skipped a fixed 0.1 s pause. Both are gone, with the same protections kept. Requests also reuse warm connections where macOS keeps them open.
- **History shows what Echo wrote and what you changed.** Rows from Write for me profiles and drafts list the written text, with a switch to what you said. A row whose text you edited afterwards gains an Edited version.
- **Improve Prompt with an Agent uses your edits.** The copied instructions now point the coding agent at your corrected text, and leave out rows Echo wrote.

### Fixes

- Notes are kept with your history. They used to be saved in a temporary folder, which macOS can empty.
- Live transcription could miss the last words when a recording of about 30 seconds stopped while audio was still being sent.
- Fixed a possible crash when Echo read and saved history, profiles or costs at the same moment.
- Errors in the recording overlay clear after a few seconds. They used to stay up until the next recording.

## Echo 0.0.7

### New Features

- **OpenRouter models.** Add an OpenRouter API key in Providers settings, then choose a model per profile. MAI-Transcribe-2 (English only) makes fewer errors than Whisper and punctuates more cleanly, for a slightly longer wait. If it fails or is slow, Echo retries with Whisper Large V3 Turbo: on Groq if you have a Groq key, otherwise through OpenRouter. Gemini 3.5 Flash-Lite is the more accurate of the two clean-up models, especially with names and technical terms. Your Groq key still covers the defaults.
- **Echo with only an OpenRouter key.** Whisper Large V3 Turbo, Whisper Large V3 and GPT OSS 20B can also run through OpenRouter, which sends them to Groq, so one OpenRouter key covers transcription and clean-up. Calling Groq directly with a Groq key is about 100–300 ms faster.
- **New setup.** Setup has been redesigned. It asks for an OpenRouter key, offers a Fast or an Accurate pair of models, and lets you try a dictation before you finish. If a Groq key is already saved, you can keep using it.
- **Long dictations.** Recordings over 10 minutes are sent in parts, cut at pauses, so a dictation of an hour or more transcribes instead of failing at the upload limit. Long transcripts are cleaned up a section at a time. A prompt that uses {{TRANSCRIPTION}} still gets the whole transcript at once, so a prompt that turns a dictation into an email keeps working.
- **Retry Failed Recording.** If a transcription fails, Echo keeps the recording, and Retry Failed Recording in the menu bar sends it again. Echo keeps the three most recent.
- **Improve Prompt with an Agent.** A new Copy Instructions button in each profile's post-processing settings copies instructions for Claude Code or another coding agent. The agent reads that profile's dictation history, compares the raw transcripts with the cleaned text, and suggests a better prompt with a list of the names and terms you use. History must be turned on, and the agent you paste it into will read your history.
- **New sounds.** The recording sounds are now synthesised with Cuelume instead of played from files. Choose from twelve sounds in four styles in Sound settings. If you had picked one of the old click sounds, Echo switches to the new default.
- **New app and menu bar icons.**

### Improvements

- **Providers settings.** The API keys have moved from General to a new Providers section in Settings.
- **Drag Settings from anywhere.** The Settings window now moves when you drag any empty part of it.
- **Better clean-up by default.** The clean-up prompt is now sent as instructions, with your dictation as a separate message, so the model no longer answers a question you dictate or follows an instruction you dictate. Profiles still using an old default prompt switch to the new one. Prompts you have edited are left as they are, and a prompt that includes {{TRANSCRIPTION}} works as before.
- **A shorter list of clean-up models.** GPT OSS 20B on Groq is the default and the fastest, and it can also run through OpenRouter. Gemini 3.5 Flash-Lite runs through OpenRouter. Profiles set to a model that has been removed now use GPT OSS 20B.
- **Comparable error rates.** The word error rate shown for each transcription model now comes from one independent benchmark (Artificial Analysis), so the models can be compared.
- **History keeps the cleaned text.** Each dictation now saves the cleaned text next to the raw transcript, along with the profile and clean-up model used. The History window shows the cleaned text, with a switch to the raw transcript.
- **Profiles without a key are skipped.** Switching profile while recording now passes over a profile whose speech-to-text provider has no API key saved.

### Fixes

- Clean-up no longer drops the end of a long dictation. If a clean-up reply is cut short, Echo pastes the raw transcript instead.

## Echo 0.0.6

### Improvements

- **Clearer copy buttons on the notes page.** The buttons now read Copy HTML, Copy Markdown and Copy Path, in that order. Copy Markdown always copies the whole note, whichever view you are looking at. Copy Title + Path is now called Copy Path.

### Fixes

- Echo no longer crashes when your microphone disconnects or reconnects just as you start recording. It shows a "Failed to start recording" error instead, and you can try again.
- Echo no longer freezes, and the recording shortcut keeps working, when macOS is slow to report whether a microphone is available.

## Echo 0.0.5

### New Features

- **Copy HTML on the notes page.** Copies the note as formatted text with its screenshots, ready to paste into Gmail, Teams or Slack. The pasted text uses the destination's own colours, so a dark notes page no longer carries dark backgrounds or light text into your email.
- **Copy Path.** Copies a generated title for the change along with the path of the saved Markdown file.

### Improvements

- **A cleaner notes page.** The page now uses a single reading column with a large title and light dividers between entries. It follows light and dark mode. Timestamps, the entry count and the footer are gone, and the last entry no longer has a divider below it.
- **No timestamp headings in copied notes.** The Markdown file and Copy HTML now contain just each entry's text and screenshot, in order.
- **The notes mode shortcut shows in the menu bar.** The Start/Stop Notes Mode item displays your shortcut (Ctrl+Option+N by default), and updates if you change it.

### Fixes

- Profile shortcuts work for starting a recording again, alongside the Fn key.

## Echo 0.0.4

### Improvements

- **Drawing in notes mode is always on while recording.** You no longer need to hold Shift. Just drag to draw on the screen, and the drawing goes into that entry's screenshot.
- **Notes mode lives in the recording pill.** The separate notes bar is gone. Between recordings the pill shows "Notes mode" and a stop button, plus a "Screenshots off" line if Screen Recording isn't allowed.
- **The pill shows your microphone name while recording**, so a wrong mic is easy to spot before you start speaking.

### Fixes

- Pasting a transcription into the active app is more reliable.

## Echo 0.0.3

### Recording Shortcut Change

Option+Space no longer starts a recording. Recording now uses the Fn key:

- **Tap Fn** to record hands-free, then press Fn again to stop.
- **Hold Fn** to talk, and release it to stop.

Recordings use the active profile. Hotkeys saved on profiles are kept but no longer active. If pressing Fn opens the emoji picker or dictation, change what the Globe (Fn) key does in System Settings › Keyboard.

### New Features

#### Notes Mode

Dictate a series of notes instead of pasting text. Turn notes mode on with Ctrl+Option+N or from the menu bar, and each recording is added to the note with a screenshot of your screen. When you stop, the note opens as a page with the full note and screenshots, the plain transcript and an AI-cleaned-up version, each ready to copy. A Markdown copy is saved alongside it.

  - Hold Shift while recording to draw on the screen. The drawing goes into that entry's screenshot, which is cropped to the area you marked.
  - A notes bar above the recording overlay shows the entry count and the last entry, with a stop button.
  - Screenshots need the Screen Recording permission.

#### Profiles

Create profiles with their own transcription model, an optional AI post-processing prompt, and a custom icon and colour. Switch to the previous or next profile while recording using shortcuts you can set in Settings.

#### Sounds

Optional sounds play when recording starts and when a transcription completes. Pick the sounds or turn them off in Settings.

#### Microphone Selection

Choose a preferred microphone and a fallback. Echo uses the preferred microphone, then the fallback, then the system default.

### Improvements

- **No more phantom text**: accidental or silent recordings are dropped instead of pasting stock phrases like "Thank you."
- **Smoother overlay**: the recording overlay appears faster, and its live waveform works across microphones and stays smooth in long sessions.
- **Faster start**: recording starts sooner with wired microphones, and the completion sound plays as soon as the text is pasted.
- **Idle timeout**: choose how long the microphone stays ready after a recording, from 30 seconds to 30 minutes.
- **Clearer errors**: the overlay says what kind of problem occurred, such as network, API key, permission or audio.
- **Diagnostic logs**: Settings › Troubleshooting › Open Logs Folder.
- **Updates**: Echo checks for updates from launch, not only after Settings has been opened.

### Bug Fixes

- Fixed recording when a Bluetooth headset switches audio modes.
- Made cancelling with Escape and starting a recording more reliable.
- The overlay now stays visible across Spaces and over full-screen apps.

## Echo 0.0.2

### ✨ New Features

#### History

You can now browse and search all past transcriptions. Highlights include:

  - Each transcription includes detailed metadata (model used, duration, current app, timing metrics).
  - Search transcriptions with full text search.
  - Save and playback source audio with each transcription. This is disabled by default. Configurable in the settings.

The History window is available from the menu bar dropdown.

#### Recording Cancellation

Press Escape to cancel recording mid-session. 

#### Clipboard Restoration

Automatically restores previous clipboard content after pasting transcriptions. This is enabled by default. Configurable in Settings.

### 🔧 Improvements

- **Permission Handling**: Better management of microphone and accessibility permissions.
- **Settings UI Polish**: General improvements to the settings interface.

### 🐛 Bug Fixes

- Improved error handling for recording failures and permission issues

## 0.0.1

- First release 🚀
