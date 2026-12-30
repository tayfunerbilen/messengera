# Üçüncü taraf kod ve araçlar

## Projeye alınan kod

**CallMeClaude**, MIT Lisansı.
`ios/EraMessenger/Platform/CallAudio.swift` dosyasındaki ses motoru kurulumu ve ses yolu değişince yeniden kurulması, bu projenin `AudioIO.swift` dosyasını izler.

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

## Çalışırken kullanılan araçlar

Bunlar projeyle dağıtılmaz; bilgisayarına ayrıca kurulur.

| Araç | Ne için | Lisans |
|---|---|---|
| whisper.cpp (`whisper-cli`) | Konuşmanı Mac'te yazıya döker | MIT |
| Whisper large-v3-turbo modeli | `era setup` indirir | MIT |
| yazgı-tts-1 (Erkam Kavak) | Aramalardaki doğal sesler; `era voice install` indirir. Uygulamadaki hazır cümleler (`Resources/Speech`) bu modelle üretildi | Apache 2.0 |
| PyTorch, NumPy, soundfile, normalizer-tr | yazgı-tts-1 bunlarla çalışır | kendi açık kaynak lisansları |
| Bun | Aktarıcıyı çalıştırır | MIT (içindeki parçaların kendi lisansları vardır) |
| Claude Code | Oturumlar ve cevapların yorumlanması | Anthropic'in ticari koşulları |

Swift paketinde, aktarıcıda, eklentide ve iPhone uygulamasında başka bir üçüncü taraf paket yoktur.
