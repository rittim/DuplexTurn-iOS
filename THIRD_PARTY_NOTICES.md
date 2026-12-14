# Third-Party Notices

DuplexTurn-iOS is released under the Apache-2.0 License (`LICENSE`). It incorporates or references the following third-party open-source components:

---

## VoiceGlowKit (`VoiceAgentApp/Views/VoiceGlow/`)

- **Upstream:** `https://github.com/Jakubantalik/Libraries.dev` (`packages/voice-glow/ports/ios/VoiceGlowKit`, `https://libraries.dev/voice`)
- **License:** MIT License

```text
MIT License

Copyright (c) 2026 Jakub Antalik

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

---

## OrbKit Shader Heritage (`VoiceAgentApp/Views/Orb/`)

- **Upstream:** OrbKit (`https://github.com/zzzzshawn/orbkit`) by `zzzzshawn`
- **License:** MIT License

```text
MIT License

Copyright (c) 2026 zzzzshawn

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

---

## Optional Server Dependencies (`server/voice_assistant_server.py`)

When running the reference voice server (`server/voice_assistant_server.py`), external packages installed via `server/requirements.txt` carry their own licenses (including OpenAI Whisper `MIT`, Kokoro-82M `Apache-2.0`, FastAPI `MIT`, ONNX Runtime `MIT`, PyTorch `BSD-3-Clause`, and Hugging Face Transformers `Apache-2.0`).
