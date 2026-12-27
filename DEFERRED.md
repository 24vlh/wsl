# Open checks and ideas

This list stays in the repository. It is not part of the release.

## Open checks

The offline tests use made-up commands in place of WSL. These checks need a real computer. Record the version, the system and the result, and keep the first error even if a second try works.

- [ ] **Windows 10.** Open Start on a computer without PowerShell 7 and WSL. Keep the first error, the exit code and the result after a restart.
- [ ] **A proxy or a slow connection.** Interrupt a download, then run the same command again.
- [ ] **A second physical drive.** Back up and restore a large distribution and a large disk to another drive.
- [ ] **Graphical programs.** Open one in each system with the desktop of Windows.
- [ ] **Android on a phone.** Build an app and install it over USB from each system.

## Ideas

None of these is planned or approved.

- **Bring back a whole home folder after a reinstall.** Today a reinstall brings back settings and the folders you name, and a restored copy holds everything. Bringing back all old settings and caches could also bring back the problem that led to the reinstall.
- **Use one partition inside a larger virtual disk.** Today a disk file holds one ext4 file system without partitions. It would have to be proven that other partitions stay untouched.
- **Connect physical disks.** Today only VHDX files work. Windows volumes and other drives would need protection.
- **Download and check a release from a launcher.** Today you download the ZIP, compare its SHA-256 and extract it yourself.
