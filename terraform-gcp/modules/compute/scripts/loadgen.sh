#!/bin/bash
set -euxo pipefail
apt-get update
apt-get install -y apt-transport-https ca-certificates curl gnupg lsb-release git jq build-essential
curl -s https://dl.k6.io/deb/key.gpg | gpg --dearmor -o /usr/share/keyrings/k6-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/k6-archive-keyring.gpg] https://dl.k6.io/deb stable main" >/etc/apt/sources.list.d/k6.list
apt-get update && apt-get install -y k6
git clone https://github.com/wg/wrk.git /opt/wrk
make -C /opt/wrk
ln -sf /opt/wrk/wrk /usr/local/bin/wrk
curl -L https://hey-release.s3.us-east-2.amazonaws.com/hey_linux_amd64 -o /usr/local/bin/hey
chmod +x /usr/local/bin/hey
curl -LO https://dl.k8s.io/release/v1.30.0/bin/linux/amd64/kubectl
install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
