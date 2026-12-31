# Third-party code and tools

## Code that is part of this project

**[CallMeClaude](https://github.com/wutlu/callmeclaude)**, MIT License.
In `ios/EraMessenger/Platform/CallAudio.swift`, the set-up of the audio engine and the way it is rebuilt when the audio route changes follow `AudioIO.swift` of that project.

```
MIT License

Copyright (c) 2026 CallMeClaude contributors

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

## Sound that is part of this project

The app comes with a few recorded sentences in `ios/EraMessenger/Resources/Speech`, such as "Hi, I'm listening." The files hold only the sound. The models and the voices themselves are not in this repository. All three are under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0), which allows this use.

| Files | Made with | By |
|---|---|---|
| `speech-female-0*.json`, `speech-male-0*.json` (Turkish) | [yazgı-tts-1](https://huggingface.co/erkamk/yazgi-tts-1) | Copyright 2026 Erkam Kavak. The people and data behind the model are named in its [NOTICE](https://huggingface.co/erkamk/yazgi-tts-1/blob/main/NOTICE). |
| `speech-en-phonon-*.json` (English) | [Phonon 31M](https://huggingface.co/gradium/phonon-31m-en) with voices from [phonon-voices](https://huggingface.co/gradium/phonon-voices) | Gradium, building on Pocket TTS and Mimi by Kyutai |
| `speech-en-kokoro-*.json` (English) | [Kokoro 82M](https://huggingface.co/hexgrad/Kokoro-82M) | hexgrad. The recordings it learned from are named on its page. |

## Tools that are used at run time

These are not distributed with the project. They are installed on your computer separately.

| Tool | What it is for | Licence |
|---|---|---|
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (`whisper-cli`, `whisper-server`) | Turns your speech into text on the Mac | MIT |
| [Whisper large-v3-turbo](https://huggingface.co/openai/whisper-large-v3-turbo) (OpenAI), as [converted for whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp) | The model for it; downloaded by `era setup` | MIT |
| [yazgı-tts-1](https://huggingface.co/erkamk/yazgi-tts-1) (Erkam Kavak) | Natural Turkish voices in calls; downloaded by `era voice install` | Apache 2.0 |
| [Phonon 31M](https://huggingface.co/gradium/phonon-31m-en) (Gradium) and its eight voices | Natural English voices in calls; downloaded by `era voice install phonon`. Based on Kyutai's Pocket TTS and Mimi | Apache 2.0 (model and voices) |
| ptts (the runtime of Phonon), NumPy | Phonon runs with them | MIT or Apache 2.0; BSD |
| [Kokoro 82M](https://huggingface.co/hexgrad/Kokoro-82M) (hexgrad), [ONNX version](https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX) by onnx-community | More English voices; downloaded by `era voice install kokoro` | Apache 2.0 (model and voices) |
| ONNX Runtime, misaki, spaCy, en_core_web_sm, num2words and their packages | Kokoro runs with them; installed from PyPI and GitHub on your computer. espeak-ng (GPL) is not used | MIT, Apache 2.0, BSD, ISC, PSF; num2words LGPL 2.1; certifi and tqdm MPL 2.0 |
| PyTorch, NumPy, soundfile (with libsndfile), normalizer-tr | yazgı-tts-1 runs with them | BSD and others listed by PyTorch; BSD; BSD (LGPL 2.1); Apache 2.0 |
| [tinyasr](https://github.com/dkaraush/tinyasr) and its model `tr-az` (optional) | The second speech recogniser for Turkish; built by `core/Tools/ear/build.sh` | Apache 2.0 |
| [Silero VAD](https://github.com/snakers4/silero-vad) (optional) | Finds speech for the second recogniser | MIT |
| FFmpeg (optional) | Reads videos and sounds that macOS cannot read | LGPL or GPL, depending on the build |
| uv (optional) | Installs the Python packages of the voices | MIT or Apache 2.0 |
| XcodeGen | Makes the Xcode project | MIT |
| Bun | Runs the relay | MIT (its parts have licences of their own) |
| Claude Code | The sessions, and the interpretation of your answers | Anthropic's commercial terms |

There are no other third-party packages in the Swift package, the relay, the plugin or the iPhone app.
