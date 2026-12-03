# Fedora-KDE-check-for-reboot

A lightweight Bash utility that checks which maintenance actions Fedora KDE requires after system updates—such without opening Discover.

## Features

- Detects pending reboots
- Identifies user sessions requiring logout/login
- Lists services that should be restarted
- Works from a terminal or keyboard shortcut
- Designed for Fedora KDE Plasma
- Avoids launching Discover

## Requirements

- Fedora Linux
- Bash
- KDE Plasma
- `pkexec` or another configured privilege mechanism
- Standard Fedora maintenance indicators, such as `needs-restarting`

## Installation

```bash
git clone https://github.com/Vasilis-git/Fedora-KDE-check-for-reboot.git
cd Fedora-KDE-check-for-reboot
chmod +x check-for-reboot.sh
```

## Usage

Run directly:

```bash
./check-for-reboot.sh
```

## What it Checks

- **Reboot:** Kernel or critical system components were updated
- **Logout/login:** Desktop or graphical components changed
- **Services:** Running services use outdated or replaced libraries
- **No action:** No pending maintenance was detected

Results depend on the Fedora packages and system tools available.

## Contributing

Pull requests are welcome. When reporting a bug or proposing a change, include:

- The problem and expected behavior
- Your Fedora and KDE Plasma versions
- Relevant command output
- Steps for reproducing the issue
- Any required testing configuration

## License

No license is currently specified. Add a license before using this project in distribution or contributions.
