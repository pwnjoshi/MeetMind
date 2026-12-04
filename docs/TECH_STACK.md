# Manent technology stack and how to test it

Everything runs on the iPhone. No account, no server, no cloud AI. The only network use is the
one-time model download from Hugging Face.

## App

| Layer | Technology |
|---|---|
| UI | SwiftUI (iOS 17+, iOS 26 Liquid Glass where available), iPhone only |
| Data | SwiftData (meetings, people, actions, summaries) plus small JSON side files (checkpoints, records, MoM, voice profiles), all protected and excluded from backup |
| Background | iOS 26 continued-processing task (Lock Screen progress), BGProcessingTask fallback |
| Engine | Swift package `OfflineEngineKit` |

## Models (total download about 1.9 GB)

| Job | Model / API | Size | Runs on |
|---|---|---|---|
| Live captions while recording | Apple SpeechAnalyzer + SpeechTranscriber (iOS 26), English (en-IN) and Hindi (hi-IN) together, a language arbiter picks per phrase; SFSpeechRecognizer on-device on older iOS | system | Neural Engine |
| Final transcript | Whisper large-v3 turbo (626 MB build) via WhisperKit / Core ML. Audio split at pauses; each region detects its own language | 629 MB | Neural Engine (+ CPU for the mel step) |
| Speakers | FluidAudio offline diarization (segmentation, WeSpeaker embeddings, VBx clustering) | 22 MB | Neural Engine / CPU |
| Speaker names | Voice profiles from the same embeddings, cosine match + optimal assignment | none extra | CPU |
| Minutes (tasks, decisions, open issues, summary) | Deterministic Hindi/English rules + Qwen3 1.7B Q4_K_M via llama.cpp, grammar-constrained JSON, prompt prefix reuse | 1.28 GB | GPU in the app, CPU in the background |
| Hindi to English text for the minutes model | The same Qwen3 1.7B, grammar-constrained, each line validated | none extra | GPU in the app, CPU in the background |
| Vidur answers | Instant structured answers + retrieval (BM25 + metadata filters + rank fusion) over minutes and transcript windows, then the same Qwen3 1.7B for open questions, streamed | none extra | GPU |

## Why these choices

- **Light:** one language model shared by minutes and Vidur; only one large model is loaded at a time;
  the speech model is kept warm between recording chunks and released before the language model loads.
- **Accurate:** Whisper large-v3 turbo is the most accurate on-device Hindi/English option at this size;
  rules handle what the small model gets wrong (owners, deadlines, Hindi requests, cancellations);
  every task and decision must quote the transcript exactly or it is dropped.
- **Fast:** recording-time transcription of 30 s chunks; fast grammar sampling (2.5x faster minutes);
  instant answers for factual Vidur questions.

## Hindi translation for the minutes model

Order of the minutes stage:

```
transcript turns (spoken language, Devanagari stays Devanagari)
  -> Hindi detection per turn
  -> Qwen3 1.7B translates Hindi turns to English as text, 8 lines per call, grammar-constrained JSON
       validated per line: no Devanagari left, no commentary, every number kept by value,
       no attendee name the speaker did not say; a line that fails stays in Hindi
  -> per-chunk minutes model reads the English (discussion, decisions)
       its quotes are mapped back to the original turn before they are stored
  -> two-step task finding, Hindi phrase rules and reducer checks read the original turns only
  -> discussion pass reads the transcript in windows of up to 30 lines and writes minutes-style points, each citing
       its lines; MinutesDiscussionWriter keeps a point only when most of its words come from those lines, it adds
       no name, number or date, a named person spoke or was named there, and it is not a decision, a task, a
       question, first-person speech or a guessed pronoun
  -> overview pass reads the English transcript; picked facts keep their original quotes
  -> summary pass reads only the checked facts (topics, discussion, decisions, who will do what, open
       subjects) and writes a 2-5 sentence paragraph; MinutesSummaryWriter.verify drops any sentence that
       adds a name, number or date, claims a decision when none was made, guesses pronouns, talks about the
       minutes, repeats itself or copies the transcript; if the opening sentence fails, the template overview stays
  -> minutes carry a language note: how many lines were machine-translated, how many could not be
```

Why it is built this way:

- **Transcribe in the spoken language, translate as a separate text step.** Whisper large-v3 turbo was
  fine-tuned without translation data, so its built-in translate task is not expected to work well
  ([openai/whisper discussion 2363](https://github.com/openai/whisper/discussions/2363)). The text model sees
  the whole turn, and its output can be checked.
- **Task finding never reads the translation.** The task steps and the Hindi rules were tuned on the
  original wording of real recordings. A translation can shift who is asked to do what, so it only helps
  the model write readable discussion and decisions. In the reducer, a model point may be matched against the
  English of the turns it cites; task checks never are.
- **Every quote is what was said.** A quote written against the English is replaced by the matching
  original sentence (when both renderings split into the same number of sentences) or by the whole original
  turn, then checked again against the original text. If chunk fitting splits a long turn, the original text is
  split at the same proportions so both stay aligned.
- **A translation failure never stops the minutes.** A failed model call is tried once more and then every
  Hindi turn stays in Hindi. Translations are saved in the checkpoint, so a resumed run never translates again.
- **Cost.** One extra pass over the Hindi turns before the chunks run, plus one fresh chunk analysis for
  every chunk that recording-time pre-analysis had already done in Hindi. Not yet measured on a device; read
  `timings.translationMs` in an evaluation `result.json`.

## Measured on iPhone 15 (latest runs)

| Check | Result |
|---|---|
| English 4 s clip, warm | transcript 3.8 s, minutes 7.2 s |
| Hindi 74 s dialogue | transcript 40–108 s, minutes 49–56 s, no fallback |
| Vidur | not yet measured on device (log line `Vidur answer tier=… first_token_ms=… total_ms=…`) |

## How to test

### On the iPhone (connected by USB, app installed)
1. `build\device-tools\Scripts\python.exe Scripts\device_benchmark.py --storage-check` — store opens.
2. `build\device-tools\Scripts\python.exe build\capture_analysis_log.py` — English pipeline + timings.
3. `build\device-tools\Scripts\python.exe build\capture_hindi.py` — Hindi dialogue, tasks, decisions, timings.
4. Real meetings: put `audio.m4a` + `labels.json` in `golden\<id>\` (see `docs/EVALUATION.md`) and run
   `build\device-tools\Scripts\python.exe Scripts\device_eval.py --golden golden --clean-device`
   for word error rate (English and Hindi separately), speaker error, task/decision precision and recall.

### Manual test checklist
- Record 2 minutes switching English and Hindi: captions follow the language; the transcript writes English
  in English and Hindi in Devanagari.
- Finish: processing starts by itself; leave the app; Lock Screen shows progress; notification on finish.
- Meeting record: Minutes / Actions / Decisions are correct, owners and deadlines set, no duplicates.
- Name speakers once; record again with the same people: names suggested by voice.
- Vidur: "hi", "what did we decide about X?", "what are my tasks?", "how did the budget discussion go?",
  "schedule a review tomorrow at 4 with Maya". Check sources and that nothing is invented.

### In CI
Pull-request and main-branch CI builds the Release app, runs app and engine tests, captures launch-smoke
screenshots, and checks IPA privacy and encryption metadata. The full synthetic-audio accuracy workflow
(`eval.yml`) is manual only because CI Macs have no Neural Engine; it does not run on every push.
