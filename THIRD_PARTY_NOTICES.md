# Third-Party Notices

This project's own source code is licensed under the MIT License (see [LICENSE](LICENSE)).

Pre-built portable release archives (`scrcpy-launcher-v*-win64.zip`) bundle the official Windows release of **scrcpy** (including `adb` and its runtime libraries) in `bin/scrcpy/` for out-of-the-box convenience. Full license texts are included in this repository under `licenses/` and are bundled into portable packages as well:

- **scrcpy** (`scrcpy.exe`, `scrcpy-server`) — https://github.com/Genymobile/scrcpy
  - Copyright (C) 2018 Genymobile / Romain Vimont
  - Licensed under the Apache License, Version 2.0 (`bin/scrcpy/LICENSE.txt` in portable packages, and [licenses/Apache-2.0.txt](licenses/Apache-2.0.txt)).
- **Android Debug Bridge (adb)** (`adb.exe`, `AdbWinApi.dll`, `AdbWinUsbApi.dll`) — included with the official scrcpy Windows build (Android SDK Platform-Tools)
  - Licensed under the Apache License, Version 2.0 ([licenses/Apache-2.0.txt](licenses/Apache-2.0.txt)).
- **FFmpeg** (`avcodec-*.dll`, `avformat-*.dll`, `avutil-*.dll`, `swresample-*.dll`) — https://ffmpeg.org/
  - Licensed under the GNU Lesser General Public License (LGPL) version 2.1 or later ([licenses/LGPL-2.1.txt](licenses/LGPL-2.1.txt)).
  - Redistributed unmodified as shared libraries from the official scrcpy Windows build. The scrcpy 5.1 build reports FFmpeg 9.1 (DLL versions: avcodec 63.24.100, avformat 63.16.100, avutil 61.19.100, swresample 7.6.100). Corresponding FFmpeg source code is available at https://github.com/FFmpeg/FFmpeg, and the scrcpy build scripts/release packaging are available at https://github.com/Genymobile/scrcpy.
- **libusb** (`libusb-1.0.dll`) — https://libusb.info/ (https://github.com/libusb/libusb)
  - Licensed under the GNU Lesser General Public License (LGPL) version 2.1 or later ([licenses/LGPL-2.1.txt](licenses/LGPL-2.1.txt)).
  - Redistributed unmodified as a shared library from the official scrcpy Windows build. The scrcpy 5.1 build reports libusb 1.0.30. Corresponding source code is available at https://github.com/libusb/libusb.
- **SDL3** (`SDL3.dll`) — https://libsdl.org/ (https://github.com/libsdl-org/SDL)
  - Licensed under the zlib License, reproduced in [licenses/SDL3.txt](licenses/SDL3.txt). The scrcpy 5.1 build reports SDL3 3.4.22.

The license texts under `licenses/` are included for convenience; the upstream projects' own licenses govern. If you redistribute a portable package, keep `THIRD_PARTY_NOTICES.md`, `LICENSE`, and the `licenses/` directory together with it.
