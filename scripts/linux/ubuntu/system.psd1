# What the Windows scripts in this folder need to know about Ubuntu 26.04 LTS.
@{
    Id = 'ubuntu'
    Name = 'Ubuntu 26.04 LTS'
    Distribution = 'Ubuntu-26.04'
    # Microsoft's own list, which "wsl --install" uses too. It names the current image and its SHA-256.
    List = 'https://raw.githubusercontent.com/microsoft/WSL/master/distributions/DistributionInfo.json'
    ListFamily = 'Ubuntu'
    ListName = 'Ubuntu-26.04'
}
