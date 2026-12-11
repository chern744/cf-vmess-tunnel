# cf-vmess-tunnel

Turn a Windows PC into a **VMess proxy server** that your other devices (phone, tablet, laptop) can
reach over the internet — no port forwarding, no public IP, no router config.

The trick: [Xray-core](https://github.com/XTLS/Xray-core) serves VMess over WebSocket on localhost, and
[cloudflared](https://github.com/cloudflare/cloudflared) exposes it through a free Cloudflare *quick
tunnel* (`https://<random>.trycloudflare.com`). Clients then talk VMess/WS/TLS on port 443 to that
hostname, and their traffic exits from the machine running this project.

```
 phone / laptop                Cloudflare edge                  your PC
┌───────────────┐   vmess+ws  ┌──────────────────┐   quic     ┌──────────────────────────┐
│ v2rayNG etc.  │ ──────────► │  <name>          │ ─────────► │ cloudflared              │
│  vmess://code │    TLS 443  │  .trycloudflare  │            │   └─► 127.0.0.1:10000    │
└───────────────┘             │  .com            │            │      Xray VMess/WS (in)  │
                              └──────────────────┘            │        └─► freedom (out) │
                                                              └──────────────────────────┘
```

## Requirements

* **Windows 10/11** (PowerShell 5.1+ — built in), **or** Linux / macOS (bash + curl)
* Outbound internet access (QUIC/UDP 7844 recommended; TCP 443 fallback works)

> Verified end-to-end on Windows 11 (full run) and the bash scripts were exercised under
> Git Bash/Cygwin against the same Xray + cloudflared binaries. On a native Linux box the only
> difference is that `setup.sh` downloads the Linux builds via `curl` + `unzip`.

## Quick start

### Windows (PowerShell)

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1     # downloads Xray-core + cloudflared
powershell -ExecutionPolicy Bypass -File .\start.ps1     # starts both, prints your vmess:// code
```

### Linux / macOS (bash)

```bash
chmod +x setup.sh start.sh stop.sh test-tunnel.sh        # only needed once
./setup.sh                                               # downloads Xray + cloudflared, makes credentials
./start.sh                                               # starts both, prints your vmess:// code
```

No root required — everything runs as your user, and the VMess port only listens on `127.0.0.1`.
`setup.sh` auto-detects `x86_64`/`arm64`/`armv7` on Linux and Intel/Apple-Silicon macOS.
Ports are configurable if something is already using them:

```bash
PORT=10100 SOCKS_PORT=11808 HTTP_PORT=11809 ./setup.sh   # only affects a fresh xray-config.json
XRAY_TAG=v26.11.9 ./setup.sh                             # pin the Xray version if release detection fails
```

`start.sh` prints something like:

```
=========== VMess connection code ===========
vmess://eyJ2IjoiMiIsInBzIjoiQ0YtVHVubmVsLWFiY2QiLCJhZGQiOiJhYmNk...
============================================
Host : <random>.trycloudflare.com
UUID : 00000000-0000-0000-0000-000000000000
Path : /a1b2c3d4e5f6a7b8
```

Import that code into your client, then start it. That's it.

### Importing the code

| Client | How |
| --- | --- |
| **v2rayNG** (Android) | `+` → *Import config from clipboard* → tap the server → connect |
| **NekoBox / Matsuri** (Android) | Add profile → *Import from clipboard* |
| **v2rayN** (Windows) | *Servers* → *Import bulk URL from clipboard* |
| **Shadowrocket / Streisand** (iOS) | Paste the `vmess://` URL |
| **Sing-box / Xray CLI** | `test-tunnel.ps1` / `test-tunnel.sh` builds a config you can copy (`test-client.json`) |

The link is also written to `vmess-link.txt`, so you can copy it or generate a QR code from it.

## Everyday commands

```powershell
# Windows
.\start.ps1              # start (or reuse) the server + tunnel, print the code
.\start.ps1 -Restart     # kill old processes and get a NEW public hostname
.\start.ps1 -LinkOnly    # just reprint the current vmess:// code
.\test-tunnel.ps1        # end-to-end self-test: pushes a request through the tunnel
.\stop.ps1               # shut everything down
```

```bash
# Linux / macOS
./start.sh               # start (or reuse) the server + tunnel, print the code
./start.sh --restart     # kill old processes and get a NEW public hostname
./start.sh --link-only   # just reprint the current vmess:// code
./test-tunnel.sh         # end-to-end self-test: pushes a request through the tunnel
./stop.sh                # shut everything down
```

The bash scripts detach with `setsid`/`nohup`, so the tunnel keeps running after you close the
terminal. To keep it across reboots, wrap `./start.sh` in a systemd unit or a `@reboot` cron entry —
keeping in mind the hostname changes on every restart (see limitations).

## Files

| File | Purpose |
| --- | --- |
| `setup.ps1` / `setup.sh` | Downloads the binaries (curl, arch-aware on Linux/macOS) and generates private credentials |
| `start.ps1` / `start.sh` | Starts Xray + cloudflared, waits for the hostname, builds the `vmess://` link |
| `stop.ps1` / `stop.sh` | Stops both processes |
| `test-tunnel.ps1` / `test-tunnel.sh` | Spins up a throwaway Xray client from `vmess-link.txt` and verifies traffic flows |
| `xray-config.template.json` | Tracked config template (`__UUID__` / `__WS_PATH__` placeholders) |
| `xray-config.json` | **Generated, gitignored** — real UUID and WS path |
| `run/` | PID files so `stop.sh` knows what to kill (gitignored) |

Local SOCKS5 (`127.0.0.1:10808`) and HTTP (`127.0.0.1:10809`) inbounds are also enabled, so the server
machine itself can use the proxy locally. The VMess inbound only listens on `127.0.0.1:10000`; the
tunnel is the only way in.

## How the credentials work

* `setup.ps1` (or the first `start.ps1` run) generates a random **UUID** and a random **WebSocket path**
  into `xray-config.json`. Both are gitignored — nothing secret is committed to this repo.
* Clients authenticate with the UUID; without it the VMess handshake is rejected. The random WS path
  adds a second thing an attacker has to guess.
* Delete `xray-config.json` and re-run `start.ps1` to rotate both, then re-import the new code.

## Limitations — read this

* **Quick tunnels are ephemeral.** The `*.trycloudflare.com` hostname changes every time cloudflared
  restarts, so old `vmess://` codes stop working. Re-run `.\start.ps1` and re-import. For a stable
  hostname, use a [named tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/)
  with your own domain (needs a free Cloudflare account) — only the `--url` invocation changes.
* **No uptime guarantee.** Anonymous tunnels are rate-limited and can be throttled or cut off;
  Cloudflare's acceptable-use terms apply. This is a convenience setup, not production infrastructure.
* **Your PC is the exit node.** Everything your devices do leaves the internet through this machine's
  connection, and the traffic is attributable to it. Only run this on hardware and a network you own.
* **UDP is not carried** through this HTTP/WebSocket path (QUIC/DNS-over-UDP inside the proxy won't
  work). TCP-based proxying works fine.
* **VMess+WS is deprecated upstream.** Xray warns about both (no forward secrecy, WS vs. XHTTP), but it
  is still the most widely supported combination across clients. For new deployments consider VLESS +
  XHTTP/REALITY if your clients support it.
* Windows Firewall prompts are not needed — cloudflared makes *outbound* connections only.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `Timed out waiting for the trycloudflare hostname` | Check the cloudflared log (`logs-cloudflared-err.txt` on Windows, `logs-cloudflared.log` on Linux — cloudflared logs to stderr). Usually a network/DNS block on `*.argotunnel.com`. |
| Tunnel URL appears but the client can't connect | Run the self-test first (`.\test-tunnel.ps1` / `./test-tunnel.sh`). If that passes, the client config (UUID / path / SNI) is wrong. |
| Was working, now dead | Quick tunnel restarted. Re-run start and re-import the new code. |
| `xray`/`cloudflared` missing | Run `setup.ps1` / `setup.sh`. |
| `curl: command not found` (Linux) | `sudo apt install curl unzip` (Debian/Ubuntu) or `sudo dnf install curl unzip` (Fedora). |
| `curl: (22) ... error: 404` during `./setup.sh` | Release-tag detection failed (or the asset name changed). Pin the version to skip detection: `XRAY_TAG=v26.11.9 ./setup.sh`. |
| `Permission denied` running `./start.sh` | `chmod +x *.sh`. |
| `Text file busy` on Linux | A previous copy is still running: `./stop.sh`, then retry. |
| Everything fails after ISP/network change | Restart to get a new hostname (same UUID). |

## Legal

Provided for personal use on networks you control. You are responsible for complying with your ISP's
terms, Cloudflare's terms, and local law.
