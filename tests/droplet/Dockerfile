# A machine like a DigitalOcean droplet: Ubuntu with systemd, Docker and ufw.
FROM ubuntu:26.04
ENV container=docker DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y systemd systemd-sysv dbus ca-certificates curl gnupg ufw jq postgresql-client iproute2 iptables openssl procps
RUN install -m 0755 -d /etc/apt/keyrings \
 && curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg \
 && . /etc/os-release \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" > /etc/apt/sources.list.d/docker.list \
 && apt-get update && apt-get install -y docker-ce docker-ce-cli containerd.io && systemctl enable docker
RUN systemctl mask systemd-resolved systemd-networkd-wait-online getty.target console-getty.service || true
VOLUME ["/var/lib/docker", "/var/lib/containerd"]
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
