#!/usr/bin/env bash
# Debian-compatible package catalogue, separated from the installation engine.
# No Kali rolling repositories are used. Missing packages are reported by the engine.

install_base_catalogue() {
  install_packages ca-certificates curl wget gnupg sudo whiptail extrepo xfconf x11-xserver-utils flatpak
}

install_desktop_catalogue() {
  if [[ $TARGET_DESKTOP == gnome ]]; then
    install_packages gnome-shell gnome-session gnome-control-center gnome-terminal \
      fonts-firacode fonts-noto-core fonts-noto-color-emoji file-roller
  else
    install_packages xfce4 xfce4-power-manager xfce4-terminal xfce4-screensaver xfce4-settings \
      fonts-firacode fonts-noto-core fonts-noto-color-emoji \
      thunar-archive-plugin file-roller ristretto
  fi
}

install_security_catalogue() {
  security_group reconnaissance nmap masscan amass theharvester dnsrecon netdiscover \
    wireshark tshark tcpdump arp-scan whois bind9-dnsutils traceroute mtr-tiny netcat-openbsd socat dnsenum
  security_group web sqlmap nikto gobuster ffuf dirb wfuzz whatweb
  security_group passwords hydra john hashcat cewl crunch seclists
  security_group forensics sleuthkit autopsy yara foremost binwalk libimage-exiftool-perl testdisk volatility3
  security_group reverse-engineering gdb radare2 strace ltrace checksec python3-ropgadget hexedit ghidra
  security_group auditing lynis clamav clamav-daemon rkhunter chkrootkit openscap-scanner auditd aide
}

install_development_catalogue() {
  install_packages build-essential gcc g++ make cmake ninja-build git git-lfs gh \
    python3 python3-venv python3-dev python3-pip pipx python3-pip-whl \
    default-jdk golang-go rustc cargo ruby ruby-dev gdb shellcheck shfmt \
    pre-commit jq yq direnv fzf tmux ripgrep bat eza tree ncdu \
    openssh-client rsync pkg-config
}
