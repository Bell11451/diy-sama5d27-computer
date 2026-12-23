#!/bin/bash
# Cross-compile a single C file and deploy it to /opt on the board.
#
# Usage:
#   ./scripts/deploy.sh <board-ip> <source.c> [remote-name]
#
# Environment:
#   RUN=0        only copy, do not execute
#   CROSS_COMPILE=...  override the cross compiler prefix
#
# Example:
#   ./scripts/deploy.sh 192.168.1.50 apps/hello/hello.c
set -euo pipefail

BOARD=${1:?usage: $0 <board-ip> <source.c> [remote-name]}
SRC=${2:?usage: $0 <board-ip> <source.c> [remote-name]}
NAME=${3:-$(basename "$SRC" .c)}

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/build/apps"
mkdir -p "$OUT"

CC="${CROSS_COMPILE:-arm-linux-gnueabihf-}gcc"
"$CC" -static -O2 -Wall -Wextra -o "$OUT/$NAME" "$SRC"

SSH="ssh -o StrictHostKeyChecking=accept-new"

if [ "${RUN:-1}" = 1 ]; then
	$SSH "root@$BOARD" \
		"mkdir -p /opt && cat > /opt/$NAME && chmod +x /opt/$NAME && /opt/$NAME" \
		< "$OUT/$NAME"
else
	$SSH "root@$BOARD" \
		"mkdir -p /opt && cat > /opt/$NAME && chmod +x /opt/$NAME" \
		< "$OUT/$NAME"
	echo "deployed $OUT/$NAME -> root@$BOARD:/opt/$NAME"
fi
