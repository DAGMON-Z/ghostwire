// The phone/Mac profile for the sing-box apps (Android, iPhone, iPad, Mac).
// Mirrors client_profile(linux=False) in server/ghostwire.py exactly;
// test/config-parity.sh checks it.

function dnsServer(url) {
  const [scheme, host] = (url || "https://1.1.1.1").split("://");
  return { type: scheme === "udp" ? "udp" : "https", tag: "remote-dns", server: host, detour: "proxy" };
}

export function mobileProfile(a) {
  return {
    log: { level: "warn" },
    // Real addresses through the tunnel, IPv4 only (not FakeIP: browsers treat its range as
    // the local network and ask for permission on every site).
    dns: {
      servers: [dnsServer(a.dns), { type: "local", tag: "local-dns" }],
      final: "remote-dns",
      strategy: "ipv4_only",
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
    experimental: { cache_file: { enabled: true } },
  };
}
