# Security

Report a weakness privately with [Report a vulnerability](https://github.com/24vlh/wsl/security/advisories/new), not in a public issue. Say which version you use, what somebody could do and the steps that show it. Leave out real passwords, keys and personal data.

The newest version gets the correction. The scripts look for no updates by themselves, so watch the [releases](https://github.com/24vlh/wsl/releases).

These parts deserve the closest look: the downloads and how they are checked, SSH keys and the agent, everything that runs with the rights of an administrator or as root, and backups, because they can hold private keys.

Two choices are known and stand in the [README](README.md): your Linux login can use `sudo` without a password, and every program that runs under it can too.
