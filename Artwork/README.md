# A Swedish summer evening, on tape

These three original illustrations were generated for Tape Shelf with OpenAI ImageGen from written art directions. No family footage, personal stills or borrowed product illustrations were used. The app loads them from its own bundle. It makes no requests to a generation service.

| Artwork | Where it appears | Art direction |
|---|---|---|
| Summer.png | Archive | Wide lakeside scene at sunset, a red timber cottage, birch trees, a wooden dock and a rowboat reflected in the water. Keep room for type on the left. |
| Studio.png | Tape guide and waiting for USB | An analog camcorder and a quiet workspace in the same evening light. Keep the subject out from under the heading. |
| Evening.png | Exports and waiting for video | A cottage living room and CRT television. The three stripes show export progress. |

The project owner supplied and owns both switch sounds, `crt_warmup_bloom.wav` and `crt_collapse_short.wav`. The sounds, three illustrations, app icon and [README banner](../.github/readme-banner.webp) are available under [GPL-2.0-or-later](../LICENSE) to the extent the project holds rights. See the [name and logo policy](../docs/BRANDING.md).

**Tape Shelf → CRT Sound Effects** is off by default. The effects respect the Mac’s interface sound setting. Monitoring, playback and recording take priority. There’s no background hum.

Keep artwork off the video, waveform and evidence. The waiting scenes yield to the first real picture. Arrival light stays in unused margins. The recorded image and the still export use only the source pixels. Shelf covers, control diagrams, the three-stripe icon and keyboard illustrations are native drawing code. The Panasonic PLAY and STOP diagram follows the supplied device photos. The cassette drawings show inspection points. They do not prove write protection for a particular cassette.

Native [SwiftUI animation](https://developer.apple.com/videos/play/wwdc2023/10157/), AppKit and Canvas handle state changes and small moving details. [Rive](https://github.com/rive-app/rive-ios) and [Lottie](https://github.com/airbnb/lottie-ios) are alternatives for authored sequences. The current effects depend on live signal timing and use the exact available letterbox area, so they need no animation runtime or network service. Reduce Motion freezes decorative motion. Hidden windows stop decorative updates.

Use `make test-interface` for dark, compact, increased-contrast, reduced-motion and larger-type fixtures. Check the artwork between titles and controls and check the same scenes with no recordings, a long title, an unavailable recording and a running export.

Use `make test-motion` for a 10-second synthetic rehearsal in `.build/Viewfinder-Motion.mp4`. The test compares the center of the test picture and the unused borders separately.
