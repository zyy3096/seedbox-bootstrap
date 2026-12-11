# Seedbox Bootstrap

用于刚装好的 Ubuntu 24.04 专用服务器。需要支持 x86-64-v3 的 CPU、可安装当前内核头文件的 APT 源，以及已挂载并登记在 `/etc/fstab` 的 PT 分区。

脚本持久化 CPU 性能模式，检查 PT 分区和软件 RAID 的 4 KiB 对齐，安装 qBittorrent 5.0.5 / libtorrent 1.2.20 / x64_v3，设置 10240 MiB 缓存，并用 Jerry 的安装器启用 BBRx。

```bash
sudo bash install.sh          # 默认 /PT
sudo bash install.sh /mnt/pt  # 可选：指定其他已有挂载点
```

脚本适用于新机，不迁移种子，也不重新分区或格式化。qBittorrent 以专用账户运行，直接把文件下载到挂载点（默认 `/PT/`）。未完成和已完成的文件使用同一个目录，完成后不搬移。必要时，脚本通过 ACL 给专用账户授予挂载点写入权限。传入端口为 `55000`。重复执行会保留已生成的 qBittorrent 配置，请使用同一个挂载点。

WebUI 默认仅监听本机。请在电脑上通过 SSH 转发访问：

```bash
ssh -N -L 8080:127.0.0.1:8080 USER@SERVER
```

打开 [本机 WebUI](http://localhost:8080)，用户名为 `admin`。在服务器运行 `sudo journalctl -u seedbox-qbittorrent -b --no-pager` 查看首次启动生成的临时密码，登录后可修改密码。
