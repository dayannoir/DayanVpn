#!/bin/sh
# Starts the core. The data folder is the volume /var/lib/dayanvpn.
# The first start opens the panel and the proxy to the network
# (dayan-vpn-core -setup-server) and prints the logins.
set -eu

data=/var/lib/dayanvpn
old=/var/lib/arman-vpn

# Migrate a volume left at the pre-rebrand path to the new one, once, so an
# existing installation keeps its accounts and settings. Only when the new
# folder is absent: a volume already mounted at the new path is used as it is.
if [ -d "$old" ] && [ ! -e "$data" ]; then
  mv "$old" "$data"
  echo "migrated the data folder from $old to $data"
fi

mkdir -p "$data"
if [ ! -f "$data/config.json" ]; then
  dayan-vpn-core -data-dir "$data" -setup-server=-
fi
exec dayan-vpn-core -plain -data-dir "$data"
