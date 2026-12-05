#  Magpulse
<img width="1270" height="928" alt="CleanShot 2026-11-13 at 1 14 22 AM@2x" src="https://github.com/user-attachments/assets/cb930309-63a8-4b2c-af57-35a59c238a54" />


**MagPulse** is a native macOS application that turns your MacBook's MagSafe 3 charging LED into a dynamic breathing/pulsing status light whenever your AI coding agents are working.

---

##  Features

1. **Master Toggle**
   - Instantly activate or silence Magpulse with a single switch.
   - When disabled, your MagSafe LED immediately returns to standard macOS charging behavior.
   - Accessible both from the main window and the macOS Menu Bar.

2. **Monitored Agent Selection**
   - Choose which AI agents trigger the breathing animation:
     - **Cursor**: Full hook support (`beforeSubmitPrompt` / `stop`) + process monitoring.
     - **Claude Code**: Terminal AI agent monitoring (`claude`).
     - **Windsurf**: Cascade AI agent monitoring (`windsurf`).
     - **Aider**: AI pair-programmer CLI (`aider`).
     - **Antigravity**: Google DeepMind coding agent (`agy`).
     - **VS Code / Copilot**: Coding assistant monitoring (`code`).
     - **Custom Agents**: Add any UNIX process name (e.g. `ollama`, `python`, `node`) or custom flag file.
   - Live activity badges indicate which agent is actively pulsing.
   - One-click **"Setup Hooks"** button for Cursor IDE auto-configuration.

3. **Speed Adjustment**
   - Real-time breathing period slider from **0.8s** (fast pulse) to **5.0s** (relaxed pulse).
   - Quick one-click presets:
     - **Fast (1.2s)**
     - **Normal (2.4s)**
     - **Relaxed (3.6s)**
   - Speed adjusts in real-time on your MagSafe plug while pulsing.

4. **Color Selection**
5. **Trackpad Haptics to tell when user's prompt is needed**
---

## Hardware Requirements

- **MacBook supporting MagSafe 3**

---

##  Getting Started

### Option 1: Open the App

You can open the built app directly:
```bash
open Magpulse.app
```
Or drag `Magpulse.app` into your `/Applications` folder!

### Option 2: 1-Click Setup Inside the App

1. Launch **Magpulse.app**.
2. Click **"1-Click Setup"** on the banner (prompts once for your Mac password / Touch ID to configure SMC privileges).
3. Click **"Test MagSafe LED"** — watch your physical MagSafe plug pulse!
4. For Cursor IDE users: Click **"Setup Hooks"** next to Cursor in the agent list.
---

## Command Line Tools & Scripts

For advanced users or terminal workflows, standalone CLI utilities are provided:

```bash
# Rebuild the app and C daemons anytime
./scripts/build-app.sh

# Install the SMC helper via terminal
./scripts/install-helper.sh

# Test the pulse via terminal (5s test)
sudo magpulse-daemon test green 2.0

# Manually trigger pulse flag
touch /tmp/magpulse.active

# Stop pulse flag
rm -f /tmp/magpulse.active

# Restore LED to system charging control
sudo aclc 0

# Uninstall the helper and sudoers rule
./scripts/uninstall-helper.sh
```

---

## Actual working behind it

Apple Silicon MacBooks control the MagSafe 3 connector LED via the AppleSMC `ACLC` key:
- `0`: System automatic charging control
- `1`: LED Off
- `3`: Green solid
- `4`: Amber / Orange solid
- `6`: Slow orange blink
- `7`: Fast orange blink

