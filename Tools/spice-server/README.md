# AVM's patched SPICE server library

QEMU uses SPICE's server library (`libspice-server`) to carry sound, the screen and input between AVM and Windows. AVM bundles version 0.14.3, the one in UTM's sysroot, rebuilt with one more fix.

## Why it's patched

The microphone crackled in Windows. A click landed every 170.67 milliseconds while someone was talking. That's 8192 samples at 48,000 per second, the size of SPICE's microphone buffer.

When sound reaches the end of that buffer, the rest of it goes at the beginning. SPICE copied that part from the wrong place, because it counted in bytes where it should have counted in samples. SPICE fixed it in October 2022 (commit a5d1d957, "sound: Fix pointer arithmetic in snd_record_handle_write()", by Volker Rümelin). Version 0.14.3 is older than that. UTM has since added the fix to its own patches, but AVM's copy of the sysroot is from before then.

`spice-0.14.3.patch` is UTM's whole patch file for this version, from https://github.com/utmapp/UTM/blob/main/patches/spice-0.14.3.patch, taken 2026-12-27. The microphone fix is the last patch in it.

## Building it

You need Xcode's command line tools, pkg-config, and UTM's sysroot at `~/Developer/sysroot-macos-arm64/sysroot-macOS-arm64`. Then run:

```
bash Tools/spice-server/build.sh
```

It downloads the SPICE source, checks its SHA-256, applies the patches and builds the library in `~/Developer/avm-spice-server-fix`. Then it compares the new library with the original: same name, same version numbers, same minimum macOS, same functions, and nothing new asked of macOS. It replaces the sysroot's copy only if all of that passes. The original is kept in `~/Developer/AVM-dist/backups-microphone`.

Every AVM build from that sysroot then bundles the fixed library.

## Re-downloading the sysroot

Check a fresh copy of UTM's sysroot before redoing this. A sysroot built after UTM added the fix doesn't need it.
