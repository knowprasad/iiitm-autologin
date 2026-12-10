# iiitm-autologin

[![Release](https://img.shields.io/github/v/release/knowprasad/iiitm-autologin?color=0F6E72)](https://github.com/knowprasad/iiitm-autologin/releases/latest)
[![Installs](https://img.shields.io/github/downloads/knowprasad/iiitm-autologin/total?label=installs&color=0F6E72)](https://github.com/knowprasad/iiitm-autologin/releases)

Silent, zero-dependency campus captive portal auto-login for **ABV-IIITM Gwalior** (`https://gateway.iiitm.ac.in:8090/httpclient.html`) on **Windows**, **macOS**, and **Linux**.

---

## Why This Exists

Every morning when you boot your laptop on campus Ethernet or Wi-Fi:
1. Your overnight firewall session has expired.
2. Windows / macOS / Linux connectivity checks detect the captive portal and **automatically launch a captive window or your default browser**.
3. Your browser restores last night's tabs before you have signed in, and the firewall **redirects every single tab to the login page**—overwriting your work.

`iiitm-autologin` fixes both halves of the problem:
- **Silent background login (~0.3s):** Signs you in directly over HTTPS (`gateway.iiitm.ac.in:8090/login.xml`) on boot, logon, unlock, wake from sleep, network reconnect, and a 15-minute safety timer—with **zero visible browser or terminal windows**.
- **Stops OS browser hijacking (default ON, optional):** Optionally disables the OS captive-portal auto-popup so your browser never races ahead and overwrites restored tabs.

---

## Quick Start (One-Line Install)

No Python, Node.js, Homebrew, or Git required.

### Windows (Windows 10 / 11)

Open **PowerShell** and paste:

```powershell
irm https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/install.ps1 | iex
```

1. Enter your institute LDAP username (e.g., `imt_2022001`) and password (typing is hidden).
2. Choose whether to suppress Windows' captive-portal browser popup (**Default `[Y]`** — see details below).
3. Anytime later, run `iiitm-autologin status` in any new terminal (or press **`Win + R`** and run `%LOCALAPPDATA%\IIITM-AutoLogin\status.bat`).

### macOS & Linux (Apple Silicon / Intel Macs, Ubuntu, Fedora, Arch, Debian, etc.)

Open **Terminal** and paste:

```bash
curl -fsSL https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/install.sh | bash
```

The installer automatically detects **macOS (`Darwin`)** vs **Linux** and sets up the native background agent (`launchd` + Apple Keychain on macOS; `systemd --user` + NetworkManager + Secret Service on Linux).

---

### Prefer to inspect before running?

- **Windows:** [Download ZIP](https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/main.zip) (or `git clone https://github.com/knowprasad/iiitm-autologin.git`), extract, inspect the scripts, and double-click **`windows\install.bat`**.
- **macOS:**
  ```bash
  git clone https://github.com/knowprasad/iiitm-autologin.git
  cd iiitm-autologin
  chmod +x macos/*.sh
  ./macos/install.sh
  ```
- **Linux:**
  ```bash
  git clone https://github.com/knowprasad/iiitm-autologin.git
  cd iiitm-autologin
  chmod +x linux/*.sh
  ./linux/install.sh
  ```

---

## Browser Auto-Popup Suppression: Default `[Y]` vs Skip `[N]`

During setup, all installers ask whether to disable the OS captive-portal auto-popup and explain the trade-off:

| Option | What happens | Best if... |
|---|---|---|
| **Default `[Y]` (Suppress OS popup)** | **Windows:** Sets `EnableActiveProbing = 0` (one UAC prompt).<br>**macOS:** Sets `com.apple.captive.control Active = false` (`sudo defaults write`).<br>**Linux:** Adds `/etc/NetworkManager/conf.d/99-iiitm-no-captive-popup.conf` (`[connectivity]\nenabled=false`, requires `sudo`).<br>Your OS **never** auto-launches a captive window or browser at boot/connect, completely preventing tab hijacking. On *other* public Wi-Fi (hotels/airports), simply open a browser tab manually (e.g., `http://neverssl.com`) to sign in. | You mostly use campus Ethernet/Wi-Fi and want 100% tab protection *(recommended)*. |
| **Skip `[N]` (Keep OS default)** | No Admin/`sudo` preference change. Other public Wi-Fi portals keep auto-opening a login prompt. **Trade-off:** On some mornings the OS probe can beat the background login script by ~0.5s and still open a popup/browser tab. | You don't have Admin/`sudo` access or frequently use hotel/airport Wi-Fi. |

You can **flip this choice anytime** via `iiitm-autologin status` → Option 4 on Windows or `iiitm-autologin toggle-popup` on macOS/Linux, and uninstallers restore the original OS setting automatically.

---

## Everyday Management

### Windows
Open any new **PowerShell** or **CMD** window and run:
```powershell
iiitm-autologin status           # Interactive dashboard (login, logout, update password, toggle popup)
iiitm-autologin login --force    # Sign in right now
iiitm-autologin logout           # Sign out of campus firewall
iiitm-autologin logs             # View recent log entries
iiitm-autologin uninstall        # Cleanly uninstall and restore settings
```
*(Or press **`Win + R`** and run `%LOCALAPPDATA%\IIITM-AutoLogin\status.bat`.)*

### macOS & Linux
```bash
iiitm-autologin status           # Check portal reachability, auth state, service & popup setting
iiitm-autologin login --force    # Trigger sign-in right now
iiitm-autologin logout           # Sign out of campus firewall
iiitm-autologin set-credentials  # Update LDAP username/password
iiitm-autologin toggle-popup     # Toggle captive-portal popup suppression
iiitm-autologin logs             # View recent log entries
iiitm-autologin uninstall        # Cleanly uninstall and restore OS settings
```

---

## Security & Privacy Guarantees

- **Safe to share:** No credentials or user state are ever stored inside the repository folder.
- **Encrypted / local credential storage:**
  - **Windows:** Encrypted via **Windows DPAPI** (`Export-Clixml`) in `%LOCALAPPDATA%\IIITM-AutoLogin\credentials.xml`—only your Windows user account on your laptop can decrypt it.
  - **macOS:** Stored encrypted in your **macOS Login Keychain** via Apple's built-in `security` CLI (`chmod 600` fallback only if Keychain is unavailable).
  - **Linux:** Stored in your system keyring (`secret-tool` / GNOME Keyring / KWallet) when available, or `~/.config/iiitm-autologin/credentials` with `chmod 600`.
- **Strict TLS verification:** Credentials are only posted to `https://gateway.iiitm.ac.in:8090/login.xml` with full TLS certificate verification enabled—never sent over plaintext HTTP or to an unverified certificate.
- **Off-campus guard:** Exits immediately without sending credentials whenever `gateway.iiitm.ac.in:8090` is unreachable.
- **LDAP lockout protection:** If you change your campus password and forgot to update the tool, it trips a circuit breaker after **2 consecutive rejections** and pauses automatic retries until you update your credentials.

---

## Uninstall

- **Windows:** Run `iiitm-autologin uninstall` in any terminal, or paste:
  ```powershell
  irm https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/uninstall.ps1 | iex
  ```
- **macOS & Linux:** Run `iiitm-autologin uninstall` in Terminal, or paste:
  ```bash
  curl -fsSL https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/uninstall.sh | bash
  ```

Removes the background task/service, cleans `PATH`/configuration, restores the OS captive-portal popup setting if modified, and wipes stored credentials and logs.

---

## FAQ & Troubleshooting

- **Does this work on campus Wi-Fi as well as Ethernet?**
  Yes — both use `gateway.iiitm.ac.in:8090` with your institute LDAP account. The background task triggers automatically on both Ethernet (including USB-C/Thunderbolt adapters) and Wi-Fi connections.
- **On macOS, I saw a *"Background Items Added"* notification during setup — is that normal?**
  Yes! macOS Ventura, Sonoma, and Sequoia show that one-time notification whenever any app or tool adds a `LaunchAgent` (manageable anytime in **System Settings → General → Login Items & Extensions**). Uninstalling removes it completely.
- **What happens if I change my institute LDAP password?**
  After **2 consecutive rejected logins**, auto-login automatically pauses so your campus account never gets locked out. Open **`iiitm-autologin status` → Option 3** (Windows) or run **`iiitm-autologin set-credentials`** (macOS/Linux) to update your password and resume.
- **How do I update to the latest version?**
  Re-run the 1-line install command for your OS; your setup updates cleanly in place.
- **Is this safe and private?**
  Yes. There is **zero telemetry or tracking** inside the scripts, credentials stay encrypted locally on your own machine, requests only go to `https://gateway.iiitm.ac.in:8090/login.xml` with strict TLS verification, and single-instance locks (`Mutex` on Windows, atomic lock on macOS, `flock` on Linux) prevent overlapping sign-in attempts.

---

## Running Tests

- **Windows:**
  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\windows\test_windows.ps1
  ```
- **macOS:**
  ```bash
  bash tests/macos/test_macos.sh
  ```
- **Linux:**
  ```bash
  bash tests/linux/test_linux.sh
  ```

---

## License

MIT — see [LICENSE](LICENSE).
