# Third-party software

Ghostwire's own code is MIT-licensed (see [LICENSE](LICENSE)). The apps also ship or use:

| Component | Use | License | Source |
|---|---|---|---|
| sing-box 1.14.7 | VPN engine, shipped unmodified as `ghostwire-core` | GPL-3.0-or-later | https://github.com/SagerNet/sing-box |
| Tauri 2 | Desktop app framework | MIT / Apache-2.0 | https://github.com/tauri-apps/tauri |
| AmneziaWG | Optional kernel route on the server | GPL-2.0 / MIT | https://github.com/amnezia-vpn |
| Cloudflare Wrangler | Deploys the access service | MIT / Apache-2.0 | https://github.com/cloudflare/workers-sdk |

sing-box runs as a separate program; its complete source code for the shipped version is
available at the link above (tag `v1.14.7`).
