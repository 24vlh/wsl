# What the Windows scripts in this folder need to know about Debian 13.
@{
    Id = 'debian'
    Name = 'Debian 13'
    Distribution = 'Debian'
    # Microsoft's own list, which "wsl --install" uses too. It names the current image and its SHA-256.
    List = 'https://raw.githubusercontent.com/microsoft/WSL/master/distributions/DistributionInfo.json'
    ListFamily = 'Debian'
    ListName = 'Debian'
}
