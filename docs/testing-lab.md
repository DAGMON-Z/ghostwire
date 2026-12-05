# Testing lab

The lab runs the real server and client configs on one Linux machine, inside three
isolated network namespaces (phone ↔ server ↔ internet), with bad networks and censorship
simulated in between. No server or second device needed.

```bash
sudo pacman -S sing-box iproute2 iptables-nft python curl openssl   # Arch
sudo bash test/lab.sh            # fiber / mobile / bad network + censorship test (~6 min)
sudo bash test/lab.sh --quick    # mobile conditions only (~2 min)
sudo bash test/lab.sh --hold     # keep the lab running to try things by hand
```

What it does:
- generates keys and configs with the real generator (`server/ghostwire.py`);
- simulates delay, jitter, loss and a speed cap with `netem` (loss only if netem is missing);
- measures no VPN, Hysteria2, Turbo and Reality (and AmneziaWG if installed) as a % of the
  no-VPN speed;
- confirms port hopping;
- blocks UDP in the middle of a download and times the automatic switch to Reality.

`LAB_KEEP_LOGS=1` keeps the logs. The lab removes everything it creates, even when stopped
with Ctrl+C.

In hold mode you can act as the phone:
```bash
sudo ip netns exec gw-phone curl http://web.lab/blob -o /dev/null
sudo ip netns exec gw-phone python3 client/speedtest.py PROFILE \
     --target http://web.lab/blob --direct-target http://203.0.113.2/blob --skip-ip-check
```
