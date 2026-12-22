#!/bin/bash
# Runs inside ghcr.io/void-linux/void-mklive (glibc). Output: out/*.iso
set -euo pipefail

REPO=https://repo-default.voidlinux.org/current
INC=/tmp/include

xbps-install -Syu -R "$REPO" xbps
xbps-install -yu -R "$REPO"   # update the whole container (libstdc++ etc.)
xbps-install -Sy -R "$REPO" base-devel git cmake shaderc glslang SPIRV-Headers \
  Vulkan-Headers vulkan-loader-devel openssl-devel nodejs python3

# 1) llama.cpp (Vulkan). NATIVE=OFF: the runner CPU is not your CPU.
git clone --depth 1 https://github.com/ggml-org/llama.cpp /tmp/llama
cmake -S /tmp/llama -B /tmp/llama/build -DCMAKE_BUILD_TYPE=Release \
  -DGGML_VULKAN=ON -DGGML_NATIVE=OFF -DGGML_AVX2=ON -DGGML_FMA=ON \
  -DGGML_F16C=ON -DGGML_BMI2=ON -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_TESTS=OFF
cmake --build /tmp/llama/build -j"$(nproc)" --target llama-server llama-bench
install -Dm755 -t "$INC/usr/local/bin" \
  /tmp/llama/build/bin/llama-server /tmp/llama/build/bin/llama-bench

# 2) OpenCode
npm install -g --prefix "$INC/usr/local" opencode-ai

# 3) Start script: picks the RX 6550M automatically
cat > "$INC/usr/local/bin/llm-start" <<'SH'
#!/bin/sh
dev=$(llama-server --list-devices 2>/dev/null | grep -E 'NAVI24|6550' | head -n1 | cut -d: -f1 | tr -d ' ')
[ -n "$dev" ] || { echo "RX 6550M not found" >&2; llama-server --list-devices; exit 1; }
exec llama-server -hf unsloth/Qwen3.5-4B-GGUF:Q4_K_M --device "$dev" \
  -c 16384 -fa on -ctk q8_0 -ctv q8_0 --jinja --host 127.0.0.1 --port 8080 "$@"
SH
chmod 755 "$INC/usr/local/bin/llm-start"

mkdir -p "$INC/etc/skel/.config/opencode"
cat > "$INC/etc/skel/.config/opencode/opencode.json" <<'JSON'
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "local": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "llama.cpp",
      "options": { "baseURL": "http://127.0.0.1:8080/v1" },
      "models": {
        "qwen": { "name": "Qwen3.5-4B", "limit": { "context": 16384, "output": 4096 } }
      }
    }
  },
  "model": "local/qwen"
}
JSON

# Desktop: labwc, started by hand with `desk` (saves RAM when working remotely)
cat > "$INC/usr/local/bin/desk" <<'SH'
#!/bin/sh
exec dbus-run-session labwc
SH
chmod 755 "$INC/usr/local/bin/desk"
mkdir -p "$INC/etc/skel/.config/labwc" "$INC/etc/pipewire/pipewire.conf.d" "$INC/etc/elogind/logind.conf.d"
cat > "$INC/etc/skel/.config/labwc/autostart" <<'SH'
pipewire >/dev/null 2>&1 &
SH
for f in wireplumber/10-wireplumber pipewire/20-pipewire-pulse; do
  ln -s "/usr/share/examples/$f.conf" "$INC/etc/pipewire/pipewire.conf.d/${f#*/}.conf"
done
# closing the lid must not suspend a machine used remotely
printf '[Login]\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\n' \
  > "$INC/etc/elogind/logind.conf.d/10-lid.conf"

# 4) ISO, with void-installer so it can be installed to disk
git clone https://github.com/void-linux/void-mklive /tmp/mklive
cd /tmp/mklive
ver="$(cat version) $(git rev-parse --short HEAD)"
sed "s/@@MKLIVE_VERSION@@/$ver/" installer.sh > /tmp/installer
install -Dm755 /tmp/installer "$INC/usr/bin/void-installer"

PKGS="linux-firmware-amd mesa-vulkan-radeon vulkan-loader Vulkan-Tools libgomp \
libstdc++ openssl ca-certificates nodejs git curl nano tmux NetworkManager dbus zramen \
dialog cryptsetup lvm2 mdadm grub-i386-efi grub-x86_64-efi \
labwc foot fuzzel firefox mesa-dri xorg-server-xwayland elogind \
dejavu-fonts-ttf noto-fonts-ttf pipewire wireplumber alsa-pipewire bluez"

mkdir -p /work/out
./mklive.sh -a x86_64 -r "$REPO" -p "$PKGS" \
  -S "dbus elogind NetworkManager zramen bluetoothd" -I "$INC" -T "Void LLM" \
  -o /work/out/void-llm-x86_64.iso
cd /work/out && sha256sum *.iso > SHA256SUMS
