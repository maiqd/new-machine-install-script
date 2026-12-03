# new-machine-install-script

Install a shared app catalog on a new Windows or macOS machine.

The package list lives in [`apps.json`](apps.json). Windows defaults to **winget**. Chocolatey is optional. macOS uses **Homebrew**.

## App checklist

Both installers open a terminal checklist before installing. All applicable apps start selected.

| Key | Action |
|---|---|
| Up / Down | Move |
| Space | Toggle current app |
| A | Select all |
| N | Clear all |
| Enter | Install selected |
| Q / Esc | Cancel |

Skip the checklist:

```powershell
./batch-install.ps1 -SkipPrompt
```

```bash
./install.sh --yes
```

## Windows

Run in **Administrator** PowerShell from this folder.

### winget (default)

Requires App Installer / winget (included on current Windows 10/11).

```powershell
./batch-install.ps1
```

### Chocolatey

```powershell
./batch-install.ps1 -Manager Chocolatey -InstallChocolatey
```

If Chocolatey is already installed:

```powershell
./batch-install.ps1 -Manager Chocolatey
```

Legacy flag still works and selects Chocolatey with bootstrap:

```powershell
./batch-install.ps1 -installChoco 1
```

### Notes

- Re-running is safe. Already-installed packages are not upgraded (`--no-upgrade` / equivalent).
- WSL is installed with `wsl --install --no-distribution` immediately before Docker Desktop. A **reboot may be required** before Docker works after the first WSL install.
- Failed packages are listed at the end; the script exits `1` if any failed.

## macOS

Run in a normal terminal from this folder:

```bash
./install.sh
```

- Installs Homebrew only if `brew` is missing (`NONINTERACTIVE=1`).
- Builds a temporary Brewfile from `apps.json` and runs `brew bundle install --no-upgrade`.
- Supports third-party taps (`brewTap`) and Mac App Store apps (`masId`; requires App Store sign-in).
- Windows-only apps (and the WSL step) are omitted from the Mac checklist.
- Apps with `manualNote` are listed for manual install (e.g. Z-Library).
- Re-running is safe and does not upgrade already-installed packages.
- After install, add the `nvm` shell snippet Homebrew prints so `nvm` works in new terminals.
- **Unzip** maps to The Unarchiver (`the-unarchiver`).

## Apps

See [`apps.json`](apps.json) for the full list and package ids (`winget`, `choco`, `brew`, `masId`).
