# Playing tapes on this Mac

Check [supported capture hardware](HARDWARE.md) before connecting a player. Use [the recording guide](RECORDING.md) for the Mac controls.

Viewfinder plays the white input in mono as soon as the capture device sends audio. Press **⇧⌘L** to mute it or listen again. Tape Shelf remembers your choice on this Mac. AirPlay and Archive playback pause local monitoring. Recordings keep both audio channels either way.

A camcorder in camera mode can send sound from its own microphone, even with no tape loaded. Switch it to playback mode to hear the tape.

## Check the recording tab visually

Leave the cassette as found. Use its own labels. The formats have different protection mechanisms.

- For [standard VHS](https://www.canada.ca/en/conservation-institute/services/conservation-preservation-publications/technical-bulletins/digitization-vhs-video-tapes.html), a missing tab over the recording recess normally protects the tape. Leave an open recess uncovered.
- For [VHS-C](https://panasonic.ca/viewing/ALL/PV-L751/OI/LSQT0359/PV-L751.pdf#page=11), look for the small tab or a [sliding cover](https://www.manualowl.com/m/Panasonic/PVL672/Manual/124492?page=11). Follow the markings for the cassette in hand.
- For [Canon Video8](https://manualzz.com/doc/2030342/canon-uc-200-8mm-video-camcorder-instruction-manual), look for the red switch in the protective SAVE or ERASE OFF position. This style covers the hole to protect a recording.

**Record** in Tape Shelf only writes to the Mac. Use PLAY and STOP on the original equipment. Leave hardware REC and AUDIO DUB alone.

## Canon UC200 · 8 mm

1. **On the Canon**, set **OPERATE** to **PLAY**. The playback light should turn green. Use an 8 mm cassette for this camera. Leave the SP/LP recording setting alone.
2. **At the Elgato**, follow the cable from the Canon’s yellow video socket to yellow composite and from the white audio socket to white. A red plug can carry video when that lead connects the two video sockets. Leave the Elgato’s red audio input unused. The [Canon manual, pages 13–14](https://manualzz.com/doc/2030342/canon-uc-200-8mm-video-camcorder-instruction-manual) shows the playback connections. [Page 38](https://www.manualslib.com/manual/3314778/Canon-Uc200.html?page=38) specifies PAL and one audio channel.
3. **On the Mac**, choose **Composite** in Viewfinder. The Canon can show a black picture with PAL sync while stopped. **Preview only** means the Mac is showing the input without saving it.
4. **On the Canon**, press **▶ PLAY** once for a short check from the current position. Use **■ STOP** to finish the check, or immediately if the transport strains. The observed moving picture was in colour with audio on the left. An initial blue interval alone did not establish the end of the recording.

During picture search, the Canon mutes the sound. Tape Shelf may show missing or incomplete frames. Release the search button and check normal playback before adjusting the Elgato. For a transfer, finish searching first. On the Mac press **⌘R** to start a new recording, then use **▶ PLAY** on the Canon if the tape is stopped. The two devices operate independently.

## Panasonic NV-M5 · VHS

**Use a clean cassette with an even wind.** If the tape squeals, clicks repeatedly or strains, press the long **STOP** button immediately. Set aside any tape with a loose loop for inspection.

### What worked on this Mac

| Device | Setting |
|---|---|
| Black Panasonic VW-AM5E box | With power off for cabling, connect yellow to the upper **VIDEO OUT** adapter and white to the lower **AUDIO OUT**. Leave red disconnected. Set **POWER** to ON, **OPERATE** and **VTR** to the right. |
| Big Panasonic camera | Handle up. Turn on **OPERATE**. Slide the cover to expose **VTR PLAY/REC**. Set **EDIT** to OFF and start with **TRACKING** centred at FIX. |
| Mac | Press **⌘1** to open **Viewfinder** and choose **Composite**. If the sound button says **Listen · Mono**, click it to hear the white input again. **Preview only** means the Mac is showing the input without saving it. |

## Check one cassette

Use the label on the cassette itself to identify it. Several sleeves say E-180. Give an unlabelled tape a number in your notes and keep it with its own sleeve.

1. With the windows facing you and the hinged edge on top, most tape on the left suggests the beginning. Most on the right suggests the end. Neither identifies where the recording starts.
2. Check from the current position first if appropriate. To return to the start on a sound cassette, stop first, clear any **M** with **MEMORY/DISPLAY**, then press **REW** once and let it stop. The four digits are relative. Avoid repeated winding.
3. Press **PLAY** once between **REW** and **FF**. Look for an identifiable moving scene. Check the left audio meter during a section with sound. Press the long **STOP** below PLAY after a short check. Never use **REC** or **AUDIO DUB** for playback.
4. Before a transfer, hide the counter and E–F gauge. From plain digits press **MEMORY/DISPLAY** twice. From **M** press once. When both are already hidden, leave them alone. Verify the picture on the Mac.

## Set up the Mac before recording

For the tested Panasonic setup, open **Composite → Use Panasonic Comparison** in the viewfinder before recording. This selects the temporary timing test and contrast 112. Check the actual scene. These settings last for the current connection. Use **?** for illustrations of the camera controls. When the connection is in doubt, **Find PAL Input** checks the two sockets. A stable picture can come from the lens or a menu, so check that you see the tape itself.

Open **Diagnostics**. Start with **Neutral** for an unfamiliar tape. Check a bright scene as well as a dark one. The two percentages next to the luma range show how many central picture samples reach the very low and high limits. They do not measure colour accuracy. For flat white highlights try contrast **120**, then **112**, comparing similar shots. The buttons change what the Elgato sends to the master. Adjust them before recording.

**Tape limits** counts only samples from stable PAL intervals with the VCR flag set within the past minute. The seconds alongside it show how much qualified. **Tape peak · white** shows the loudest sample on the white input over those intervals. Picture or timing adjustments clear the history. Check by eye as well. If the screen says **Last live frame**, the image is stale.

**What playback tests taught us**

- A blue start can lead to a usable picture elsewhere on the tape. Check a short playable section before troubleshooting hardware.
- Test timing straightened a severe diagonal slant on one source. Noise already present in an earlier copy remained visible.
- Colour can look correct with the decoder’s colour-lock flag off. Check the picture itself.

**[Save a recording and make a viewing copy](RECORDING.md)**. The Mac controls its files. The Panasonic controls the cassette. While stopped, the Panasonic can show its lens view. A manual recording includes everything arriving from the camera.

## How to read the result

| Mac viewfinder | Meaning and next check |
|---|---|
| Lens view with quiet audio | This appeared while stopped. Stable PAL alone cannot confirm tape playback. |
| Changing colour scene and left audio | The recording plays at this position. The working path gave 25 fps at 720 × 576 with mono sound. |
| Picture with noise bands | Try a small tracking adjustment around FIX during playback. Return to centre if it does not help. |
| Picture leans diagonally, with rainbow stripes | On the Mac open **Diagnostics** and try **Test timing** before recording. If the button says **Restore timing**, the test setting is already active. On the TDK this helped the picture straighten. Compare by eye. **Restore timing** returns both settings to their original values. |
| Blue idle screen | The Elgato has no usable picture. Its idle frames can also arrive at 25 fps. A faint unchanging meter reading alone cannot identify recorded sound. |
| Likely blank section / Possible end of recording | With the Panasonic pattern observed here, 15 seconds of idle blue and quiet, steady audio after confirmed playback can flag a gap. At 45 seconds it can suggest an end. The Mac cannot detect whether you ejected a cassette or tell what follows. It keeps recording unless a separate limit or stop rule applies. |
| No recorded picture detected here | The input looks idle without enough earlier playback to suggest an end. Check that the cassette is in the Panasonic and that PLAY is active. The app keeps this separate from a quiet, stable camera view. |
| Blue where loaded, picture after rewind | A recording can be playable elsewhere. Check geometry and colour by eye, even with 25 fps and no USB errors. |
| No usable scene after a position check | Set the cassette aside. Both this Panasonic and the Hitachi VT-MX905EVPS specify SP playback only. A known working PAL SP/LP deck with a speed indicator is the next comparison. A sleeve marked E-180 gives capacity only. |

[Supported devices](HARDWARE.md) · [Review a recording](ARCHIVE.md)
