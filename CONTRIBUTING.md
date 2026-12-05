# Contributing

Thanks for helping! Small, focused pull requests are easiest to review.

1. Open an issue first for anything bigger than a fix, so we can agree on the approach.
2. Keep changes tested:
   - `cd app/src-tauri && cargo test` for the app
   - `bash test/config-parity.sh` if you touch configs (app and server must agree)
   - `sudo bash test/lab.sh --quick` for anything that changes how traffic flows
3. Explain *why* in the pull request, not only what.

Never commit keys: `ghostwire-keys/`, `*.pem`, `access/.sync-token` are ignored for a reason.
