# Install and look after Linux on Windows

**Manual version** `v1.0.0-rc.2-preview`

**This is a preview.** Nobody has tested it from start to end on Windows yet. Use it where nothing depends on it. The [page with all releases](https://github.com/24vlh/wsl/releases) has the tested version, `v1.0.0-rc.1`.

These tools install CentOS Stream 10, Ubuntu 26.04 LTS or Debian 13 in WSL 2, set them up for development and help you look after them. The [interactive guide](Guide.html) covers the same steps and writes every command with your own names and folders. Open it from the extracted ZIP in any browser. It works offline. Use this manual if you prefer plain text.

You need Windows 11 on a 64-bit Intel or AMD processor. PCs with an ARM processor are not supported yet. Windows 10 may work, but it is not tested.

## A. Install

### 1. Get the ZIP

Download the ZIP and `SHA256SUMS` from the [page with all releases](https://github.com/24vlh/wsl/releases). Compare the SHA-256 of the ZIP with the line in `SHA256SUMS` and stop if they differ. Then right-click the ZIP and choose **Extract All**.

```powershell
(Get-FileHash 'D:\Downloads\wsl-v1.0.0-rc.2-preview.zip').Hash
```

### 2. Install Linux

Double-click **Start** in the extracted folder. Windows may warn you about a downloaded file. Choose **Run**, or **More info** and **Run anyway**. Start shows your choices on one screen:

- **System.** CentOS Stream 10, Ubuntu 26.04 LTS or Debian 13. You can install more than one, each with its own name and folder.
- **Tools.** Core or Full, see below.
- **Linux login.** Your Windows name in lowercase, unless you choose another one.
- **Name in WSL.** You type it to open Linux, for example `wsl -d CentOS10`.
- **Folder.** Everything goes into it: `tools` with a copy of these scripts and your choices, `linux` with the Linux system and `images` with the downloaded installation file. Without your choice it is `WSL\CentOS10` in your user folder. Plan at least 20 GB.

Type a number to change a line. Press Enter to install. It takes 5 to 30 minutes, depending on your connection:

- If PowerShell 7 is missing, Start asks whether to install it.
- If WSL is missing, Windows asks for your permission. Afterwards restart Windows and open **Start** again.
- The official image is downloaded and its SHA-256 is checked. Then six numbered steps run in Linux. Step 4, the packages, is the longest. When a command there takes long, the window says every minute that it is still working. You are not asked anything.
- At the end this distribution restarts once. The last line of the checks says **is ready. All checks passed**.

**If it stops,** read the first error and fix its reason, for example the network. Then open Start again. It continues where it stopped.

The new system becomes your default, so `wsl` alone opens it. The first time, Ubuntu may ask whether it may send data about your system to Canonical. Answer `y` or `n`. Nothing here depends on it.

**Core** has your own Linux login, Git, OpenSSH, Python 3, C++ build tools, Node.js with pnpm, TypeScript, the Nest CLI and the Angular CLI, PowerShell and a browser for tests. `npm`, `npx` and `yarn` are switched off. Use `pnpm`, and `pnpm dlx` in place of `npx`. **Full** adds Podman, the GitHub CLI, the Codex CLI with its sandbox, the Claude CLI, and Cairo. If your login has its own Claude CLI in `~/.local/bin`, it stays and no second one is installed. To sign in, run `codex login` and `claude`. Each needs an account with its maker.

**About sudo without a password.** Your Linux login can use `sudo` without a password. Every program that runs under it can change the whole Linux system. Use a Windows account that only you control.

### 3. Install without questions

The same in one command, for example with everything in `D:\WSL`. Add `-KeepDefault` to keep the default distribution you have, or replace `-Install` with `-DryRun` to only look. All options are listed under [the script](#setupps1).

```powershell
& 'D:\Downloads\wsl-v1.0.0-rc.2-preview\Start.cmd' -System centos -Workspace 'D:\WSL' -Access Core -Install
```

### 4. What you can set up next

All of this is optional, and each has its own script:

- [An SSH key](#scriptssshssh-setupsh) for servers and GitHub
- [Your name, email and defaults for Git](#scriptsgitgit-config-defaultssh) and [signed commits](#scriptsgitgit-signing-setupsh)
- [An external disk](#scriptsdiskwsl-diskps1) that survives a reinstall
- [Keep WSL running when it is idle](#scriptsidlewsl-idleps1)

**The examples from here on** use CentOS with everything in `D:\WSL`. For another system change the folder `linux\centos` to `linux\ubuntu` or `linux\debian`, and the name `CentOS10` to `Ubuntu-26.04` or `Debian`. Run the Windows commands in PowerShell, always with the same Windows account. For the scripts that run inside Linux, first open Linux in the tools folder:

```powershell
wsl -d CentOS10 --cd 'D:\WSL\tools'
```

## B. Look after it

### Update or repair

- **Check:** `-Action Verify` changes nothing.
- **Update:** `-Action Update` installs the newest packages and tools. Make a backup first.
- **Repair:** `-Action Configure` puts back what is missing or was changed. Your files and extra packages stay. The distribution restarts once.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\linux\centos\wsl-setup.ps1' -Action Update
```

### Install a newer version of these tools

Extract the newer ZIP into a new folder and run its Start with the tools folder you already have. It shows your saved choices. Press Enter to continue. Older files go to a folder named `replaced-` and the date.

```powershell
& 'D:\Downloads\wsl-v1.1.0\Start.cmd' -System centos -ToolsDirectory 'D:\WSL\tools'
```

### Back up and restore

- [Back up the whole distribution](#scriptsrecoverywsl-backupps1) in one file. External disks are not included.
- [Back up an external disk](#scriptsrecoverywsl-disk-backupps1) with its own script.
- **Get back one file:** restore the backup as a copy with a new name. In File Explorer open **Linux**, then the copy, then `home`, and copy the file to its old place. Afterwards [remove the copy](#scriptsrecoverywsl-backupps1) with `-Action Remove` and **its** name. It asks you to type that name.

### Save single folders and bring them back

This puts folders of Linux into one file on Windows, with their owners, rights and links, for example your projects or the settings of a program for another computer. Close the programs that use the folders first. The drive `E:` of Windows is `/mnt/e` in Linux. After `-C` stands the folder that contains them, then their names. A dot in place of the names takes everything.

```powershell
wsl -d CentOS10 -u root --exec tar --acls --xattrs --numeric-owner -czpf '/mnt/e/Backups/alex-2027-01-01.tar.gz' -C '/home/alex' 'projects' '.gitconfig'
```

Take a new file name each time, because a file with this name is replaced without a question. Compare the file with the folders. No message means that they are equal:

```powershell
wsl -d CentOS10 -u root --exec tar --acls --xattrs --numeric-owner -dzf '/mnt/e/Backups/alex-2027-01-01.tar.gz' -C '/home/alex'
```

To bring them back, here or in the Linux of another computer, name the folder that gets them. Files that are there already stay. Leave out `--skip-old-files` to replace them.

```powershell
wsl -d CentOS10 -u root --exec tar --acls --xattrs --numeric-owner --skip-old-files -xzpf '/mnt/e/Backups/alex-2027-01-01.tar.gz' -C '/home/alex'
```

- **The chats and settings of Codex and Claude** are `.codex`, `.claude` and `.claude.json`. The file then holds your sign-in too, so keep it where only you can read it.
- **Linux does not find the drive,** if you connected it after Linux started. For the drive `E:` run `wsl -d CentOS10 -u root --exec mount -m -t drvfs E: /mnt/e` once.
- **Each file keeps the number of its owner.** The first login of a Linux has the number 1000. If `id -u` shows another one on the new computer, run for example `sudo chown -R "$(id -u):$(id -g)" ~/projects` there.

### Go on with a new computer or a new Windows

Keep four things on another drive: the ZIP of these tools, a [backup of Linux](#scriptsrecoverywsl-backupps1), a [backup of each external disk](#scriptsrecoverywsl-disk-backupps1) and the file `setup.json` from `scripts\linux\<system>` in the tools folder. It holds your choices: the system, its name, your login and the folders. The guide writes these commands with your choices. On the new Windows:

- Extract the ZIP and put `setup.json` into that folder, beside Start. Then only save the tools. Start alone would install a new Linux.

```powershell
& 'D:\Downloads\wsl-v1.0.0-rc.2-preview\Start.cmd' -SaveOnly
```

- Install WSL, if this Windows does not have it. Then restart Windows.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\linux\centos\wsl-setup.ps1' -Action Prepare
```

- [Restore Linux](#scriptsrecoverywsl-backupps1) with its old name. Its folder is `linux` in the folder that Start showed, for example `D:\WSL\linux`.
- Now open **Start** in the extracted folder and press Enter. It finds this Linux, keeps your files and checks the tools.
- [Restore each external disk](#scriptsrecoverywsl-disk-backupps1), [connect it](#scriptsdiskwsl-diskps1) and turn Auto-mount on again.

### Reinstall Linux

To start again with a fresh system and keep your settings:

- Disconnect external disks. Their files are not touched.
- Run [the backup script](#scriptsrecoverywsl-backupps1) with `-Action Rebuild`. It loads what the new installation needs, lists what comes back, makes a full backup and checks it. Then it asks you to type the name and deletes the system. Press Enter alone to keep it.
- [Install again](#2-install-linux) with the same Linux login.
- Run the backup script with `-Action BringBack`.
- If the new system does not get finished, `next steps.txt` in the backup folder has the commands that bring the old one back as it was. They need no internet.
- **Connect your external disks again and turn Auto-mount on again.** That setting is part of the Linux system, not of the disk.

### Move Linux to another drive

This moves the distribution to a new or empty folder. The tools stay where they are. Make a backup first and save your work in Linux, because WSL is closed for the move. If another Linux is still running, the script names it and stops before anything is changed.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\linux\centos\wsl-setup.ps1' -Action Move -InstallDirectory 'E:\WSL\linux'
```

### Remove Linux

This deletes the distribution with everything in it, for good, after you type its name. There is no backup. External disks stay.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-backup.ps1' -Action Remove -Distribution CentOS10
```

Then delete the folder with the tools and the image in File Explorer, if you no longer need it. Copies of your SSH keys are in `.ssh` inside the tools folder. To remove WSL itself, uninstall **Windows Subsystem for Linux** in the Windows settings under **Apps**. Docker Desktop and other programs can need it.

## C. Each script

Every folder in `scripts` works on its own. You can copy one folder to another computer and use it there without the rest. These files are helpers and are not started by hand:

- `scripts/git/git-lib.sh`, `scripts/ssh/ssh-lib.sh`, `scripts/tooling/tooling-lib.sh` and `scripts/recovery/wsl-recovery-lib.ps1` hold what the scripts beside them share.
- `scripts/disk/wsl-disk.py` is the Linux part of the disk script, and `scripts/recovery/workspace_data.py` is the Linux part of the backup.
- In each folder of `scripts/linux`, `bootstrap-wsl.sh` is the Linux part of the setup. `wsl-setup-lib.ps1` holds shared functions. `system.sh` and `system.psd1` hold what is different about that system. `npm-guard.sh` answers when you type `npm`, `npx` or `yarn` and points you to pnpm.

### `setup.ps1`

**Install Linux and save the tools**. Shows your choices, copies the tools to a folder on your PC and installs Linux. Start opens it.

##### Choose on one screen

Without an option it shows what you chose the last time. Nothing changes until you press Enter.

```powershell
& 'D:\Downloads\wsl-v1.0.0-rc.2-preview\Start.cmd'
```

##### Or do it without questions

`-Install` installs at once. `-DryRun` only shows what would happen, with every file that would be copied. `-SaveOnly` saves the tools and the choices, so that you can install later.

```powershell
& 'D:\Downloads\wsl-v1.0.0-rc.2-preview\Start.cmd' -System centos -Workspace 'D:\WSL' -Access Core -DryRun
```

##### Options

- `-System` is `centos`, `ubuntu` or `debian`.
- `-Workspace` is the folder for everything. `-ToolsDirectory`, `-InstallDirectory` and `-ImageDirectory` replace single folders in it.
- `-Distribution` is the name in WSL, `-LinuxUser` your Linux login and `-Access` is `Core` or `Full`.
- `-KeepDefault` leaves your default distribution as it is.
- `-ConfigFile` reads the choices from a `setup.json`. Options on the command line win over it. A `setup.json` beside Start is used without this option, unless you name a system, a distribution or a folder.
- When Windows has to restart first, for example after WSL was installed, it ends with code 3010. Restart Windows, then run the same command again.

### `scripts/linux/<system>/wsl-setup.ps1`

**Install, update and check Linux**. Installs one system in WSL and keeps it in order. Each system has its own folder with this script.

##### Install or continue

`Install` does everything, also after a restart or an interruption. Run it again to continue. While Linux is being set up, Ctrl+C ends it after the current step, so that nothing is left half done.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\linux\centos\wsl-setup.ps1' -Action Install
```

##### Update and verify

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\linux\centos\wsl-setup.ps1' -Action Update
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\linux\centos\wsl-setup.ps1' -Action Verify
```

##### Options

- `Check` shows whether WSL is ready, and `Prepare` only installs or updates WSL itself. WSL 2.4.4 or newer is needed.
- `Download` only loads the installation file and checks it. If the publisher's server does not answer later, `Install` uses this file after checking it again.
- `Configure` repairs an installed system, and `Move` moves it to the folder in `-InstallDirectory`.
- The choices come from `setup.json` in the same folder. Without that file, add `-Distribution`, `-LinuxUser`, `-Access`, `-InstallDirectory` and `-ImageDirectory`.
- `-SourceImage` uses a `.wsl` file you already have. Add the SHA-256 from its publisher with `-SourceSha256`.
- A new system becomes your default distribution. `-KeepDefault` leaves the default as it is. A repair never changes it.
- Your own programs can run the Linux part directly. `bash bootstrap-wsl.sh --help` explains its events and exit codes, and how to install only Linux itself without the developer tools.
- To add single tools without the rest, run `bash bootstrap-wsl.sh --user=NAME --tools=git,node` as root in the folder of your system. You can name `git`, `node`, `python`, `podman` and `build`. Tools that are there already and your settings stay as they are. `--have` shows which of the five are there.
- On a very busy computer, WSL can answer too late. The script then says so and asks again for up to five minutes.
- Before Configure changes `/etc/wsl.conf`, it saves the old file beside it.
- `Configure` also sets up a supported system that you installed yourself. Add `-Distribution`, `-LinuxUser` and `-InstallDirectory` with its name, your login and its folder. If the folder is wrong, the message names the right one. Your files, your password and your package sources stay. Your login can then use `sudo` without the password.

### `scripts/recovery/wsl-backup.ps1`

**Back up or restore Linux**. Saves a whole distribution in one file, restores it under a new name, prepares a reinstall or removes it.

##### Back up

Save your work and close your Linux programs first. The command stops the distribution at once. Every backup gets its own folder with the date and time.

The script computes the SHA-256 of what WSL gives out before the drive gets it. Then it reads the finished file from the drive and compares. If the drive has something else, you get an error, and the folder keeps the ending `.partial`.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-backup.ps1' -Action Backup -Distribution CentOS10 -BackupDirectory 'E:\Backups'
```

##### Check a backup

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-backup.ps1' -Action Verify -Backup 'E:\Backups\CentOS10-20270101-120000'
```

##### Restore as a copy

The name and folder have to be new. Nothing is replaced. The copy starts with the same login as the original. Add `-DryRun` to only check the backup and the space.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-backup.ps1' -Action Restore -Backup 'E:\Backups\CentOS10-20270101-120000' -Distribution CentOS10-copy -InstallDirectory 'D:\WSL\CentOS10-copy'
```

If you use external disks in the copy, connect them again and turn Auto-mount on again.

##### Prepare a reinstall

First this loads the installation file of the new Linux and checks it. If that does not work, nothing is stopped or deleted. Then it lists what comes back later, stops Linux, makes a backup and checks it. It asks you to type the name and deletes the system. Press Enter alone to keep both, the system and the backup. Keep this Linux closed until you have answered. If you open it after the backup, it is not deleted, because newer work would be missing from the backup. Other Linux systems can keep running. Add `-DryRun` to only see the list.

External disks are not touched. The connected ones are listed, so that you can connect them again later. If a disk file lies in the folder of the distribution, move it to another folder first. The script stops until you do.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-backup.ps1' -Action Rebuild -Distribution CentOS10 -BackupDirectory 'E:\Backups' -SetupFolder 'D:\WSL\tools\scripts\linux\centos' -Include 'projects,.npmrc'
```

`-SetupFolder` is the folder of the script that installs this Linux again. For a Linux from elsewhere, use `-Image` with its installation file. It needs a file beside it with the same name and the ending `.sha256`, which holds the SHA-256 from the publisher.

The commands that come next also stand in `next steps.txt` in the backup folder, in case the window closes or the computer restarts. The last ones bring everything back as it was, without internet.

These come back by themselves: `.ssh`, `.gitconfig`, `.config/git`, `.config/gh`, `.config/systemd/user`, `.codex`, `.claude`, `.claude.json` and Podman volumes. Name anything else in your home folder with `-Include`, separated by commas.

##### Bring your files back

Install Linux again with the same login first. A file that is different now stays, and the saved one goes to a folder named `recovered-` and the date in your home folder.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-backup.ps1' -Action BringBack -Distribution CentOS10 -Backup 'E:\Backups\CentOS10-20270101-120000' -Include 'projects,.npmrc'
```

##### Remove

This deletes the distribution with everything in it, for good. It makes no backup and asks you to type the name first. External disks stay. To remove a restored copy, use the name of the copy.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-backup.ps1' -Action Remove -Distribution CentOS10
```

### `scripts/recovery/wsl-disk-backup.ps1`

**Back up or restore an external disk**. Copies one VHDX file, compares the copy with the original and restores it to a new file.

##### Back up

[Disconnect the disk](#scriptsdiskwsl-diskps1) first. A disk in use cannot be copied.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-disk-backup.ps1' -Action Backup -Path 'D:\WSL\disks\projects.vhdx' -BackupDirectory 'E:\Backups'
```

##### Check a backup

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-disk-backup.ps1' -Action Verify -Path 'E:\Backups\projects-20270101-120000'
```

##### Restore

The destination is a new file. An existing one is never replaced. The original and the copy have the same identity, so never connect both at the same time.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\recovery\wsl-disk-backup.ps1' -Action Restore -Path 'E:\Backups\projects-20270101-120000' -Destination 'D:\WSL\disks\projects-restored.vhdx'
```

### `scripts/disk/wsl-disk.ps1`

**Use an external disk**. Creates, connects and disconnects a disk file on Windows that keeps your projects apart from the Linux system.

##### A. Create a new disk

It makes a new file and never touches an existing one. The file starts small and grows up to the size you give. If other people have an account on this computer, put the file into your own user folder. In a folder such as `D:\WSL`, Windows usually lets every account change it.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' create 'D:\WSL\disks\projects.vhdx' -Folder /projects -SizeGB 50 -Distribution CentOS10 -AutoMount on
```

##### B. Connect a disk you have

The disk stays connected until you disconnect it or restart WSL or Windows. With `-AutoMount on` it also comes back after a restart.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' connect 'D:\WSL\disks\projects.vhdx' -Folder /projects -Distribution CentOS10 -AutoMount on
```

After you reinstall Linux, connect the disk again and turn Auto-mount on again. The setting is part of the Linux system, not of the disk.

A disk file grows and does not get smaller when you delete files. These scripts cannot compact it. The separate app WSL Disk Manager can.

##### See your disks

This lists the disks that this tool connected and says if Linux found errors on one. For any other disk, add the path of its file.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' status -Distribution CentOS10
```

##### Change Auto-mount or disconnect

If a program or a container still uses the disk, disconnect names it and leaves the disk connected. With Auto-mount on, a disconnected disk is back at the next start of Linux.

Podman can still hold the disk with its helper `catatonit`, also after its last container. Disconnect then says so and changes nothing. Run `podman system migrate` in Linux, with the account that it names, then disconnect again. This stops the running containers of that account. Disconnect names them, or says that none runs, so nothing is lost. If one of them belongs to a service, stop that service first. Otherwise the service starts the helper again at once, and its container within two minutes. Run the command also if a new container does not see a disk that you connected later.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' set 'D:\WSL\disks\projects.vhdx' -Distribution CentOS10 -AutoMount off
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' disconnect 'D:\WSL\disks\projects.vhdx' -Distribution CentOS10
```

##### If Linux finds errors on a disk

A power cut or a failing drive can damage the filesystem of a disk. At the first error the disk becomes read-only, so that nothing gets worse, and `status` and `connect` tell you. Your files can still be read. Don't go on working on the disk before it is repaired:

- Copy the files that matter to another place.
- Note the UUID that `status` shows.
- Turn Auto-mount off and disconnect the disk with the commands above, then [back it up](#scriptsrecoverywsl-disk-backupps1). A repair can remove damaged parts for good.
- Repair it with these commands and your UUID.

```powershell
wsl --mount 'D:\WSL\disks\projects.vhdx' --vhd --bare
wsl -d CentOS10 -u root --exec bash -c 'e2fsck -fy $(blkid -U 01234567-89ab-cdef-0123-456789abcdef)'
```

Then connect the disk again and turn Auto-mount on again. If a file is missing, look in the folder `lost+found` on the disk.

##### If the name of a folder is still taken

While a disk is connected, the empty folder under it is locked, so that nothing is saved in the wrong place. Disconnect removes the folder and gives the name back. If Linux or Windows stopped in the middle, the next start of Linux ends the work by itself. `finish` does the same at once.

`names` lists every folder that a disk uses or probably left behind, with its age, owner and content. It changes nothing. You choose what goes: `free` gives back one name. It never removes files.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' names -Distribution CentOS10
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' finish -Distribution CentOS10
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\disk\wsl-disk.ps1' free /projects -Distribution CentOS10
```

### `scripts/idle/wsl-idle.ps1`

**Keep WSL running when idle**. Without this, Linux stops shortly after its last program ends. Turn it on for servers and long tasks.

##### See the setting

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\idle\wsl-idle.ps1' status
```

##### Turn it on or off

It counts for every distribution of your Windows account and keeps their memory in use. Your other settings stay, and the old file is saved beside it first.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\idle\wsl-idle.ps1' on
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\idle\wsl-idle.ps1' off
```

##### Restart WSL

The setting counts from the next start of WSL. This stops all distributions, so save your work first.

```powershell
wsl --shutdown
```

##### Or do it by hand

Open `.wslconfig` in your Windows user folder with Notepad and add these lines. If `[general]` or `[wsl2]` is already there, put the line under it. Remove both lines again to turn it off.

```text
[general]
instanceIdleTimeout=-1

[wsl2]
vmIdleTimeout=-1
```

External disks stay connected without this setting.

### `scripts/ssh/ssh-setup.sh`

**Set up an SSH key**. Creates a key or uses the one you have, keeps a copy for the next installation and loads it whenever you open Linux.

##### A. Create a new key

It asks for the name of the key, the server and a short name. Press Enter for the suggestion. A key of that name that is in Linux already is used and never replaced, and nothing is sent anywhere.

```bash
bash scripts/ssh/ssh-setup.sh --assets="$PWD"
```

##### B. Use a key you already have

Name the folder on Windows that holds the key, for example from another computer or a backup. It lists the private keys there and asks which one you want. The key is copied, and the original stays. For several keys run it once for each.

```bash
bash scripts/ssh/ssh-setup.sh --assets="$PWD" --from='E:\Backup\.ssh'
```

##### The files and names of a key

- **Private key:** a file without an ending, for example `id_ed25519_work`. Its first line has the words `BEGIN` and `PRIVATE KEY`. Give it to nobody.
- **Public key:** the same name with `.pub`. The server gets this one. If the file is missing, the command works it out from the private key and shows it.
- **Name of the files:** letters, digits, dots, hyphens and underscores. You can rename a key, as long as both files keep the same name.
- **Short name:** what you type in place of the server, for example `git@github:owner/project.git`. Two keys for the same server need two short names, such as `github` and `github-work`.
- **A key from PuTTY** ends in `.ppk`. Open it in PuTTYgen and export it as an OpenSSH key first.

##### Give the public key to the server

At the end it shows your public key. On GitHub add it under Settings, SSH and GPG keys.

##### Another key, another server or a new installation

Run it again. After a reinstall it suggests the key you saved, and Enter brings all saved keys back. For more keys on the same server give each its own short name. `--key` names the key, for example `--key=id_ed25519_work`. The scripts below do the single steps.

##### Only create a key

This creates a key and nothing else. No copy is saved, and it is not registered or loaded. Leave out `--folder` to put it into `~/.ssh`.

```bash
bash scripts/ssh/ssh-setup.sh --key-only --key=id_ed25519_work --folder="$HOME/keys"
```

### `scripts/ssh/ssh-key-register.sh`

**Register an SSH key**. Saves a copy of a key in the tools folder on Windows and notes which server it belongs to.

##### Register

Run it in Linux, in the tools folder. `--id` is a short name that you use in place of the server, for example `git@github:owner/project.git`. Add `--dry-run` to only look.

```bash
bash scripts/ssh/ssh-key-register.sh --assets="$PWD" --key="$HOME/.ssh/id_ed25519" --host=github.com --id=github
```

##### Restore a missing public key

If a `.pub` file is missing beside a registered key, this creates it again from the private key.

```bash
bash scripts/ssh/ssh-key-register.sh --assets="$PWD" --repair-public
```

The tools folder now holds copies of your private keys in `.ssh`. Keep it private.

### `scripts/ssh/wsl-prep-ssh.sh`

**Copy saved SSH keys into Linux**. Copies the keys that these tools saved from the tools folder into your Linux home folder, also after a reinstall.

##### What it needs

The tools folder has a folder `.ssh` with the keys, and in it `autoadd\keys.list`. [Set up an SSH key](#scriptssshssh-setupsh) makes both, so for a key from elsewhere use that script with `--from`. The list has one line for each key: the file, the server and the short name.

```text
~/.ssh/id_ed25519|github.com|github
~/.ssh/id_ed25519_work|server.example.com|work
```

If you write the list yourself, each file that it names has to lie in `.ssh` beside the folder `autoadd`. The `.pub` files are welcome and not needed.

##### Copy

Run it in Linux, in the tools folder, as your own user. A different key with the same name in Linux is never replaced.

```bash
bash scripts/ssh/wsl-prep-ssh.sh --src="$PWD"
```

##### Then load them

Continue with [loading the keys](#scriptssshssh-installsh).

### `scripts/ssh/ssh-install.sh`

**Load SSH keys at login**. Loads all registered keys whenever you open Linux, so that you type each passphrase only once.

##### Install

It asks for the passphrase of each key and names the key, for example `Key 1 of 2: id_ed25519`. Nothing appears while you type. It saves the passphrase encrypted in Linux, together with the file that opens it. So whoever has this Linux or a backup of it can use the keys. The passphrase still protects the copies in the tools folder. Add `--allow-empty` if a key has none.

```bash
bash scripts/ssh/ssh-install.sh --install
```

##### Check

Open a new Linux window first. The check names every key that is loaded.

```bash
bash scripts/ssh/ssh-install.sh --verify --require-loaded
```

##### Start again

If a passphrase changed, this removes what the script made and sets it up again. Your keys stay. Add `--allow-empty` if a key has no passphrase.

```bash
bash scripts/ssh/ssh-install.sh --reinstall --yes
```

### `scripts/git/git-config-defaults.sh`

**Set up Git**. Sets your name and email for commits and three common defaults: a new repository starts with the branch `main`, `git pull` puts your commits after the new ones without a merge, and it sets unfinished changes aside meanwhile.

##### Keep your name and email private

Everybody can read the name and the email in the commits that you publish. Any name works, also a nickname. GitHub gives you an address that hides yours: open [your email settings](https://github.com/settings/emails), turn on **Keep my email addresses private** and copy the address that it shows, such as `12345678+alex@users.noreply.github.com`. Turn on **Block command line pushes that expose my email** too. This counts for new commits. Earlier ones keep their name and address.

##### Look first

```bash
bash scripts/git/git-config-defaults.sh --print
```

##### Apply

Use `--advanced-defaults` for more settings, or no option at all to be asked.

```bash
bash scripts/git/git-config-defaults.sh --defaults --name='Alex Example' --email='12345678+alex@users.noreply.github.com'
```

### `scripts/git/git-signing-setup.sh`

**Sign Git commits**. Makes Git sign every commit with one of your keys, so that others can check it is yours.

##### Use an SSH key

```bash
bash scripts/git/git-signing-setup.sh --ssh-key="$HOME/.ssh/id_ed25519"
```

On GitHub, add the same public key a second time, as a Signing Key.

##### Other choices

- `--gpg-key=` and an ID uses a GPG key.
- `--none` turns signing off.
- `--report` shows the current setting, and `--dry-run` shows what would change.

### `scripts/git/git-config-verify.sh`

**Check the Git setup**. Checks that your name and email are set, commits are signed and a pull uses rebase.

##### Check

It changes nothing. `--report` shows the settings without judging them, and `--json` is for other programs.

```bash
bash scripts/git/git-config-verify.sh
```

### `scripts/tooling/wsl-android-sdk.sh`

**Install the Android tools**. Installs the Android SDK, build tools and Java 21 for building Android apps in Linux.

##### Look first

```bash
bash scripts/tooling/wsl-android-sdk.sh --dry-run
```

##### Install

The Android SDK has its own licence, which this accepts for you. Each release of these scripts installs versions that were tested together. `--update` installs those again and updates the tools for connected phones.

```bash
sudo bash scripts/tooling/wsl-android-sdk.sh --install
```

##### Check

```bash
bash scripts/tooling/wsl-android-sdk.sh --verify
```

Android Studio, the emulator and the NDK are not included.

### `scripts/tooling/wsl-test-tooling.sh`

**Prepare browser tests**. Installs what browser tests with Playwright need in Linux and checks a project.

##### Install

Go to your project first and give the full path of the tools folder, for example `/mnt/d/WSL/tools`.

```bash
sudo bash /mnt/d/WSL/tools/scripts/tooling/wsl-test-tooling.sh --install --project-dir="$PWD"
```

##### Check

```bash
bash /mnt/d/WSL/tools/scripts/tooling/wsl-test-tooling.sh --verify --project-dir="$PWD"
```

The test tools themselves stay part of your project.

### `scripts/tooling/codex-sandbox-prereqs.sh`

**Prepare the Codex sandbox**. Installs Bubblewrap, which Codex uses to keep commands apart from the rest of the system.

##### Install

Full already has it.

```bash
sudo bash scripts/tooling/codex-sandbox-prereqs.sh --install
```

##### Check

```bash
bash scripts/tooling/codex-sandbox-prereqs.sh --verify
```

### `scripts/tooling/codex-wsl-doctor.sh`

**Check Codex in Linux**. Shows the state of the Codex CLI and updates it when you ask.

##### Look and check

```bash
bash scripts/tooling/codex-wsl-doctor.sh --report
bash scripts/tooling/codex-wsl-doctor.sh --verify
```

`--verify` tests the sandbox first and then asks Codex to check itself. As long as you have not signed in with `codex login`, Codex names that and ends with an error.

##### Update

It never changes your Codex settings or the Codex app on Windows.

```bash
bash scripts/tooling/codex-wsl-doctor.sh --update
```

### `scripts/certificates/ades-certgen.ps1`

**Create test certificates**. Makes certificates for testing document signatures. They have no legal value.

##### Open the menu

It uses the OpenSSL in your Linux system. Nothing is added to the Windows certificate store.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\certificates\ades-certgen.ps1' -Distribution CentOS10
```

##### Choose a task directly

`generate` creates a test authority and a signer, `convert` makes a PFX file from a certificate and its key, and `inspect` shows what is in a certificate. Add `-DryRun` to only look.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\tools\scripts\certificates\ades-certgen.ps1' -Mode inspect -Distribution CentOS10
```

## D. When something goes wrong

Read the first error, not the last one. The scripts say what to do next. Opening Start or running the same command again is safe and continues where it stopped.

### WSL is not installed or not ready

[Start](#2-install-linux) installs it. Choose **Yes** when Windows asks for permission, then restart Windows. If that fails, open PowerShell as administrator and run `wsl --install --no-distribution`. That window stays open and shows the reason.

### Windows cannot start Linux or virtual machines yet

Restart Windows if you have not done that since WSL was installed. If it still fails, switch on virtualization in the firmware of your computer. The setting is often called Intel VT-x, AMD-V or SVM. Then run Prepare and restart Windows. If your computer is itself a virtual machine, its host has to allow nested virtualization.

### Failed to configure network, falling back to Consomme

WSL could not set up its usual network, called NAT, and uses another one, called Consomme. It decides this each time it starts. These tools and an update of the packages do not change it.

- Linux is usually online all the same.
- A website that runs in Linux may not open in Windows at `localhost`. We saw this with WSL 3.0.5.
- Restart Windows. If the message comes back, run `wsl --update` in PowerShell and restart Windows once more.

The reason is not known in every case. Microsoft has an [open report about it](https://github.com/microsoft/WSL/issues/42313).

### The file is not digitally signed

Use the whole command with `-ExecutionPolicy Bypass`. If your organisation requires signed scripts, that rule wins.

### The name or folder is already taken

`wsl --list --verbose` shows which names are in use. Choose another name and folder. If you want to look after a system that you installed yourself, see `Configure` under [the setup script](#scriptslinuxsystemwsl-setupps1).

### Verify shows [WRONG]

Run `-Action Configure`, then Verify again. The most common reasons are a changed file in `/etc`, a removed package or an interrupted update.

### A download fails

Inside Linux the error says whether your connection or one server is the problem. Run the same command again later. Without a connection it says so after about two minutes. If your network needs a proxy, set it in Windows and in Linux.

If this happens during a reinstall and you need your old Linux back now, open `next steps.txt` in the backup folder. Its last commands need no internet.

### Permission denied (publickey)

Run `ssh-add -l` in a new Linux window. If the key is not listed, [load the keys](#scriptssshssh-installsh). If it is listed, the server does not know it yet. Add the `.pub` file there.

### Another program uses this file

A disk can be connected in only one place. If Windows shows it as a drive, eject it there. If another distribution uses it, disconnect it there with `-Distribution`.

### Your Windows account needs full control of this file

The disk file was made by an administrator. The message contains the `icacls` command that fixes it. Run it once as administrator and connect again.

### Linux found errors in the filesystem of this disk

The disk takes no more changes, so nothing gets worse, and your files can still be read. [Save them and repair the disk](#scriptsdiskwsl-diskps1).

### The disk is not there after a restart

Auto-mount is off, or Linux was reinstalled. Connect it again with `-AutoMount on`.

### Linux keeps stopping

That is normal when nothing runs in it. [Keep WSL running when idle](#scriptsidlewsl-idleps1) changes it.

## E. Work on these tools

Run this in Linux in a checkout of the project. It needs `shellcheck`, `pwsh`, `python3` and `node`, and works with temporary folders and made-up commands in place of WSL.

```bash
bash tests/validate.sh
```

`--quick` only reads the files and skips the tests. After a change to this manual, renew the script pages in the interactive guide:

```bash
python3 -I -B tests/guide.py --write
```
