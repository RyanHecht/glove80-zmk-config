#!/usr/bin/env bash
# Build this config on this machine (same ZMK image as CI) and assemble a flashable folder,
# without pushing anything to GitHub:
#
#   tools/build-local.sh                 # -> out/local/{left.uf2,right.uf2,layerview.json,flash.json}
#   zmk-uf2-flash --dir out/local        # flash it (phone display gets the matching keymap)
#
# Boards come from build.yaml; flash targets and display labels from .github/workflows/build.yml,
# so local and CI builds stay identical. Needs podman (or docker) and ~/layerview (LAYERVIEW=...).
# The first run downloads the image and ZMK sources (~10-15 min); later runs take a minute or two.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
LAYERVIEW=${LAYERVIEW:-$HOME/layerview}
WS=${ZMK_WORKSPACE:-$HOME/.cache/zmk-local/$(basename "$REPO")}
OUT=$REPO/out/local
IMAGE=docker.io/zmkfirmware/zmk-build-arm:stable
ENGINE=$(command -v podman || command -v docker)

mkdir -p "$WS"
rm -rf "$WS/config" "$OUT" && cp -r "$REPO/config" "$WS/config" && mkdir -p "$OUT/firmware"

# board[:shield] list from build.yaml
mapfile -t BUILDS < <(python3 -c '
import sys, yaml
for b in yaml.safe_load(open(sys.argv[1]))["include"]:
    print(b["board"] + ":" + (b.get("shield") or ""))' "$REPO/build.yaml")

BUILD_CMDS="set -e; cd /ws
[ -d .west ] || west init -l config
west update --fetch-opt=--filter=tree:0 -n >/dev/null 2>&1 || west update --fetch-opt=--filter=tree:0
west zephyr-export >/dev/null"
for b in "${BUILDS[@]}"; do
  board=${b%%:*}; shield=${b#*:}
  name=$board${shield:+-$shield}
  BUILD_CMDS+="
echo '== building $name'
west build -p auto -s zmk/app -d build/$name -b $board -- -DZMK_CONFIG=/ws/config ${shield:+-DSHIELD=$shield} >build-$name.log 2>&1 || { tail -40 build-$name.log; exit 1; }
cp build/$name/zephyr/zmk.uf2 /ws/out-$name-zmk.uf2"
done
"$ENGINE" run --rm -v "$WS:/ws:Z" -w /ws "$IMAGE" bash -c "$BUILD_CMDS"
mv "$WS"/out-*-zmk.uf2 "$OUT/firmware/"
for f in "$OUT"/firmware/out-*; do mv "$f" "${f/out-/}"; done

# Display file + flash manifest, with the same arguments CI uses.
eval "$(python3 -c '
import sys, yaml, json, shlex
w = yaml.safe_load(open(sys.argv[1]))["jobs"]["release"]["with"]
print("TARGETS=" + shlex.quote(json.dumps(yaml.safe_load(w["targets"]))))
print("EXPORT_ARGS=(" + w.get("export_args", "") + ")")
print("ZMK_KEYBOARD=" + shlex.quote(w["zmk_keyboard"]))
print("KEYBOARD_NAME=" + shlex.quote(w.get("keyboard_name") or w["zmk_keyboard"]))
print("KEYMAP=" + shlex.quote(w["keymap"]))' "$REPO/.github/workflows/build.yml")"
COMMIT="$(git -C "$REPO" rev-parse --short HEAD)-local$(git -C "$REPO" diff --quiet HEAD -- config build.yaml || echo -dirty)"
uv run --quiet --no-project --python 3.12 --with "keymap-drawer==0.23.0" \
  python "$LAYERVIEW/export/layerview_export.py" "$REPO/$KEYMAP" "$OUT/layerview.json" \
  --zmk-keyboard "$ZMK_KEYBOARD" --name "$KEYBOARD_NAME" --commit "$COMMIT" "${EXPORT_ARGS[@]}"
python3 "$LAYERVIEW/export/make_manifest.py" "$OUT/firmware" "$OUT" --targets "$TARGETS" \
  --display layerview.json --keyboard "$KEYBOARD_NAME" --commit "$COMMIT" \
  --message "local build: $(git -C "$REPO" log -1 --format=%s)$( [[ $COMMIT == *-dirty ]] && echo ' (+ uncommitted changes)')"
rm -rf "$OUT/firmware"
echo "ready: zmk-uf2-flash --dir $OUT"
