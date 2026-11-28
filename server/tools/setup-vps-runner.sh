#!/usr/bin/env bash
# Sets up the VPS as the GitHub Actions runner that deploys the server (.github/workflows/server.yml).
# Run it once on the VPS, as root, on Debian or Ubuntu. From the repo on the Mac:
#
#   scp server/tools/setup-vps-runner.sh vps:
#   ssh -t vps sudo bash setup-vps-runner.sh <registration token>
#
# The token comes from github.com/tchardonnens/complice › Settings › Actions › Runners › New self-hosted runner
# (the value after --token). It works for an hour. Running the script again replaces the runner.
set -euo pipefail

TOKEN=${1:?usage: setup-vps-runner.sh <registration token>}
REPO=https://github.com/tchardonnens/complice
RUNNER_USER=github-runner
DIR=/opt/actions-runner

[ "$(id -u)" = 0 ] || { echo "run as root (sudo)" >&2; exit 1; }
[ -x /usr/local/bin/k3s ] || { echo "no k3s at /usr/local/bin/k3s: is this the VPS?" >&2; exit 1; }

case "$(uname -m)" in
  x86_64) arch=x64 ;;
  aarch64) arch=arm64 ;;
  *) echo "unsupported CPU $(uname -m)" >&2; exit 1 ;;
esac

echo "== Packages"
apt-get update -qq
apt-get install -y -qq curl git jq ca-certificates > /dev/null
command -v docker > /dev/null || apt-get install -y -qq docker.io > /dev/null
systemctl enable --now docker

echo "== User $RUNNER_USER"
id "$RUNNER_USER" > /dev/null 2>&1 || useradd --create-home --shell /bin/bash "$RUNNER_USER"
usermod -aG docker "$RUNNER_USER"
# The one root command a deploy needs: loading the new image into k3s.
echo "$RUNNER_USER ALL=(root) NOPASSWD: /usr/local/bin/k3s ctr images import -" > /etc/sudoers.d/github-runner
chmod 440 /etc/sudoers.d/github-runner
visudo -cf /etc/sudoers.d/github-runner > /dev/null

echo "== Runner"
if [ -f "$DIR/.runner" ]; then
  (cd "$DIR" && ./svc.sh stop || true; ./svc.sh uninstall || true)
  rm -rf "$DIR"
fi
version=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')
mkdir -p "$DIR"
curl -fsSL "https://github.com/actions/runner/releases/download/v$version/actions-runner-linux-$arch-$version.tar.gz" | tar xz -C "$DIR"
chown -R "$RUNNER_USER:$RUNNER_USER" "$DIR"
"$DIR/bin/installdependencies.sh" > /dev/null
sudo -u "$RUNNER_USER" "$DIR/config.sh" --unattended --replace \
  --url "$REPO" --token "$TOKEN" --name "$(hostname)" --labels vps --work _work
(cd "$DIR" && ./svc.sh install "$RUNNER_USER" && ./svc.sh start)

echo
echo "Done: runner $(hostname) (label vps) is online. Check it at $REPO/settings/actions/runners"
