# AVM's patched Mac sound plugin

AVM uses GStreamer's `osxaudio` plugin (gst-plugins-good 1.19.1) to play Windows' sound on the Mac and to pick up the Mac's microphone. It's linked into AVM itself. AVM's copy has two fixes on top of UTM's patches.

1. **The deadlock fix (July 2026).** A backport of GStreamer issue 4155. Without it, AVM could freeze when Windows stopped playing sound.
2. **The one-channel microphone fix (December 2026).** The Mac's built-in microphones arrive as one channel. The plugin offered that as stereo, and Core Audio then filled only the left side, so recordings in Windows had a silent right channel. Now the plugin offers a one-channel microphone as one channel, and GStreamer copies it to both sides. In `gst_core_audio_probe_caps` (`sys/osxaudio/gstosxcoreaudio.c`), `if (channels == 1)` became `if (channels == 1 && !core_audio->is_src)`. Playback doesn't change.

`build.sh` makes the second change in `~/Developer/avm-gst-fix`, the folder where the first fix was built. It checks that the first fix is still there, rebuilds the plugin, compares it with the one in the sysroot, and replaces that one only if everything matches. Backups go to `~/Developer/AVM-dist/backups-microphone`.

A fresh copy of UTM's sysroot has neither fix, so run this again after re-downloading it.

GStreamer's newest version still offers a one-channel source as stereo, so this fix should go upstream.
