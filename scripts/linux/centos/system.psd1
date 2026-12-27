# What the Windows scripts in this folder need to know about CentOS Stream 10.
@{
    Id = 'centos'
    Name = 'CentOS Stream 10'
    Distribution = 'CentOS10'
    # The newest image in the project's own checksum list. The build time is part of the file name.
    Checksums = 'https://mirror.stream.centos.org/SIGs/10-stream/altimages/images/wsl/x86_64/SHA256SUM'
    ImageName = 'CentOS-Stream-Image-WSL-Base\.x86_64-10-\d{12}\.wsl'
}
