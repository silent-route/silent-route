# Silent Route

A macOS client for [sing-box](https://github.com/SagerNet/sing-box) — with [Xray](https://github.com/XTLS/Xray-core) next to it for VLESS Reality — that decides — per site, address, list, app and port — which tunnel or proxy each piece of traffic takes, and backs it with a pf kill switch, so nothing leaves the Mac by a path you didn't choose.

I wrote it because I needed several exits at once — some traffic direct, some through one server, some through another — and no client did that together with a kill switch I could trust.

Intel and Apple Silicon, macOS 14 Sonoma through macOS 27 Golden Gate.

[Releases](../../releases)

**Status:** beta. The core and the helper pass an end-to-end test on a real Mac; the interface still changes. If the network ever ends up in a bad state, see [Recovery](#recovery).

## Features

**Routing**
- A profile holds servers and routes. Servers: Hysteria2, VLESS (incl. Reality), Trojan, Shadowsocks, VMess, SOCKS5, HTTP, HTTPS — from a share link, by hand, or pasted in the usual seller formats (`host:port:user:pass`, `user:pass@host:port`…). Link options sing-box can't do are reported, not dropped. The **Server Library** keeps servers apart from profiles; a profile takes a copy (Add Server › From Library), so it stays whole when exported. Servers get into the library by hand or from a profile (Add Server › From Profile). **Check** connects to a server on its own, past the VPN, and shows where traffic comes out; **Check All** checks every server of a list, a few at a time. A result says how long ago it was found and goes after an hour. **Copy Link** gives any server back as a standard share link — one added by hand too — to pass on.
- A route matches by domain, IP/CIDR, lists you add (`list:name`), local network addresses, app, port and protocol, and sends traffic direct, blocks it, or through an ordered list of servers — the first that answers carries it. Its apps and its sites each match on their own (an app's traffic anywhere, a site from any app); ports and protocol narrow both. Routes are checked top to bottom; *Everything else* is last, and goes wherever you set it — through servers, direct or blocked. A new profile starts with it direct, so one app through a tunnel and the rest untouched works as is.
- A route that sends addresses direct for every app (a country's networks, say) is handed to macOS's routing table, which decides each packet by where it goes. A torrent client or a call that talks to many hosts from one socket is then split correctly: those addresses direct, the rest through the tunnel. Sites of routes through servers above it get stand-in addresses while the VPN is on, so they still go their route whatever their real address.
- **Lists** of sites or addresses — a country's networks, a list of blocked sites — are added to a profile by their web address (Network › Lists): a sing-box rule-set (`.srs` or `.json`) or plain text, one site or address per line (v2fly and Clash styles too). Nothing is built in; the lists travel with the profile when it is shared, and **Update Now** fetches new versions (they are also checked daily). For example, to send a country's addresses direct, add a list `geoip-cn` with the address `https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs` and put `list:geoip-cn` into a direct route.
- **Apple web content** is a route setting of its own: the web pages shown by Safari, Mail, the App Store and other Apple apps load through one shared macOS process (`com.apple.WebKit.Networking`) and cannot be told apart, so this one setting decides where they go — set in the route only, never from Monitor, with a warning: those apps then depend on that route. Nothing on the Mac is changed; turning the VPN off or Emergency Restore puts everything back. Safari itself can be listed like any app (it runs from the system cryptex; both its paths are matched); its pages follow the setting, which the app points out.
- Switch profiles from the menu bar (Profile, a submenu) while connected; create one from the toolbar's + or a right-click on the sidebar's profiles, delete the selected one with ⌘⌫ (after a confirmation); edits to the profile in use apply on Save, no reconnect needed. Unsaved edits stay while you look at other pages and profiles (the profile is marked *Edited*); before such a profile is used, and before the app quits, it asks to save or discard them. Save and Revert appear in the toolbar while there are changes, and are in the File menu, with shortcuts you can change in Settings (⇧⌘S and ⇧⌘R). Profiles export as `.srprofile` files (they contain credentials).

**Protection**
- Each route has its own kill switch: when none of its servers answer, its traffic is blocked or goes direct. The addresses a route sends direct are let out only while the tunnel is up. With one on any active route, blocking starts the moment the VPN is turned on. Turning on doesn't wait for the servers: the rules hold at once, and each route moves to the first of its servers that answers. If none answers, the VPN stays on and keeps trying, blocking what the kill switches block. If sing-box itself can't start, the network is left as it was.
- No DNS leaks: while the VPN is on, macOS asks sing-box (on this Mac's port 53, closed to the network), and only sing-box may ask the router. Local names (`nas.lan`, zones you choose) still work. Names of private addresses (192.168.x.x, 10.x.x.x and the like) never go through a tunnel: the router answers them when the local network is reachable directly, otherwise no one does. Saved network settings are never changed.
- Hotel and café Wi-Fi: the VPN stays on behind its kill switch and offers **Open Login Page** — a small window whose traffic alone goes out directly.
- Short drops (a Wi-Fi switch, sleep) don't restart sing-box: it restarts only after 12 seconds without an answer, and a server counts as down after two missed checks in a row.
- After sleep, or on another network under the tunnel, sessions with the servers start anew at once, before anything is sent: a QUIC server (Hysteria2, TUIC) forgets a session that went silent, and one kept through many sleeps can stay slow.
- Nothing starts on its own, not even after a reboot, and nothing Silent Route sets up survives one.

**Monitor**
- Throughput over the whole session, traffic per app, and every open connection with its route and server — laid out like Activity Monitor, every column sortable.
- Right-click a row to **Pin to Top** (an app, or an app's traffic to a site) or **Add to Route…** — the app, or the connection's site, into an existing or new route of any profile, saved at once.

**Everything else**
- Profiles belong to each macOS user; on a shared Mac nobody sees another's servers or passwords.
- Session logs in `~/Library/Logs/Silent Route` (owner-only; the last 30 sessions by default, any number from 0 to 1000 in Settings › Advanced; at most 4 MB each), shown under Logs with a problems filter and export without addresses. The running session's file is append-only while it is written, so a cleaning app cannot cut it short; files such an app empties are removed. Optionally every connection is logged (Settings › Advanced).
- Notifications when a route fails over, goes direct, is blocked or recovers.
- Advanced options, off by default: tunnel MTU, multiplexing, TLS fragmentation for direct routes, UDP through a SOCKS5 proxy.
- A native Mac app by Apple's Human Interface Guidelines: the VPN switch at the top of the sidebar, actions in the toolbar and the menu bar with shortcuts, Liquid Glass on macOS 26.
- The menu bar menu opens over other apps' full-screen windows too, on any display, while the app keeps its Dock icon: the menu bar item lives in a small agent of its own (see Design). Settings › General › Show in Dock: always, or only while a window is open.
- The menu bar icon shows how the VPN is doing: circling arrows with an exclamation mark while it turns on and its servers are first checked; a blue planet when every route goes through the first server of its list; a yellow one when such a server doesn't answer (the menu says which, and whether its traffic is on a backup server, direct or blocked); orange arrows while it reconnects with no server answering.

What changed in each version: [CHANGELOG.md](CHANGELOG.md).

### A word of caution about server lists

When a route moves to its next server, your IP address changes mid-session. Banks, payment systems, marketplaces and AI services may then log you out or flag the account. For those, give the route a single server and turn its kill switch on: no connection is better than a sudden change of address.

### Protocols

What Silent Route can connect through, by link or by hand:

| Protocol | What is supported |
|---|---|
| VLESS | TLS or Reality, XTLS Vision flow; TCP, WebSocket, gRPC, HTTPUpgrade and HTTP/2 transports; multiplexing without Vision |
| VMess | the same transports, with or without TLS; multiplexing |
| Trojan | the same transports and TLS; multiplexing |
| Shadowsocks | AEAD and 2022 methods; obfs-local and v2ray-plugin; multiplexing |
| Hysteria2 | Salamander obfuscation, port hopping |
| SOCKS5, HTTP, HTTPS | with or without a login; UDP through SOCKS5 when turned on |

Links come in the usual forms: `vless://`, `vmess://` (base64 JSON), `trojan://`, `ss://` (SIP002 and the older base64 form), `hysteria2://` or `hy2://`, `socks5://`, `http://`, `https://`, and the seller formats `host:port:user:pass` and `user:pass@host:port`.

sing-box can do more than Silent Route offers. Not supported yet:

- **Protocols:** TUIC, Hysteria (version 1), AnyTLS, ShadowTLS, WireGuard, NaiveProxy, SSH, Tor, and the newer types such as Snell.
- **Transports:** QUIC (the V2Ray kind).
- **Options:** the old Shadowsocks stream ciphers (`aes-256-cfb` and the like); Hysteria2 certificate pinning (`pinSHA256`): such a link is refused rather than connected without the pin.

VLESS Reality servers (over TCP or gRPC) are carried by Xray, Reality's own implementation, so its newer options work: post-quantum Reality verification (`pqv`), the hybrid X25519MLKEM768 key exchange, the spider path (`spx`). See [Xray](#xray). Other Xray-only parameters are still not supported: the XHTTP transport, VLESS encryption, and TLS fragmentation of a Reality handshake (see [Known limitations](#known-limitations)).

### Xray

sing-box 1.13's Reality fails the handshake with servers on recent Xray (`reality verification failed`), so Silent Route runs Xray (pinned, 26.11.9) next to sing-box for VLESS Reality servers over TCP or gRPC without multiplexing. sing-box stays the engine: the TUN, DNS, the routes, the kill switch and the server checks are its, as for every server.

- To sing-box, each such server is a SOCKS proxy on 127.0.0.1, one port per server, with a fresh password at every start. Routes, failover and the menu treat it as any other server.
- Xray never touches the network itself: it reaches its servers back through a SOCKS port of sing-box's that sends them direct, before any route of the profile. So sing-box resolves the server's name outside every tunnel, binds to the physical interface and follows the Mac from one network to another, and pf's kill switch sees only sing-box going out.
- The two run as one engine: started together (Xray first, ready once it listens), and when either ends the other is stopped and the helper reconnects both behind the kill switch. Its warnings go to the session log.
- The cost: two hops on 127.0.0.1. On a home connection behind DPI, the speed through them was within 3% of Xray alone on the same server.

### Known limitations

- **Routes by app above a direct route by address.** macOS sends those addresses direct for every app, so a route above by app does not hold them back. The app notes it under the route.
- **Traffic to addresses sent direct by macOS is not in Monitor**: it never passes sing-box.
- **A direct route limited to some apps, ports or one protocol stays with sing-box**, which decides a UDP socket once, by the first address it sends to. A program that talks to many hosts from one socket (a torrent client, a call) sends all of it the way of the first one such a route matches.
- **Stand-in addresses after turning the VPN off.** Sites that got one (`198.18.0.0/15`) open again as soon as the app looks the name up anew, usually within seconds.
- **Reality servers behind DPI that reads the server name.** Some networks block a Reality connection by the server name in its first TLS message. Xray-based clients get through by splitting that message (TLS fragmentation). Silent Route does not turn that on for Xray yet, so it cannot connect to such a server from such a network. Where possible, use the same server over another protocol: VLESS or Trojan with ordinary TLS, or Hysteria2.

## Installation

1. Download `Silent-Route-<version>.dmg` from [Releases](../../releases) and copy the app to Applications.
2. The app is not notarized (there is no Apple Developer account behind it), so remove the quarantine attribute:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Silent Route.app"
   ```

   or open it once and click Open Anyway in System Settings → Privacy & Security.
3. Launch it and click **Install Helper…** (administrator password): a root launchd daemon that runs sing-box and pf.

### Updating

Silent Route looks for a new version every 6 hours (2 to 48, Settings › Updates) and offers it in the menu bar; with automatic checks off it neither looks nor offers, and Check Now still works. Settings › Updates (or Silent Route › Check for Updates…) downloads the release, verifies its SHA-256 and signature, updates the helper (administrator password), replaces the app and relaunches it. Profiles are kept, with the last ten copies in `/Library/Application Support/Silent Route/backups/`.

If the VPN was on with a kill switch, traffic stays blocked while the helper is replaced and the VPN comes back by itself; **Cancel** turns it off instead. With the VPN off, the network isn't touched. If the new helper fails, the old one is put back; if neither starts, the block stays until you choose **Restore Network** or restart the Mac.

### Uninstalling

Settings › Uninstall Silent Route…, the `Uninstall Silent Route.command` in `/Library/Application Support/Silent Route/`, or an app cleaner such as AppCleaner (the helper notices, restores the network and removes itself). All remove the helper, profiles, the `_silentroute` group and `sroute`; session logs too, unless you choose to keep them.

### Recovery

**Emergency Restore** (menu bar, or ⇧⌘⌫) stops the VPN, removes the pf rules and repairs the default route. From Terminal: `sroute panic`.

## Design

<p align="center"><img src="docs/images/design.svg" alt="Silent Route design: the app talks to the root helper over XPC; the helper runs sing-box and the pf kill switch"></p>

- **The helper owns all state.** The app sends typed requests over XPC, from clients signed with the helper's certificate; the helper builds the sing-box config and pf rules itself and never accepts raw ones. Profiles are kept per user in `/Library/Application Support/Silent Route/users/<uid>/` (root only).
- **Kill switch:** sing-box runs with the `_silentroute` group, and the pf anchor `com.apple/silentroute` passes only that group's traffic on physical interfaces (plus loopback, DHCP, optionally the LAN, and while the tunnel is up the addresses routes send direct). Anything not sent by sing-box is dropped, whatever the routing table says. The main ruleset and other anchors are left alone.
- **Direct by address:** the TUN leaves a direct route's addresses out of its routes, and pf lets the same ones out; both come from one snapshot of the lists, taken at each start. Emergency Restore removes whatever routes a killed sing-box left.
- **Failover:** every 10 seconds the helper measures the servers in use through the clash API and picks, per route, the first that answers. If sing-box exits, the pf rules stay and the helper reconnects with backoff.
- **Integrity:** binaries are copied into root-owned directories, and the SHA-256 of sing-box and Xray is checked against `singbox.pin` and `xray.pin` before each launch. Logs are written into the user's folder without following symlinks, as new 0600 files.
- **Menu bar agent:** macOS lets only apps without a Dock icon show menus over another app's full-screen window — the system's own menu bar items belong to such agents too. So the menu bar item lives in `Silent Route Menu.app` (`Contents/Helpers`, `LSUIElement`), which the app starts with one end of a socket pair as its standard input; nothing else can talk on it. The agent only shows the app's state and hands every click back; the app stays the one place where things happen (unsaved changes, alerts, updates), so the agent never talks to the helper. An agent that crashes or hangs is restarted; if it keeps failing, the app shows the item itself, as before. The agent quits with the app.
- **Lists:** the helper downloads a profile's lists into a root-only folder, checks the ones profiles use daily (and removes those no profile uses any more), and swaps a file only after sing-box has read it whole; a running VPN picks up a new version without reconnecting.

### sing-box version

Silent Route ships sing-box 1.13.16 and stays on it for now. The current sing-box is 1.14 (1.14.11 in December 2026), and 1.15 is in beta.

- **Hysteria2 on 1.14.** An earlier Silent Route release moved to sing-box 1.14. On some networks its Hysteria2 connections then dropped and reconnected over and over; 1.13.16 on the same networks did not. The likely cause is in quic-go, the QUIC library inside sing-box. Since 1.14, sing-box hands quic-go the UDP socket itself, so quic-go probes the path MTU with packets that may not be fragmented. When a router on the way replies that such a packet is too big, macOS reports it as an error on the next receive (`EMSGSIZE`, "message too long"), and quic-go treats any receive error on macOS as fatal: the whole QUIC connection closes, and every connection through that server with it. In quic-go as of December 2026 this is unchanged; newer versions only send a smaller first handshake packet after that error.
- **DNS on 1.14.** sing-box 1.14 sets the system's interface DNS itself by default (the TUN's `dns_mode: hijack`). Silent Route points macOS's resolver at sing-box on its own and puts it back afterwards, so on 1.14 the TUN needs `dns_mode: disabled`.
- **What moving up takes.** Hysteria2 servers get `disable_path_mtu_discovery` (and a 1200-byte first packet), the TUN gets `dns_mode: disabled`, and the build is tested on a network with a small MTU before it is released.

Every connection Silent Route makes or lets through, DNS and the Wi-Fi login are described in [docs/network.md](docs/network.md) — in short, apart from your traffic only server checks, rule-set downloads, the login check and update checks go out; no telemetry. Design notes and test results: [docs/decisions.md](docs/decisions.md).

## Command line

```
sroute status | up | down | panic
sroute profiles | use <profile> | import <file> | export <profile> <file> | delete <profile>
sroute servers | routes | add <link> | remove <name>
sroute probe <link>    check a server the way the VPN reaches it
sroute diag            interfaces, routes, other active VPNs
```

## Building

Swift 6 and the macOS 26 SDK (Xcode 26 or its Command Line Tools).

```sh
scripts/build-app.sh      # build/Silent Route.app, universal, self-signed
scripts/build-app.sh --testbuild   # build/Silent Route TestBuild.app (see below)
scripts/test.sh           # unit tests; generated configs checked with `sing-box check` and `xray -test`
swift run ui-snapshots    # renders views to PNG
sudo experiments/integration/run.sh   # end-to-end test on a real Mac (briefly turns off networking)
```

Releases are built by GitHub Actions on a `v*` tag.

**Silent Route TestBuild** (`--testbuild`, compiled with `SR_TESTBUILD`; `Sources/VPNCore/Identity.swift`) is an app of its own, installed next to Silent Route: its own bundle id and settings, helper and LaunchDaemon (`org.silentroute.testbuild.helper`), files in `/Library/Application Support/Silent Route TestBuild`, logs, pf anchors, `_silentroutetest` group, `sroute-testbuild` command, TUN address (172.19.0.9) and updates (`Silent-Route-TestBuild-<version>.dmg`; each app's updater takes only its own images). Removing one leaves the other. The two can be installed together but not connected at once: each takes the other's tunnel for another VPN's and refuses to start. Its icon carries the test mark.

| Directory | Contents |
|---|---|
| `Sources/VPNCore` | model, link parser, sing-box, Xray and pf generators (no I/O) |
| `Sources/VPNHelperKit` | helper state machine, pfctl / sing-box / network adapters |
| `Sources/SilentRouteHelper` | helper executable |
| `Sources/SilentRouteUI`, `Sources/SilentRouteApp` | app |
| `Sources/SilentRouteMenu` | menu bar agent |
| `Sources/sroute` | CLI |
| `Resources/install-helper.sh` | install, update, uninstall |

## Legal

VPN software is restricted in some countries; make sure using it is legal where you are. Provided as is, without warranty.

## License

GPL-3.0, see [LICENSE](LICENSE). Release builds include an unmodified sing-box binary (GPL-3.0-or-later, © nekohasekai) and an unmodified Xray binary (MPL-2.0, © Project X), each with its source attached to each release. Silent Route is not affiliated with the sing-box or Xray projects.
