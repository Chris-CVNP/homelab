Steelbyte Proxmox RDP Clipboard Launcher (v2)

Opens a Windows Remote Desktop session to a Windows VM with clipboard redirection in both directions. Ctrl+C and Ctrl+V work between the desktop and the VM for text, images, and files. No SPICE, noVNC clipboard panel, or guest tools are needed.

The launcher first checks whether the desktop can reach the VM's Remote Desktop port (TCP 3389) directly. If it can, it connects directly. If it cannot (for example, pfSense blocks VLAN 65 from reaching the server VLAN), it carries the connection through an SSH tunnel to the Proxmox host. It does not save SSH or Windows passwords.

ONE-TIME WINDOWS VM SETUP
1. The VM must run Windows Pro, Education, Enterprise, or Windows Server. Windows Home cannot host incoming Remote Desktop sessions.
2. In the VM, open Settings > System > Remote Desktop and turn Remote Desktop on.
3. Sign in with a Windows user account that has a password and permission to use Remote Desktop.
4. Find the VM's IPv4 address in Settings > Network & Internet > the active adapter > IPv4 address. The launcher remembers this address after the first run.

RUN IT
1. Keep Run-Proxmox-RDP-Clipboard.cmd and Proxmox-RDP-Clipboard.ps1 together in the same folder.
2. Double-click Run-Proxmox-RDP-Clipboard.cmd.
3. Enter the Windows VM's IP address. The launcher reports whether it is connecting directly or through the SSH tunnel.
4. Tunnel mode only: enter the Proxmox SSH login, then sign in to SSH in the separate SSH window if prompted.
5. Sign in to Windows in Remote Desktop. The first time, Remote Desktop warns that the VM's certificate cannot be verified; this is expected for a self-signed certificate. Confirm and continue.
6. Copy and paste normally with Ctrl+C and Ctrl+V. When you close Remote Desktop, the launcher closes the tunnel and cleans up on its own.

NOTES
- The default Proxmox SSH target is root@10.10.50.10. Change it at the prompt if your Proxmox host uses a different address or account.
- The first SSH connection may ask you to trust the Proxmox host key. Verify the fingerprint through a trusted channel before accepting it.
- If the launcher window is closed with X while a tunnel is open, the next run closes the leftover tunnel and deletes its temporary files.
- In tunnel mode the VM sees the connection coming from the Proxmox host, not from the desktop. Failed Windows sign-ins still count toward the VM's account lockout policy.
- To force tunnel mode even when a direct path exists, run: powershell.exe -NoProfile -ExecutionPolicy Bypass -File Proxmox-RDP-Clipboard.ps1 -ForceTunnel
- Windows locks the VM's local console session while Remote Desktop is connected. This is normal.
- Clipboard is redirected. Drives, printers, serial ports, smart cards, and point-of-service devices are not redirected.
- Requires Remote Desktop Connection (mstsc.exe). Tunnel mode also requires the Windows OpenSSH Client (ssh.exe).
