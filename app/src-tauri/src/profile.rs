//! Access keys and connection configs.
//!
//! An access key (`gw1:...`) holds everything needed to reach one server. The app
//! builds the sing-box config itself, so each OS gets the right settings
//! (for example the nftables fast path exists only on Linux). The config mirrors
//! `client_profile()` in server/ghostwire.py, which the lab tests.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::Read;

pub const DEFAULT_TEST_URL: &str = "https://www.gstatic.com/generate_204";
pub const DEFAULT_DNS: &str = "https://1.1.1.1";

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Access {
    pub ip: String,
    pub uuid: String,
    pub pbk: String,  // Reality public key
    pub sid: String,  // Reality short id
    pub sni: String,  // Reality camouflage site
    pub hp: String,   // Hysteria2 password
    pub ho: String,   // Hysteria2 obfuscation password
    pub hs: String,   // Hysteria2 server name
    pub hop: String,  // port-hopping range, e.g. "20000:40000"
    pub cert: String, // the server's own certificate (pinned)
    #[serde(default = "default_test")]
    pub test: String,
    /// DNS used through the tunnel: "https://IP" (normal) or "udp://IP" (the lab).
    #[serde(default = "default_dns", skip_serializing_if = "is_default_dns")]
    pub dns: String,
}

fn default_test() -> String {
    DEFAULT_TEST_URL.into()
}
fn default_dns() -> String {
    DEFAULT_DNS.into()
}
fn is_default_dns(d: &String) -> bool {
    d == DEFAULT_DNS
}

fn dns_server(url: &str) -> Value {
    let (scheme, host) = url.split_once("://").unwrap_or(("https", url));
    let kind = if scheme == "udp" { "udp" } else { "https" };
    json!({"type": kind, "tag": "remote-dns", "server": host, "detour": "proxy"})
}

/// Accepts a `gw1:` key, or a profile JSON made by the server (ghostwire-linux.json).
pub fn parse(input: &str) -> Result<Access, String> {
    let text = input.trim();
    let access = if let Some(body) = text.strip_prefix("gw1:") {
        let raw = URL_SAFE_NO_PAD
            .decode(body.trim().trim_end_matches('=').as_bytes())
            .map_err(|_| "This key is damaged. Copy the whole line again.".to_string())?;
        let mut json_text = String::new();
        flate2::read::ZlibDecoder::new(&raw[..])
            .read_to_string(&mut json_text)
            .map_err(|_| "This key is damaged. Copy the whole line again.".to_string())?;
        serde_json::from_str::<Access>(&json_text).map_err(|e| format!("Unsupported key: {e}"))?
    } else if text.starts_with('{') {
        from_profile(text)?
    } else {
        return Err("That isn't a Ghostwire key. It starts with gw1:".into());
    };
    if access.ip.is_empty() || access.uuid.is_empty() || access.hp.is_empty() || access.cert.is_empty() {
        return Err("This key is missing parts. Copy it again from your server.".into());
    }
    Ok(access)
}

fn from_profile(text: &str) -> Result<Access, String> {
    let p: Value = serde_json::from_str(text).map_err(|_| "This file isn't a valid profile.".to_string())?;
    let outbounds = p["outbounds"].as_array().ok_or("This profile has no servers in it.")?;
    let find = |tag: &str| outbounds.iter().find(|o| o["tag"] == tag).cloned().unwrap_or(Value::Null);
    let (hy, re, auto) = (find("hysteria2"), find("reality"), find("auto"));
    if hy.is_null() || re.is_null() {
        return Err("This profile wasn't made by a Ghostwire server.".into());
    }
    let s = |v: &Value| v.as_str().unwrap_or_default().to_string();
    let cert = hy["tls"]["certificate"]
        .as_array()
        .map(|lines| lines.iter().filter_map(|l| l.as_str()).collect::<Vec<_>>().join("\n"))
        .unwrap_or_else(|| s(&hy["tls"]["certificate"]));
    Ok(Access {
        ip: s(&hy["server"]),
        uuid: s(&re["uuid"]),
        pbk: s(&re["tls"]["reality"]["public_key"]),
        sid: s(&re["tls"]["reality"]["short_id"]),
        sni: s(&re["tls"]["server_name"]),
        hp: s(&hy["password"]),
        ho: s(&hy["obfs"]["password"]),
        hs: s(&hy["tls"]["server_name"]),
        hop: hy["server_ports"][0].as_str().unwrap_or("20000:40000").to_string(),
        cert,
        test: auto["url"].as_str().unwrap_or(DEFAULT_TEST_URL).to_string(),
        dns: p["dns"]["servers"]
            .as_array()
            .and_then(|servers| servers.iter().find(|d| d["tag"] == "remote-dns"))
            .map(|d| format!("{}://{}", if d["type"] == "udp" { "udp" } else { "https" }, s(&d["server"])))
            .unwrap_or_else(default_dns),
    })
}

/// Where the app gets its access automatically: `access-url.txt` next to the app
/// (written by the Linux installer), else the address built into the app.
pub fn access_url() -> Option<String> {
    let beside = std::env::current_exe().ok()?.parent()?.join("access-url.txt");
    std::fs::read_to_string(beside)
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| s.starts_with("https://") || s.starts_with("http://"))
        .or_else(|| option_env!("GHOSTWIRE_ACCESS_URL").map(|s| s.trim().to_string()).filter(|s| !s.is_empty()))
}

/// Asks the access service for this device's own login. No account, no personal
/// data: only a random device id made by the app.
pub fn fetch_access(url: &str, device: &str) -> Result<Access, String> {
    let endpoint = format!("{}/v1/access", url.trim_end_matches('/'));
    let resp = ureq::post(&endpoint)
        .timeout(std::time::Duration::from_secs(20))
        .send_json(json!({ "device": device }));
    let body: Value = match resp {
        Ok(r) => r.into_json().map_err(|_| "The access service sent a bad reply.".to_string())?,
        Err(ureq::Error::Status(_, r)) => {
            let v: Value = r.into_json().unwrap_or(Value::Null);
            return Err(v["error"].as_str().unwrap_or("The access service refused.").to_string());
        }
        Err(_) => return Err("Couldn't reach the Ghostwire access service. Check your internet.".into()),
    };
    let access: Access = serde_json::from_value(body["access"].clone())
        .map_err(|_| "The access service sent a bad reply.".to_string())?;
    parse(&encode(&access)) // same checks as a pasted key
}

/// A random id for this install (not tied to the person or the hardware).
pub fn new_device_id() -> String {
    let mut b = [0u8; 16];
    getrandom::getrandom(&mut b).expect("no system randomness");
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// The `gw1:` form of an access key (for sharing, and for the phone app later).
pub fn encode(a: &Access) -> String {
    use flate2::{write::ZlibEncoder, Compression};
    use std::io::Write;
    let mut enc = ZlibEncoder::new(Vec::new(), Compression::best());
    enc.write_all(serde_json::to_string(a).unwrap_or_default().as_bytes()).ok();
    format!("gw1:{}", URL_SAFE_NO_PAD.encode(enc.finish().unwrap_or_default()))
}

/// The full sing-box config for THIS computer.
/// `mode`: "auto" | "hysteria2" | "reality". `api_port`/`secret`: local control API.
pub fn build_config(a: &Access, mode: &str, api_port: u16, secret: &str) -> Value {
    let linux = cfg!(target_os = "linux");
    // Some Linux systems have IPv6 switched off; the VPN must still start there.
    let ipv6 = !linux || std::path::Path::new("/proc/net/if_inet6").exists();
    build_config_for(a, mode, api_port, secret, linux, ipv6)
}

pub fn build_config_for(a: &Access, mode: &str, api_port: u16, secret: &str, linux: bool, ipv6: bool) -> Value {
    let hysteria2 = json!({
        "type": "hysteria2", "tag": "hysteria2", "server": a.ip,
        "server_ports": [a.hop], "hop_interval": "30s",
        "password": a.hp,
        "obfs": {"type": "salamander", "password": a.ho},
        "tls": {"enabled": true, "server_name": a.hs, "alpn": ["h3"],
                "certificate": a.cert.trim().lines().collect::<Vec<_>>()},
    });
    let reality = json!({
        "type": "vless", "tag": "reality", "server": a.ip, "server_port": 443,
        "uuid": a.uuid, "flow": "xtls-rprx-vision", "packet_encoding": "xudp",
        "tls": {"enabled": true, "server_name": a.sni,
                "utls": {"enabled": true, "fingerprint": "chrome"},
                "reality": {"enabled": true, "public_key": a.pbk, "short_id": a.sid}},
    });
    let mut tun = json!({
        "type": "tun", "tag": "tun-in", "interface_name": "ghostwire",
        "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
        "mtu": 9000, "auto_route": true, "strict_route": true,
    });
    if linux {
        tun["auto_redirect"] = json!(true);
    }
    if !ipv6 {
        tun["address"] = json!(["172.19.0.1/30"]);
    }
    let mode = if ["auto", "hysteria2", "reality"].contains(&mode) { mode } else { "auto" };
    json!({
        "log": {"level": "warn", "timestamp": true},
        // Real addresses through the tunnel, IPv4 only. Not FakeIP: browsers treat its
        // 198.18.0.0/15 range as the local network and ask for permission on every site.
        "dns": {
            "servers": [dns_server(&a.dns), {"type": "local", "tag": "local-dns"}],
            "final": "remote-dns",
            "strategy": "ipv4_only",
        },
        "inbounds": [tun],
        "outbounds": [
            {"type": "selector", "tag": "proxy", "outbounds": ["auto", "hysteria2", "reality"], "default": mode},
            {"type": "urltest", "tag": "auto", "outbounds": ["hysteria2", "reality"],
             "url": a.test, "interval": "20s", "tolerance": 80},
            hysteria2,
            reality,
            {"type": "direct", "tag": "direct"},
        ],
        "route": {
            "rules": [
                {"action": "sniff"},
                {"protocol": "dns", "action": "hijack-dns"},
                {"ip_is_private": true, "outbound": "direct"},
                {"ip_cidr": ["::/0"], "action": "reject"},
            ],
            "final": "proxy",
            "auto_detect_interface": true,
            "default_domain_resolver": "local-dns",
        },
        "experimental": {
            "cache_file": {"enabled": true},
            "clash_api": {"external_controller": format!("127.0.0.1:{api_port}"), "secret": secret},
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Access {
        Access {
            ip: "203.0.113.9".into(), uuid: "u".into(), pbk: "p".into(), sid: "s".into(),
            sni: "www.example.com".into(), hp: "hp".into(), ho: "ho".into(), hs: "www.bing.com".into(),
            hop: "20000:40000".into(), cert: "-----BEGIN-----\nabc\n-----END-----".into(),
            test: DEFAULT_TEST_URL.into(), dns: DEFAULT_DNS.into(),
        }
    }

    #[test]
    fn key_round_trip() {
        let a = sample();
        assert_eq!(parse(&encode(&a)).unwrap(), a);
    }

    #[test]
    fn profile_round_trip() {
        let a = sample();
        let cfg = build_config(&a, "reality", 9090, "x");
        assert_eq!(parse(&cfg.to_string()).unwrap(), a);
        assert_eq!(cfg["outbounds"][0]["default"], "reality");
    }

    #[test]
    fn works_without_ipv6() {
        let cfg = build_config_for(&sample(), "auto", 1, "x", true, false);
        assert_eq!(cfg["inbounds"][0]["address"], json!(["172.19.0.1/30"]));
        assert!(cfg["dns"].to_string().find("fakeip").is_none());
        assert_eq!(cfg["inbounds"][0]["auto_redirect"], true);
        let win = build_config_for(&sample(), "auto", 1, "x", false, true);
        assert!(win["inbounds"][0].get("auto_redirect").is_none());
    }

    #[test]
    fn lab_dns_round_trip() {
        let mut a = sample();
        a.dns = "udp://203.0.113.2".into();
        assert_eq!(parse(&encode(&a)).unwrap(), a);
        let cfg = build_config(&a, "auto", 1, "x");
        assert_eq!(cfg["dns"]["servers"][0]["type"], "udp");
        assert_eq!(parse(&cfg.to_string()).unwrap(), a);
    }

    #[test]
    fn rejects_garbage() {
        assert!(parse("hello").is_err());
        assert!(parse("gw1:!!!").is_err());
    }
}
