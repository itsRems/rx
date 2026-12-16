#!/usr/bin/env bash
# rx installer: clones rx and links the command into ~/.local/bin.
#   curl -fsSL https://raw.githubusercontent.com/itsRems/rx/main/install.sh | bash
set -euo pipefail
dir="${RX_INSTALL_DIR:-$HOME/.local/share/rx}"
bin="${RX_BIN_DIR:-$HOME/.local/bin}"
cfg="${RX_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/rx}"
for t in git ssh node python3; do
  command -v "$t" >/dev/null || { echo "rx: needs $t on this machine" >&2; exit 1; }
done
# rx needs bash 4 or newer first on PATH (macOS ships 3.2: brew install bash).
v="$(bash -c 'echo "${BASH_VERSINFO[0]}"')"
if [ "${v:-0}" -lt 4 ]; then
  echo "rx: needs bash 4+ first on PATH (found $(bash --version | head -1)); on macOS: brew install bash" >&2
  exit 1
fi
if [ -d "$dir/.git" ]; then
  git -C "$dir" pull -q --ff-only
else
  git clone -q https://github.com/itsRems/rx.git "$dir"
fi
mkdir -p "$bin" "$cfg/repos"
ln -sf "$dir/bin/rx" "$bin/rx"
[ -f "$cfg/config" ] || cp "$dir/examples/config" "$cfg/config"
touch "$cfg/ssh_config"; chmod 600 "$cfg/ssh_config"
echo "rx installed: $bin/rx -> $dir/bin/rx"
echo "config: $cfg/config (edit RX_BOXES and RX_ROOTS)"
case ":$PATH:" in *":$bin:"*) ;; *) echo "add $bin to your PATH" ;; esac
echo "next: SETUP.md, step 2 (boxes)"
