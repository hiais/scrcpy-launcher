# Security Policy

## Supported Versions

Security fixes are applied to the latest release on `main` (currently the `0.5.x` series). Older releases may not receive fixes.

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities.

Use GitHub's private vulnerability reporting: open the repository's **Security** tab and choose **Report a vulnerability**. If that option is unavailable, contact the maintainer privately via GitHub ([@hiais](https://github.com/hiais)).

Please include:

- affected version or commit
- reproduction steps
- impact and any suggested fix
- desensitized logs if relevant (remove IP addresses, device serials, local paths)

This is a personal project maintained on a best-effort basis; reports will be acknowledged as soon as possible and coordinated disclosure is appreciated.

## Scope

- **In scope**: the launcher's PowerShell/C# code, scripts, shortcuts, and release/packaging workflows in this repository.
- **Out of scope**: vulnerabilities in upstream `scrcpy`, `adb`, FFmpeg, `libusb`, SDL3, or the Android OS — please report those to the respective upstream projects.
- **Wireless ADB note**: enabling `adb tcpip 5555` intentionally exposes a legacy ADB TCP port on the phone's network. Use it only on trusted LANs. Issues that require an attacker to already have local user/admin access are generally not treated as vulnerabilities.
