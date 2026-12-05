// The phone/Mac profile for the sing-box apps (Android, iPhone, iPad, Mac).
// Mirrors client_profile(linux=False) in server/ghostwire.py exactly;
// test/config-parity.sh checks it.

export function mobileProfile(a) {
  return {
    log: { level: "warn" },
    dns: {
      servers: [
        { type: "https", tag: "remote-dns", server: "1.1.1.1", detour: "proxy" },
        { type: "local", tag: "local-dns" },
        { type: "fakeip", tag: "fakeip", inet4_range: "198.18.0.0/15", inet6_range: "fc00::/18" },
      ],
      rules: [{ query_type: ["A", "AAAA"], action: "route", server: "fakeip" }],
      final: "remote-dns",
    },
    inbounds: [{
      type: "tun", tag: "tun-in",
      address: ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
      mtu: 9000, auto_route: true, strict_route: true,
    }],
    outbounds: [
      { type: "selector", tag: "proxy", outbounds: ["auto", "hysteria2", "reality"], default: "auto" },
      { type: "urltest", tag: "auto", outbounds: ["hysteria2", "reality"], url: a.test, interval: "20s", tolerance: 80 },
      {
        type: "hysteria2", tag: "hysteria2", server: a.ip,
        server_ports: [a.hop], hop_interval: "30s",
        password: a.hp,
        obfs: { type: "salamander", password: a.ho },
        tls: { enabled: true, server_name: a.hs, alpn: ["h3"], certificate: a.cert.trim().split("\n") },
      },
      {
        type: "vless", tag: "reality", server: a.ip, server_port: 443,
        uuid: a.uuid, flow: "xtls-rprx-vision", packet_encoding: "xudp",
        tls: {
          enabled: true, server_name: a.sni,
          utls: { enabled: true, fingerprint: "chrome" },
          reality: { enabled: true, public_key: a.pbk, short_id: a.sid },
        },
      },
      { type: "direct", tag: "direct" },
    ],
    route: {
      rules: [
        { action: "sniff" },
        { protocol: "dns", action: "hijack-dns" },
        { ip_is_private: true, outbound: "direct" },
        { ip_cidr: ["::/0"], action: "reject" },
      ],
      final: "proxy",
      auto_detect_interface: true,
      default_domain_resolver: "local-dns",
    },
    experimental: { cache_file: { enabled: true, store_fakeip: true } },
  };
}
