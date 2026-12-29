#!/usr/bin/env bash
# Install awsread for the current user (no sudo needed).
#   ./install.sh                 installs to ~/.local
#   PREFIX=/opt/awsread ./install.sh
# SPDX-License-Identifier: MIT
set -eu
src=$(cd "$(dirname "$0")" && pwd)
prefix=${PREFIX:-$HOME/.local}

mkdir -p "$prefix/bin" "$prefix/share/awsread"
cp "$src/rules/awsread.rules" "$prefix/share/awsread/awsread.rules"
cp "$src/bin/awsread" "$prefix/bin/awsread"
chmod 755 "$prefix/bin/awsread"

echo "Installed $prefix/bin/awsread"
case ":$PATH:" in
    *":$prefix/bin:"*) ;;
    *) echo "Add $prefix/bin to your PATH, for example:"
       echo "  echo 'export PATH=\"$prefix/bin:\$PATH\"' >> ~/.bashrc && source ~/.bashrc" ;;
esac
