# Linux on Windows

Install CentOS Stream 10, Ubuntu 26.04 LTS or Debian 13 in WSL 2, ready for development, and keep it in order.

## Start

1. **[Download the latest release](https://github.com/24vlh/wsl/releases/latest)** and compare its SHA-256 with the file `SHA256SUMS` that you find beside it on that page. Stop if they differ.
2. Right-click the ZIP and choose **Extract All**.
3. Double-click **Start**. Windows warns about a downloaded file, choose **Run**. Start shows your choices, and Enter installs.

If PowerShell 7 or WSL is missing, Start installs it after you agree. After a first installation of WSL, restart Windows and open Start again. It continues where it stopped.

`Guide.html` in the same folder helps you with everything else: SSH keys, Git, external disks, backups, updates, moving and removing. It works offline and writes each command with your names and folders. The [manual](MANUAL.md) has the same as plain text.

You need Windows 11 on a 64-bit Intel or AMD processor. PCs with an ARM processor are not supported yet. Windows 10 may work, but it is not tested.

**Good to know before you start.** Your Linux login can use `sudo` without a password, so every program that runs under it can change the Linux system. `npm`, `npx` and `yarn` are switched off. Use `pnpm`, and `pnpm dlx` in place of `npx`. The new system becomes your default WSL distribution.

## What is in the folders

- `Start.cmd` and `setup.ps1` install Linux and save the tools on your PC.
- `scripts/linux/centos`, `scripts/linux/ubuntu` and `scripts/linux/debian` each install, update, move and check one system.
- `scripts/recovery` backs up, restores and removes a distribution, and backs up a disk.
- `scripts/disk` creates, connects and disconnects external disks.
- `scripts/idle` keeps WSL running when nothing is open.
- `scripts/ssh` and `scripts/git` set up SSH keys, Git and signed commits.
- `scripts/tooling` adds the Android tools, browser tests and the Codex sandbox.
- `scripts/certificates` makes certificates for testing document signatures.

A folder in `scripts` needs nothing outside itself. Copy it to another computer and run it there. The three folders in `scripts/linux` are separate in the same way.

## Your files

A backup of a distribution holds the whole Linux system with your home folder. An external disk is a separate file and needs [its own backup](MANUAL.md#scriptsrecoverywsl-disk-backupps1). Backups and the tools folder can hold private keys, so keep them where only you can read them.
