# Building

## With GitHub Actions (recommended)

**Actions → Build apps → Run workflow** builds:
- Linux: `.deb`, `.rpm` and the universal `ghostwire-linux-x86_64.tar.gz` (built on
  Ubuntu 22.04 so it runs on older distros too);
- Windows: the NSIS installer `Ghostwire_x.y.z_x64-setup.exe`.

The files appear at the bottom of the run. Pushing a tag publishes a Release:
```bash
git tag v0.1.0 && git push origin v0.1.0
```
Set the repository variable `GHOSTWIRE_ACCESS_URL` first so the apps get access by themselves.

## Locally (Linux)

```bash
# Arch: sudo pacman -S webkit2gtk-4.1 rust nodejs npm
# Ubuntu: sudo apt install libwebkit2gtk-4.1-dev libgtk-3-dev librsvg2-dev
cd app
mkdir -p src-tauri/binaries
cp "$(command -v sing-box)" src-tauri/binaries/ghostwire-core-x86_64-unknown-linux-gnu
npm ci
GHOSTWIRE_ACCESS_URL=https://... npx tauri build --bundles deb rpm
bash packaging/linux/make-tarball.sh src-tauri/target/release/ghostwire \
     src-tauri/binaries/ghostwire-core-x86_64-unknown-linux-gnu dist
```

Tests: `cd app/src-tauri && cargo test`.

Headless mode, useful for testing and servers:
```bash
ghostwire --headless KEY_OR_FILE_OR_ACCESS_URL [--mode auto|hysteria2|reality] [--seconds 30]
ghostwire --headless KEY_OR_FILE --print-config     # the sing-box config it would use
```
