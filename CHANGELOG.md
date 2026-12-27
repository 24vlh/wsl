# Changelog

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
