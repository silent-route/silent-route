# Changelog

## 1.9.3-alpha.xray

Silent Route TestBuild: 1.9.3-beta with Xray next to sing-box. A separate app, installed next to Silent Route and updated apart from it.

- **VLESS Reality through Xray.** sing-box 1.13's Reality fails the handshake with servers on recent Xray ("reality verification failed"), and post-quantum Reality (`pqv`) made sing-box refuse the whole config. VLESS Reality servers over TCP or gRPC (without multiplexing) now go through Xray 26.11.9, Reality's own implementation: those servers connect, `pqv` and the spider path (`spx`) are taken from links and kept when a server is edited (Spider path, Post-quantum key), and `support-x25519mlkem768` is understood. Every other server stays with sing-box, as before.
- **sing-box stays the engine.** The TUN, DNS, routes, kill switch, failover and server checks are sing-box's. To it, an Xray server is a SOCKS proxy on 127.0.0.1 with a fresh password per start; Xray reaches its servers back through sing-box, which sends those connections direct before any route, resolves the server's name outside the tunnels and follows the Mac across networks. Xray itself never touches the network, and pf still lets out only sing-box.
- **One engine of two processes.** Xray starts first, and sing-box once Xray listens; when either ends, the other is stopped and the helper reconnects both behind the kill switch. An Xray left by a helper that crashed is stopped at the next start. Server checks (Check, Check All) run Xray too. Xray's warnings go to the session log.
- **Pinned and checked like sing-box.** Xray is downloaded against its published checksums, pinned by SHA-256 (`xray.pin`) and checked by the helper before every start, from its root-owned copy. Its licence (MPL-2.0) is in the app and its source is attached to the release. The disk image grows by about 28 MB.
- **Silent Route TestBuild is an app of its own.** Its own name and icon (with the test mark), bundle id and settings, helper and LaunchDaemon, files (`/Library/Application Support/Silent Route TestBuild`), logs (`~/Library/Logs/Silent Route TestBuild`), pf anchors, sing-box group, `sroute-testbuild` command and TUN address. Installing, updating or uninstalling it never touches Silent Route, and the other way round. Both can be installed at once, but only one connected: each takes the other's tunnel for another VPN's and refuses to start while it is up.
- **Its own updates.** It is offered only TestBuild releases (`Silent-Route-TestBuild-<version>.dmg`), and Silent Route only its own.

## 1.9.3-beta

- **The menu bar menu opens over full-screen apps on any display, and the Dock icon stays.** In 1.9.2 this took giving up the Dock icon (Show in Dock › While a window is open): macOS keeps the windows of an app with a Dock icon, a menu bar menu among them, out of another app's full-screen space. The system's own menu bar items (Wi-Fi, Battery, Focus) don't have that problem because they belong to background agents with no Dock icon. Silent Route now does the same: the menu bar item lives in a small agent of its own, Silent Route Menu, inside the app (`Contents/Helpers`). It is still the system's menu, as since 1.8.0, so it looks and works as before.
  - The app starts the agent and stays the one place where things happen: the agent shows the app's state and hands every click back to it. Unsaved changes, alerts, updates and quitting work as they did. The agent doesn't talk to the helper, and nothing but the app can talk to the agent.
  - If the agent crashes or stops answering, the app starts it again within seconds (a wake from sleep is not taken for a hang). If it keeps failing, the app shows the menu bar item itself, as before (without the full-screen part), and tries the agent again a few minutes later. The agent quits with the app.
  - Replacing the app while it runs (dragging a new version over it) leaves the menu bar item to the app until it is relaunched, rather than running a newer agent against an older app.
  - What you may notice: a second process, Silent Route Menu, in Activity Monitor (and, on macOS 26, under that name in System Settings › Menu Bar). If you had moved the icon with ⌘-drag, it goes back to its default place once.
  - While one of the app's alerts or sheets is open, clicks in the menu wait for it rather than act behind it, as when the menu was the app's own. A click is also checked against what the app shows at that moment, so a menu opened a second earlier can't start what the app no longer offers.
- **Show in Dock is now only about the Dock icon.** Always (the default) or While a window is open; the menu opens over full-screen apps either way.
- **Settings › General in a new order:** Appearance, Open at login, When Silent Route Quits, Keyboard Shortcuts, Connection Time and Traffic, Show in Dock.
- A speed check in the tests no longer fails on a slow CI machine (1.9.2-beta's CI run failed on it; the app itself was not affected).

## 1.9.2-beta

- **Show in Dock: Always or While a window is open** (Settings › General). With a full-screen app on a second display, a click on the menu bar icon there seemed to do nothing. The menu did open, in the right place, but macOS keeps the windows of an app with a Dock icon out of another app's full-screen space, and a menu bar menu is such a window. No window setting changes that (tried: `fullScreenAuxiliary`, `canJoinAllApplications`); only apps without a Dock icon, or a panel of their own in place of the system menu, get in. A panel of our own is what Silent Route had before 1.8.0 and gave up because of macOS 26, so the system menu stays, and the choice is yours: with While a window is open, the Dock icon shows while a window of the app (the main one, Settings) is open, and the menu opens everywhere, over full-screen apps on any display. Always, the default, keeps the Dock icon as before.
- **Still on sing-box 1.13.16.** sing-box 1.14 is current (1.14.11) and 1.15 is in beta, but Silent Route stays on 1.13.16 for now. On 1.14, Hysteria2 connections dropped and reconnected over and over on some networks: quic-go, the QUIC library inside sing-box, probes the path MTU since 1.14, and when a router reports a packet as too big, macOS turns that into a receive error that quic-go treats as fatal, closing the whole connection. That is still so in quic-go as of December 2026. Moving up will set `disable_path_mtu_discovery` on Hysteria2 servers and `dns_mode: disabled` on the TUN (1.14 otherwise sets the system's DNS itself), and wait for a test on a network with a small MTU. The README has the details (Design › sing-box version).

## 1.9.1-beta

- **Profiles in a submenu of the menu bar menu.** Profile: <name> opens the list, with the active one checked: the menu stays short however many profiles there are.
- **New Profile from a right-click** on the sidebar's profiles, also on its empty space (with Import Profile… there), not only from the toolbar's + button.
- **⌘⌫ deletes the selected profile** (File › Delete Profile…) while the sidebar has the focus, after asking; Return confirms, Esc cancels. In a text field ⌘⌫ still deletes to the start of the line.
- **Messages under the switch say how the last action went, and go.** An error stayed there, and in the menu bar menu, until the VPN was next switched — long after the action it was about. Now any new action replaces it, an error has a close button, and a success goes after a few seconds.
- **The profile in use can't be deleted by mistake.** While the VPN runs it, Delete… in its right-click menu is off, saying why, and ⌘⌫ says why instead of asking to confirm a deletion that would fail.
- **With no profiles yet**, the sidebar says that the VPN needs one, with New Profile and Import… right there.
- **The switch no longer jumps when the VPN turns off from the menu bar menu.** While the menu caught up with the header's new height, the header's content was centred in the old one for a moment; it now stays at the top.

## 1.9.0-beta

- **The VPN turns on whatever the servers.** It no longer waits for them, nor refuses to turn on when none answers: the rules are what matters, and they hold at once. Each route moves to the first of its servers that answers as soon as they are checked. If none answers, the VPN stays on and shows Reconnecting, keeps trying, and blocks what the kill switches block meanwhile; on a Wi-Fi that wants a login, the login page opens the way it does on a reconnect.
- **The icon shows whether the VPN works, not only whether it is on.** The planet is blue only while every route goes through the first server of its list. When one of those doesn't answer (the Wi-Fi went away, a server is down), it turns yellow in the menu bar and in the app, and the menu says which server and where its traffic goes now: a backup server, direct, or blocked. While the VPN turns on and its servers are first checked, the icon shows the circling arrows with an exclamation mark and the switch stays grey; while it reconnects with no server answering, orange arrows, as before.
- **Turning on is fast again.** Since 1.8.0-beta it took 10–15 seconds when macOS sends a whole country's addresses direct: building sing-box's settings compared every left-out network with every other one, tens of thousands of each. Now it is one pass, and turning on takes a couple of seconds, as before.
- **Any server can be shared as a link.** Copy Link (in a server's ⋯ menu and on a right-click) now works for every server, also one added field by field, and gives the standard link other clients read, with the server's current settings.
- **The switch moves at once.** Turning the VPN on could take a while with nothing to show for the click. Now the switch is on straight away, and the state says Connecting… in yellow from the click on. The switch stays grey until the tunnel is up, then takes the accent colour. A second click while it connects cancels.
- **No gear button in the window's toolbar.** Settings open from the app menu (Silent Route › Settings…, ⌘,), as in most Mac apps.
- **No overlap in the menu bar menu.** The traffic rows that appear once connected were drawn over the items below for a moment, before the menu made room for them. Now they come with the click, with dashes until the numbers arrive, and the menu makes room in the same moment. The window's sidebar does the same. When a long item widens the menu, the switch stays at its edge.

## 1.8.0-beta

- **The menu bar icon opens a real menu.** It used to open a panel of its own; on macOS 26 the system draws the icon itself and only knows about real menus, so there the highlight blinked and the menu bar slid away over a full-screen app. Now it is a menu like Wi-Fi's, on every version: the icon stays highlighted, the menu bar stays over a full-screen app, both mouse buttons open it, and the keyboard works in it. The state, the switch and the traffic are at its top; profiles are menu items with a check mark. The Transparency setting is gone with the panel: the menu has the system's look.
- **No slow tunnel after sleep.** After the Mac wakes (also from Power Nap), sessions with the servers start anew at once, instead of the old ones being used until the server answers with a reset. A session carried through many sleeps could stay slow for hours; only reconnecting helped. The same happens when the network under the tunnel changes (another Wi-Fi, a new address).
- **The whole local network stays out of the tunnel** while it is reachable: any private, link-local and multicast range, not only the Mac's own network (a work VPN's, a phone's hotspot). Ping to such addresses works too.

## 1.7.12-beta

- Over a full-screen app, the menu bar stays while the menu bar panel is open, as it does for the system's menus; the panel closes only on a click elsewhere, Esc, or a click on the icon.
- The panel sits right under the menu bar, with no gap, and its corners are rounded like the system's menus (Wi-Fi, Now Playing).

## 1.7.10-beta

Replaces 1.7.5-beta to 1.7.9-beta, which were withdrawn; everything since 1.7.4-beta is here.

- **Unsaved changes are kept.** A profile's edits stay while you look at other pages and profiles; the profile is marked *Edited* in the sidebar and the window's close button shows a dot. Before a profile with unsaved edits is made active or connected, before an update and before quitting, the app asks to save or discard them.
- **Save stands out.** While a profile has unsaved changes, a blue notice under its name says so, and Revert and Save appear at the trailing end of the toolbar, Save in blue. Both are in the File menu too, with shortcuts: ⇧⌘S and ⇧⌘R, changeable in Settings › General.
- **Check any number of servers.** Checks no longer fail with "too many at once": a few run at the same time and the rest wait their turn. **Check All** checks every server of a list. A result says how long ago it was found ("5 minutes ago") and goes after an hour; it stays when you go to another page.
- **Names of private addresses stay on the local network.** Lookups such as "which device is 192.168.1.44" (Bonjour makes many) went through the tunnel to the encrypted DNS server, which then saw the local network's addresses, and failed for a moment after each wake from sleep. They now go to the router when the local network is reachable directly, and are answered "no such name" otherwise.
- **Update checks on your terms.** Choose how often Silent Route looks for a new version: every 2, 6 (the default), 12, 24, 36 or 48 hours, counted across relaunches. With automatic checks off, no update is offered in the menu bar, even one found earlier, so you can stay on a version you trust; Check Now still looks. When nothing was published since the last look, GitHub's answer is a few bytes.
- The menu bar icon stays highlighted while its panel is open, without a blink: the panel opens as soon as the mouse button is pressed, as the system's menus do. Its edge lines up with the highlight's, as a system menu's does.

## 1.7.4-beta

Replaces 1.7.3-beta, which was withdrawn: with a route that sends a country's addresses direct it could not connect. sing-box needs a few seconds to set up that many routes, and the app checked the servers before it was done; it now waits for sing-box to finish starting.

- **No more leaks from torrent clients and calls on split routes.** sing-box decided a UDP socket by the first address it sent to; a program talking to many hosts from one socket sent everything direct if the first host was one a route sends direct. A route that sends addresses direct for every app is now left to macOS's routing table, which decides each packet on its own; the kill switch lets exactly those addresses out.
- Sites of routes through servers above such a route get stand-in addresses, so they keep their route whatever their real address.
- Emergency Restore removes every route a killed sing-box left behind.

## 1.7.2-beta

- **Torrent clients no longer freeze the app.** A program connecting to the tunnel's own address sent the connection round in a loop, thousands of times a second; such connections are now refused.
- **The Monitor stays responsive** with thousands of connections open.

## 1.7.1-beta

Replaces 1.7.0-beta and the short-lived 1.6.8 and 1.6.9. 1.7.0 moved to sing-box 1.14, which on some networks kept dropping Hysteria2 connections on macOS; 1.7.1 is back on sing-box 1.13.16 and keeps everything else. Earlier versions update to it by themselves.

- **Fewer DNS leaks.** A list with both sites and addresses no longer sends other names past the tunnel.
- **Session logs.** Choose how many to keep (Settings › Advanced, 0–1000, 30 by default). A cleaning app such as CleanMyMac can no longer empty the running log, and files it emptied are removed. Each log stays under 4 MB.
- **The log window.** Save… writes the whole log; harmless connection closes are grey, not red; only the running session is marked as running.
- **Server Library.** Add Server › From Profile copies a server from any profile.
- **More reliable connections.** sing-box's local ports are picked anew at each start, so a program holding one can no longer stop the VPN; server checks pick a free port too.
- **Lists no profile uses any more** are removed instead of being downloaded every day.
- **Emergency Restore** finds the router on any connection, adapters and phones included.
- **A tidier disk image** with an arrow to Applications, and a lighter icon shadow.
- Smaller fixes.

## 1.6.7-beta

Replaces 1.6.6-beta, which was withdrawn.

- **The server form has every setting a link can carry.** Shadowsocks: *Plugin* (obfs-local, v2ray-plugin) and its options. Hysteria2: upload and download speed. VMess: alter ID. Before, the app read them from a link but had no fields for them, and they were lost when the server was added or edited.
- Reality picked for a VLESS server no longer stays in the server when another protocol is chosen afterwards.
- `sroute probe` checks a server through the helper, the way the VPN reaches it, as the app does. Before, it ran on its own and with the kill switch on always reported that the server does not answer.
- The menu bar panel no longer flashes on the next desktop when you swipe to another one while it is open.
- The speed in the menu bar panel and Monitor no longer stays empty for a whole connection when the first request for it fails.

## 1.6.5-beta

- The update window no longer stays above other windows. Clicking the Dock icon while an update runs brings it back.
- **Split the handshake** for servers with ordinary TLS (VLESS, Trojan, VMess, HTTPS proxies), in the server's Security section: the first TLS message goes out in parts, so a network that blocks by server name does not see it. On by default for servers added from now on, in TLS records; servers already in profiles keep working as before. Reality and Hysteria2 do not have it: sing-box does not split their handshake.
- **Monitor's chart follows Connection time and traffic** (Settings › General): with *Start again after a reconnect* the chart's *Session* starts at the current connection too. Before, it always counted from turning the VPN on.

## 1.6.4-beta

Everything that changed since 1.0.1-beta. The betas in between were withdrawn.

**Updating from 1.0.1:** install from the app (Settings › Updates) or from the disk image below. After the relaunch, click **Update Helper** if asked. This happens once: later updates replace the helper before the relaunch, with the VPN kept protected. Profiles and logs are kept. If 1.0.1 shows an update it cannot install, quit Silent Route and open it again, or replace the app with the one below.

### Lists you add yourself

- **No address or site lists are built in.** A profile's lists are added in **Network › Lists** by their web address (HTTPS): a sing-box rule-set (`.srs` or `.json`) or plain text with one site or address per line. The v2fly (`domain:`, `full:`, `keyword:`) and Clash (`DOMAIN-SUFFIX,`, `IP-CIDR,`) styles are understood. A route uses one as `list:name`. Lists are saved in the profile, so an exported profile works on another Mac.
- The helper keeps lists up to date. A list is downloaded when the profile is saved or turned on, checked for a new version every day, and on **Update Now**; each list shows when it was updated, its size and, if the last download failed, why. A new version replaces the old one only after sing-box has read it whole, and a VPN that is on picks it up without reconnecting.
- If a list could not be downloaded, its profile does not start and a running VPN does not switch to it. The message says which list.
- Profiles that used countries or site lists (`geoip:`, `geosite:`) keep working: those become lists with the sing-box project's address they always came from.

### Routes

- **A route's apps and sites match on their own.** Everything the listed apps send, and every connection to the listed sites from any app, goes the route's way. Ports and a protocol narrow both.
- **Local network addresses** as a route condition: the router, printers, a NAS, any private or link-local address on whatever network the Mac joins.
- **Apple web content.** Safari runs from macOS's updatable system part (a cryptex; /Applications/Safari.app is only a link), so a route listing Safari never matched it: now it does. The pages Safari, Mail, the App Store and other Apple apps show load through one shared system process; a route's **Apple web content** setting decides where they go, with a warning of what it affects. Nothing on the Mac is changed; turning the VPN off or Emergency Restore puts everything back.
- In a new profile *Everything else* goes direct, so you can send one app through a server and leave the rest as it was. If servers are unused or *Everything else* has none, the profile says how to fix it.
- Routes are reordered with the arrows on each route. A double-click edits a route, a server or a list.

### Servers

- **Server Library**, in the sidebar under Logs: servers and proxies kept apart from profiles. A profile adds one with **Add Server › From Library** and takes its own copy, so it stays complete when shared; **Add to Library** in a server's menu goes the other way. The library is each macOS user's own.
- **Proxies in the formats sellers use.** In Add Server › Proxy, paste `host:port:user:pass`, `user:pass:host:port`, `user:pass@host:port`, `host:port@user:pass`, or the same with `|` or a space between the halves. Passwords containing `:` or `@` work too.
- **Hysteria2 links from Xray** work: the obfuscation it writes in `fm` is read like `obfs`, and `security=tls` is accepted. Any other `security` value is noted and ignored, since Hysteria2 always uses TLS.
- A server counts as down only after two missed checks in a row. Slow servers get up to 15 seconds to connect and 10 seconds for a health check, so a busy proxy is slow but not marked dead.
- **Check** goes to the server directly, as the VPN does, so the latency is the server's own even while the VPN is on. A failed check shows sing-box's reason (timeout, connection refused or closed) instead of macOS's *bad URL*.
- **When another VPN's kill switch is on**, Silent Route can reach none of its servers. A failed start and a server check now say *another firewall on this Mac (pf) blocks the way* instead of reporting the servers as dead.
- **SOCKS5 proxies carry TCP only by default**, as in most clients: with UDP, every HTTP/3 connection held a connection of its own to the proxy, and proxies that limit connections ran out of them. **UDP through this proxy**, in the server's settings, turns it back on for calls or games. Routes whose servers cannot carry UDP refuse it at once, so browsers move to TCP right away.

### DNS

Before, macOS asked the router to look up names, outside the tunnel. The router and your provider could see which sites you opened, and some providers return fake addresses for blocked sites.

- **While the VPN is on, macOS's resolver points at sing-box**, which answers by your profile's rules: names of routes through servers are resolved encrypted through that same server, names of direct routes by the direct resolver. sing-box listens on this Mac's port 53, closed to the network.
- **The kill switch lets only sing-box ask the router** (DNS on ports 53 and 853, IPv4 and IPv6).
- **Local names still work.** Names in the profile's *local zones* (by default `lan`, `home.arpa` and `internal`) are asked of the router; change the list in the profile's DNS tab. `.local` names (AirPrint, AirDrop) are not DNS and keep working.
- **Your network settings are not changed**, only macOS's live state: it goes back when the VPN turns off, on Emergency Restore and when the helper stops, and a restart of the Mac starts from your own settings.

### Kill switch

- **With a kill switch on any active route, everything outside the tunnel is blocked the moment you turn the VPN on**, and the servers are checked behind that block. If the VPN cannot connect, the block is lifted and the network is as it was.
- Turning the VPN off right while it was connecting could leave sing-box running for a moment after the switch showed off. Fixed.
- **Fewer dropped connections on network changes.** A Wi-Fi switch or waking from sleep no longer restarts sing-box at once; it restarts only after 12 seconds without any answer.
- Devices with local IPv6 addresses (`fd…`) are reachable when the profile allows the local network. Ping meant for a route through servers is refused at once instead of filling the log.

### Hotel and café Wi-Fi

- When the VPN reconnects behind its kill switch and the network wants a login, Silent Route notices and keeps everything blocked.
- **Open Login Page** (notification, menu bar, window) opens a small browser window whose traffic alone goes out directly. It keeps no cookies or history.
- Once you have logged in, the VPN carries on **through the same server, with the same address**, since sing-box was never restarted.

### Privacy and logs

- **Profiles belong to each macOS user.** On a shared Mac nobody can see another's servers or passwords, from the app or from `sroute`. The VPN itself is one for the whole Mac: while another user's VPN is on, you see only that it is on and may turn it off.
- **Session logs** in `~/Library/Logs/Silent Route`, readable only by you, and in the app under **Logs**: connecting, reconnects with the reason, failovers, profile switches, sleep and wake, sing-box's warnings and errors. **Problems** narrows a log to what went wrong; **Share** can remove addresses, host names and the names of your profiles, routes and servers, so a log can be shown to someone safely. The last 30 sessions are kept, out of Time Machine and Spotlight by default.
- **Settings › Advanced › Log every connection** records which app went to which site, through which route and server. Off by default.

### Updates

- **With the VPN on, nothing leaks during an update.** Everything outside the tunnel stays blocked while the helper is replaced, and the VPN comes back by itself with the same profile. With the VPN off, the network is not touched.
- **A window shows the update's progress.** **Cancel** stops a download with nothing changed; while the helper is replaced, it turns the VPN off instead. If the new helper cannot start, the previous one is put back. If neither starts, the block stays until you click **Restore Network** or restart the Mac.
- **Installing asks GitHub again first**, so it installs the newest release, not one found hours ago. **Check Now** is always there; automatic checks run every 6 hours.
- With the app and the helper on different versions, the VPN can still be turned off and Emergency Restore still works.

### Advanced options

All off by default, where they apply:

- **Tunnel MTU** (profile › Network): for networks where pages load halfway and hang (a phone hotspot, some hotels); try 1400 or 1280.
- **Multiplexing** (server › Advanced): many connections inside a few, with optional padding. The server must have it enabled with the same protocol (h2mux, smux or yamux).
- **TLS fragmentation** (route editor): splits the first packet of a secure connection, which carries the site's name in the clear, so filtering looking for the name does not recognise it. Meant for direct routes.

### Interface

- **The VPN switch is at the top of the sidebar**, with the connection time and speed.
- **Toolbars like Apple's apps:** each page's view switch centred (a profile's Routes / Servers / DNS / Network, Monitor's Apps / Connections, Logs' All / Problems), actions on the trailing side, **Save** and **Revert** there too.
- **A profile's name is the page's title**, large and editable. Profile pages take the window's width, and switching profiles stays on the same page.
- **Everything is in the menu bar too**, with shortcuts: New Profile (⌘N), Import (⌘O), Export (⇧⌘E), Monitor, Logs, Active Profile (⌘1–⌘3), Turn VPN On / Off (⇧⌘T), Emergency Restore.
- **Settings as toolbar panes**: General, Notifications, Updates, Advanced. **Transparency** (General) sets how see-through the menu bar panel is; on macOS 26 *More* uses the clear Liquid Glass.
- **Monitor is laid out like Activity Monitor's Network tab**, every column sortable, with a chart of the whole session, including the time Monitor was closed. **Pin to Top** keeps an app or an app's traffic to a site at the top; **Add to Route…** puts an app or a site into an existing or a new route of any profile, saved at once.
- **Connection time and traffic** (Settings › General): per connection, or from turning the VPN on until turning it off.

### Security

- The helper (root) never follows a path a user could have prepared: logs are written into the user's folder without following symbolic links, each file created new; sing-box's folders are checked along with the binary.
- The Wi-Fi login proxy's password never appears on a command line, where any user could read it with `ps`.
- The helper refuses a request it cannot attribute to a user, and runs at most three server checks at once.
- A profile save that cannot be written (a full disk) is reported and nothing changes. Links, rule lines and profiles are fuzz-tested.
- Uninstalling asks whether to delete the session logs as well; app cleaners such as AppCleaner remove them too.

[docs/network.md](docs/network.md) describes every connection Silent Route makes or lets through, how DNS is resolved, what the kill switch lets out, and the Wi-Fi login step by step.

## 1.0.1-beta

- Settings are now split into sections in a sidebar (General, Notifications, Updates, Advanced), so the window fits on any screen.
- The connection panel at the bottom of the sidebar keeps its layout: uptime and speeds sit in fixed columns and no longer wrap as the numbers change.
- Shorter units for sizes and speeds (B, KB, MB, GB).

## 1.0.0-beta

First public beta.

- Routes by domain, IP/CIDR, country, site list, app, port and protocol; each goes direct, is blocked, or uses an ordered list of servers with automatic failover.
- Kill switch enforced by pf, configurable per route.
- Hysteria2, VLESS (incl. Reality), Trojan, Shadowsocks, VMess, SOCKS5, HTTP and HTTPS servers.
- Profiles with import/export, switchable from the menu bar while connected.
- Monitor page, macOS notifications (route changes only, or all events), in-app updates.
