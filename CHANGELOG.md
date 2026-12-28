# Changelog

## 1.0.0-rc.2-preview

28 December 2026. **A preview that is not tested on Windows from start to end.** It corrects what the first user met with 1.0.0-rc.1. The files inside carry this number too. The tested version is still 1.0.0-rc.1.

**Corrected**

- Start says at once what it looks at and what it does. Before, a computer without WSL showed nothing for minutes: Windows waited for a key to be pressed, and nobody could see its question. During long steps the window now says that it is still working.
- When Windows has to restart first, Start says so and ends with code 3010, also when WSL is there and cannot start Linux yet.
- The guide always has a field for the folder with `Start.cmd`. Before, it took the folder from which the page was opened.
- The questions for the passphrases of several keys name each key and its number, and say when one was right.
- A restore that is ended by force no longer leaves a finished copy that starts as root. This was the known fault of 1.0.0-rc.1.
- The disk page has a choice between a new disk and an existing one. The rest stands below as helpers.

**New**

- `ssh-setup.sh --from=FOLDER` brings a key that you already have into Linux. The guide and the manual say which files belong to a key, what the names mean and how the list of keys looks.
- Help for a private name and email in Git commits.
- A page that writes the commands to save single folders into one file and to bring them back, here or on another computer.
- Full installs the Claude CLI beside the Codex CLI, from the package source of its publisher. A login that has its own Claude CLI keeps it.
- Explanations in the guide open when you want them, also the one about running a command.
- Help for the message "Failed to configure network, falling back to Consomme". It comes from WSL itself.
- The licence lies in the ZIP.

**How it was checked**

- The complete collection of checks in `tests`, in Linux and in PowerShell, with stand-ins for WSL and for the package sources.
- The commands for single folders with real files in Linux.
- The key and the signature of the Claude CLI package, without installing it.

**Not tested**

- An installation, an update, a restore or a restart on a real Windows with this version, on any of the three systems.
- The new texts of Start in a real window, and the pages of the guide in a browser.
- The Claude CLI after its installation by these scripts.

**What to know**

- With WSL 3.0.5 in the network mode Consomme, a page that a program in Linux offered at `localhost` did not open in Windows. We saw this on one computer.
- What was not tested in 1.0.0-rc.1 stands below and is not tested here either.

## 1.0.0-rc.1

27 December 2026. The first release candidate. The file inside carries the number 1.0.0.

**What it is**

- One double-click installs CentOS Stream 10, Ubuntu 26.04 LTS or Debian 13 in WSL 2, ready for development. An interrupted setup continues where it stopped.
- A guide that works offline and writes each command with your names and folders. The manual says the same as plain text.
- SSH keys, Git and signed commits in a few questions.
- External disks: create, connect, disconnect, back up and check.
- Backups of a whole system or of one disk, a restore under a new name or place, a reinstall that brings your settings and chosen folders back, moving and removing.
- Every folder in `scripts` works alone.

**How it was tested**

- On Windows 11 for x64, in three test computers with CentOS, Ubuntu and Debian: 3,076 checks from the first command to the last, and all of them passed.
- An account without the rights of an administrator, and the move to a new Windows with only the ZIP and the backups, on all three systems.

**Known fault**

- A restore that is ended by force before its last step leaves a finished copy. If you had installed that Linux by hand, the copy starts as root and not with your login, and the same command only says that the name is taken. The original Linux and the backup are not touched. Start the copy with `wsl -d NAME`. If it starts as root, run `wsl --manage NAME --set-default-user LOGIN`. Or delete the copy with `-Action Remove` and restore again.

**What to know**

- PCs with an ARM processor are not supported yet. Setup stops there before it downloads or installs anything.
- Not tested: Windows 10, a proxy, a second physical drive, graphical programs, an Android app on a real phone over USB, and Fast Startup of Windows.
- MIT licence. It stands in the repository and not yet in the ZIP, because the ZIP is exactly the tested file.
