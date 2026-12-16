# Seedbox Bootstrap

用于 Ubuntu 24.04 x86_64 专用服务器。需要可安装当前内核头文件的 APT 源，以及已挂载并登记在 `/etc/fstab` 的 PT 分区。新装 qBittorrent 需要支持 x86-64-v3 的 CPU。

脚本持久化 CPU 性能模式，检查 PT 分区和软件 RAID 的 4 KiB 对齐，安装 qBittorrent 5.0.5 / libtorrent 1.2.20 / x64_v3，设置 10240 MiB 缓存，并用 Jerry 的安装器启用 BBRx。

仓库已公开。服务器装好 `git` 后，可以直接克隆并安装，无需登录 GitHub。

```bash
bash -c 'git clone https://github.com/zyy3096/seedbox-bootstrap.git && cd seedbox-bootstrap && sudo bash install.sh'
```

新装的 qBittorrent 以专用账户运行，直接把文件下载到挂载点（默认 `/PT/`）。未完成和已完成的文件使用同一个目录，完成后不搬移。必要时，脚本通过 ACL 给专用账户授予挂载点写入权限。传入端口为 `55000`。重复执行会保留已生成的 qBittorrent 配置，请使用同一个挂载点。

如果服务器已有其他 qBittorrent 服务或进程，安装器会沿用它的版本、账号、端口和下载目录，并完成 PT 分区对齐检查、CPU 性能模式和 BBRx 配置。

新装完成后，命令行会显示 WebUI 地址、账号 `admin` 和随机密码。直接在浏览器打开 `http://服务器IP:8080/`，无需 SSH 转发。服务器防火墙和云安全组需要允许你的设备访问 TCP 8080。重新运行安装脚本时，已有 WebUI 配置和密码会保留。

安装程序会校验仓库内的 qBittorrent 构建和 BBRx 文件。也可以下载完整 ZIP，在服务器解压后到解压目录运行 `sudo bash install.sh`。Ubuntu 的 APT 软件源仍需可用。
