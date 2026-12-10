# Design Doc: `iiitm-autologin`

## 1. Intent & Why
On the ABV-IIITM Gwalior campus network (`lan.iiitm.ac.in`), the Sophos Firewall captive portal (`https://gateway.iiitm.ac.in:8090/httpclient.html`) drops sessions after shutdown or inactivity. When a laptop boots or reconnects, the OS connectivity check detects the redirect and automatically launches the default browser—causing restored tabs to reload before authentication and get overwritten by the login page.

**Goal:** A zero-friction, silent, automatic campus login tool for **Windows, macOS, and Linux** that any IIITM student can install, inspect, update, and cleanly uninstall without technical setup—safe to share publicly on GitHub or as a `.zip`.

## 2. Goals, Non-Goals & Anti-Goals
- **Goals:**
  - Silent background login in <1 second on boot, logon, wake, network reconnect, and periodic safety checks.
  - Default-ON captive-portal browser popup suppression on both Windows and Linux, with an opt-out choice and plain-language trade-off explanation during install (and toggleable anytime later).
  - Zero external runtime dependencies (native PowerShell 5.1 + `.bat` on Windows; Bash 3.2 + Keychain + `launchd` on macOS; Bash + `curl` on Linux).
  - Clean product UX: 1-step install, interactive status/control panel, password update, and 1-step full uninstall that restores every OS setting it changed.
- **Non-Goals:** Bypassing campus authentication rules, signed GUI installer executable.
- **Anti-Goals (hard rules):**
  - **Never store credentials inside the repo/project folder**—sharing the folder must never risk leaking passwords.
  - **Never disable TLS verification**—credentials are only ever sent to the verified `https://gateway.iiitm.ac.in:8090/login.xml` certificate, preventing off-campus credential theft.
  - **Never flash terminal windows** on Windows when background triggers run.
  - **Never lock out a student's LDAP account** if they change their password—trip a circuit-breaker on auth rejection and pause retries until credentials are updated.

## 3. Approaches Considered & Chosen
- **Approach 1 *(Chosen)* — Native OS Scripts + Event Triggers + Default-ON Captive-Portal Popup Suppression:** Zero-dependency PowerShell (Windows) and Bash/`curl` (Linux) hitting Sophos's direct HTTPS XML API (`login.xml`), with default-ON OS popup suppression (reversible + opt-out explained during setup). Chosen because it eliminates the boot-time race condition that causes tab hijacking while requiring zero extra software or idle RAM.
- **Approach 2 *(Optional mode during install)* — Same Auto-Login Without OS Popup Suppression:** No Admin/`sudo` needed and leaves other public Wi-Fi portals auto-popping, at the trade-off of occasional boot-time race conditions. Exposed as the `[N]` choice during install.
- **Rejected — Headless Browser (Playwright) / Python Daemon:** Unnecessary because `gateway.iiitm.ac.in:8090` uses a valid-TLS XML API with `keepaliverequest = 'N'`.

## 4. Portal Protocol (Verified Live)
- **Reachability / Auth Check:** Confirm campus portal `gateway.iiitm.ac.in:8090` is reachable, then check `http://www.msftconnecttest.com/connecttest.txt` (no redirects, short timeout). If it returns `Microsoft Connect Test` and Ethernet isn't stuck in `Local` connectivity, exit immediately (already signed in).
- **Login:** `POST https://gateway.iiitm.ac.in:8090/login.xml` (`application/x-www-form-urlencoded`) with `mode=191&username=<escaped>&password=<encoded>&a=<epoch_ms>&producttype=0`.
  - `<status>LIVE</status>` → Signed in; reset failure counter and log.
  - `<status>LOGIN</status>` → Rejected; after 2 consecutive rejections, set `auth_paused` circuit-breaker so it stops hammering LDAP until the user updates credentials.
- **Logout:** `POST https://gateway.iiitm.ac.in:8090/logout.xml` (`mode=193&username=<escaped>&a=<epoch_ms>&producttype=0`).

## 5. Platform Architecture

### Windows (`windows/`)
- **Entry points (double-click friendly, bypasses PowerShell execution policy automatically):**
  - `install.bat` — Prompts for institute username + masked password, verifies login (if on campus), saves encrypted credentials via **Windows DPAPI** (`Export-Clixml`) to `%LOCALAPPDATA%\IIITM-AutoLogin\credentials.xml`, copies runtime scripts to `%LOCALAPPDATA%\IIITM-AutoLogin\app\` (so deleting the downloaded folder won't break auto-login), explains and applies the **Windows NCSI popup suppression** (`EnableActiveProbing = 0`, default `[Y]` with `[N]` opt-out), and registers the `IIITM-AutoLogin` Scheduled Task.
  - `status.bat` — Interactive menu showing connection/auth state, circuit-breaker status, popup-suppression state, recent logs, and actions: **Login now**, **Logout**, **Update credentials**, **Toggle browser-popup suppression**, **View full log**.
  - `uninstall.bat` — Removes Scheduled Task, restores `EnableActiveProbing = 1` if it was changed, and deletes `%LOCALAPPDATA%\IIITM-AutoLogin`.
- **Triggers (hidden via `wscript.exe` + 3-line `run-hidden.vbs` so no console window ever flashes):**
  - User logon, workstation unlock, wake from sleep (`Power-Troubleshooter` Event `1`), network connect (`NetworkProfile` Event `10000`), NCSI hotspot detect (`NCSI` Event `4038`), and a 15-minute periodic safety check.
  - Short startup retry (3 attempts, 3s apart) to handle USB Ethernet adapters finishing DHCP after wake/boot.

### Linux (`linux/`)
- **Entry points:**
  - `install.sh` — Installs `iiitm-autologin` CLI to `~/.local/bin/iiitm-autologin`, prompts for credentials (stored in GNOME Keyring/KWallet via `secret-tool` if available, else `~/.config/iiitm-autologin/credentials` with `chmod 600` + clear notice), explains and optionally disables NetworkManager's captive-portal browser popup via reversible drop-in `/etc/NetworkManager/conf.d/99-iiitm-no-captive-popup.conf` (`[connectivity]\nenabled=false`, default `[Y]` with `[N]` opt-out), installs a `systemd --user` service + 15-minute timer, and (if NetworkManager + `sudo` accepted) adds `/etc/NetworkManager/dispatcher.d/90-iiitm-autologin` to trigger the user service instantaneously on interface `up`.
  - `iiitm-autologin` CLI subcommands: `login [--force]`, `logout`, `status`, `set-credentials`, `toggle-popup`, `logs`.
  - `uninstall.sh` — Removes user service/timer, removes NM dispatcher & connectivity drop-in (if added), deletes installed files, and wipes stored credentials.

### macOS (`macos/`, added in `v1.2.0`)
- **Entry points:**
  - Universal root `install.sh` / `uninstall.sh` auto-detects `Darwin` vs `Linux`.
  - `macos/install.sh` (Bash 3.2 + BSD compatible) installs `iiitm-autologin` to `~/.local/bin/iiitm-autologin`, stores password encrypted in **macOS Login Keychain** (`security add-generic-password -U ... -T /usr/bin/security`), installs `~/Library/LaunchAgents/in.ac.iiitm.autologin.plist` (`LimitLoadToSessionType = Aqua`, `RunAtLoad`, 15-minute `StartInterval`, `WatchPaths` on `/var/run/resolv.conf` and `NetworkInterfaces.plist`), and offers default-ON `Captive Network Assistant` suppression (`sudo defaults write /Library/Preferences/SystemConfiguration/com.apple.captive.control Active -bool false`).

## 6. Repository Layout & Verification
- **Local path:** `C:\Users\shubh\.gemini\antigravity\scratch\iiitm-autologin`
- **Structure:** `README.md`, `LICENSE` (MIT), `.gitignore`, `docs/superpowers/specs/...`, `windows/`, `linux/`, and `tests/`.
- **Verification plan:**
  - Automated PowerShell tests covering URL encoding (including special characters & single quotes), XML parsing (`LIVE` vs `LOGIN`), DPAPI encrypt/decrypt round-trip, circuit-breaker trip/reset, and off-campus guard.
  - Automated Bash tests covering protocol formatting, XML parsing, circuit-breaker logic, and script syntax checks.
