#!/bin/bash

set -euo pipefail

# Default desktop, lock screen, and login screen wallpaper
WALLPAPER=/usr/share/backgrounds/aurora/jonatan-pie-aurora
IMAGE="$WALLPAPER/contents/images/3944x2770.jxl"

test -f "$IMAGE"

ln -sfnT "$WALLPAPER" /usr/share/wallpapers/Aurora
ln -sfnT "$IMAGE" /usr/share/backgrounds/default.jxl
ln -sfnT "$IMAGE" /usr/share/backgrounds/default-dark.jxl
