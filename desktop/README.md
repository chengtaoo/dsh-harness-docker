# DeepSeek Harness Windows offline desktop build

This directory adds a reproducible Windows x64 desktop build lane to the existing
Docker wrapper. The desktop application itself is built from the official
DeepSeek Harness source; this repository does not reimplement or replace the
official Electron shell.

Pinned upstream release: `dsh-v0.3.0-rc.2` (commit
`3c8592f5417a5cb74e52832ac656260f3a3b58ee`).

## Build on a connected Windows x64 machine

Use PowerShell 7, Node 24, Git, Python, Visual C++ Build Tools, Windows SDK,
.NET SDK and `tar`. Run:

```powershell
.\desktop\build-windows.ps1
```

The script checks out the pinned upstream tag, installs the locked dependency
graph, and creates both the unsigned NSIS installer and an unpacked directory.
The resulting files are under `desktop\artifacts\` and include SHA-256 files.

The installer contains Electron, the bundled dsh runtime, pnpm and native
helpers. After copying the installer to an isolated Windows machine, no npm,
GitHub or other Internet access is needed for installation or application
startup. Model providers, API endpoints and plugins still need whatever
internal services they depend on.

## Offline installation

Run the generated `deepseek-harness-*-win-x64-unsigned.exe` as an administrator
or for the current user, then launch DeepSeek Harness from the Start menu. Keep
the adjacent `.sha256` file and verify it before transfer. The unpacked
directory is useful for portable testing and troubleshooting.

Unsigned builds are intended for this private/intranet distribution and may
trigger Windows SmartScreen. They are not an official DeepSeek-signed release.
